import Foundation
import Network
import Security
import UIKit

/// App 内的 MCP 服务：只在 App 处于前台时在本机或同一局域网里监听，用一把随机令牌保护。
///
/// 外部客户端用 MCP 的 Streamable HTTP（POST /mcp）连接，可以列出账号、读取额度、列出群聊、
/// 发送群消息、搜索，以及读写笔记。只返回账号、用量、群聊和笔记数据，不包含密码与 Cookie。
/// 离开 App 前会停止监听；回来后再按开关恢复。
@MainActor
final class MCPServer: ObservableObject {
    static let shared = MCPServer()

    enum State: Equatable {
        case off
        case paused
        case starting
        case running(port: UInt16)
        case failed(String)
    }

    private static let enabledKey = "muse-accounts:ios:mcp-server-enabled:v1"
    private static let tokenService = "com.organizationName.Muse-Accounts-iOS.mcp-server"
    private static let tokenAccount = "token"
    private static let maxRequestBytes = 1_024 * 1_024
    private static let connectionTimeout: TimeInterval = 25
    /// 先用这个固定端口，离开 App 再回来时连接地址不变；被占用时再换系统挑的空闲端口。
    private static let preferredPort: UInt16 = 8765

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                if UIApplication.shared.applicationState == .active {
                    refreshForForeground()
                } else {
                    state = .paused
                }
            } else {
                stop()
            }
        }
    }

    @Published private(set) var state: State = .off

    private var listener: NWListener?
    private let listenerQueue = DispatchQueue(label: "muse.mcpserver.listener")
    private let connectionQueue = DispatchQueue(label: "muse.mcpserver.connection")
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]
    private var timeouts: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var continuedConnections: Set<ObjectIdentifier> = []
    private var cachedToken: String?
    private var preferredRetryTask: Task<Void, Never>?

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        state = isEnabled ? .paused : .off
    }

    // MARK: - 开关与前台

    /// App 回到前台、界面出现或启动时调用：开了开关就在前台开始监听。
    func refreshForForeground() {
        guard isEnabled else {
            if state != .off { state = .off }
            return
        }
        guard listener == nil else { return }
        start()
    }

    /// 离开 App 前调用：先停掉监听，开关保留着，回来再开。
    func stopForLeavingForeground() {
        stop()
    }

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    var hubDetail: String? {
        guard isEnabled else { return nil }
        switch state {
        case .running:
            return "运行中"
        case .failed:
            return "启动失败"
        default:
            return "已开启"
        }
    }

    var statusText: String {
        switch state {
        case .off:
            return isEnabled ? "已暂停" : "未开启"
        case .paused:
            return "已开启，离开 App 时暂停，回来后再启动"
        case .starting:
            return "正在启动…"
        case .running(let port):
            return "正在运行 · 端口 \(port)"
        case .failed(let message):
            return "启动失败：\(message)"
        }
    }

    var localAddress: String? {
        guard case .running(let port) = state, port > 0 else { return nil }
        return "http://127.0.0.1:\(port)/mcp"
    }

    var lanAddress: String? {
        guard case .running(let port) = state, port > 0 else { return nil }
        guard let host = Self.localNetworkAddress() else { return nil }
        return "http://\(host):\(port)/mcp"
    }

    // MARK: - 随机令牌

    /// 这把令牌只保存在这台手机的钥匙串里，外部客户端必须带上它才能访问。
    var token: String {
        if let cachedToken { return cachedToken }
        if let stored = Self.readToken() {
            cachedToken = stored
            return stored
        }
        let generated = Self.makeToken()
        Self.saveToken(generated)
        cachedToken = generated
        return generated
    }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255)
            }
        }
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecAttrAccount as String: tokenAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func saveToken(_ token: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecAttrAccount as String: tokenAccount
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private func matchesToken(_ candidate: String) -> Bool {
        let expected = Array(token.utf8)
        let provided = Array(candidate.utf8)
        guard !expected.isEmpty, expected.count == provided.count else { return false }
        var difference: UInt8 = 0
        for index in expected.indices {
            difference |= expected[index] ^ provided[index]
        }
        return difference == 0
    }

    // MARK: - 监听

    private func start() {
        guard listener == nil else { return }
        state = .starting
        preferredRetryTask?.cancel()
        preferredRetryTask = nil
        startListener(on: Self.preferredPort, allowsFallback: true, retriesLeft: 3)
    }

    private func startListener(on port: UInt16, allowsFallback: Bool, retriesLeft: Int = 0) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let requestedPort = NWEndpoint.Port(rawValue: port) ?? .any
        guard let listener = try? NWListener(using: parameters, on: requestedPort) else {
            if allowsFallback, port != 0 {
                schedulePreferredRetry(retriesLeft: retriesLeft)
            } else {
                state = .failed("无法在本地监听端口，请检查网络设置。")
            }
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] newState in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                switch newState {
                case .ready:
                    self.state = .running(port: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    self.listener?.stateUpdateHandler = nil
                    self.listener?.cancel()
                    self.listener = nil
                    if allowsFallback, port != 0 {
                        // 固定端口可能还被旧监听占着，稍等再试；一直不行才换空闲端口。
                        self.schedulePreferredRetry(retriesLeft: retriesLeft)
                    } else {
                        self.state = .failed(error.localizedDescription)
                    }
                case .waiting:
                    guard allowsFallback, port != 0 else { break }
                    self.listener?.stateUpdateHandler = nil
                    self.listener?.cancel()
                    self.listener = nil
                    self.schedulePreferredRetry(retriesLeft: retriesLeft)
                case .cancelled:
                    self.listener = nil
                    self.state = self.isEnabled ? .paused : .off
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                self?.accept(connection)
            }
        }
        listener.start(queue: listenerQueue)
    }

    /// 固定端口还占着时等一小会儿再试；重试几次都不行，就用系统挑的空闲端口。
    private func schedulePreferredRetry(retriesLeft: Int) {
        preferredRetryTask?.cancel()
        guard retriesLeft > 0 else {
            startListener(on: 0, allowsFallback: false)
            return
        }
        preferredRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.isEnabled, self.listener == nil else { return }
            self.startListener(
                on: Self.preferredPort,
                allowsFallback: true,
                retriesLeft: retriesLeft - 1
            )
        }
    }

    private func stop() {
        preferredRetryTask?.cancel()
        preferredRetryTask = nil
        if let current = listener {
            current.stateUpdateHandler = nil
            current.newConnectionHandler = nil
            listener = nil
            current.cancel()
        }
        for connection in connections.values {
            connection.cancel()
        }
        for work in timeouts.values {
            work.cancel()
        }
        connections.removeAll()
        buffers.removeAll()
        timeouts.removeAll()
        continuedConnections.removeAll()
        state = isEnabled ? .paused : .off
    }

    private static func localNetworkAddress() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var fallback: String?
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let entry = current.pointee
            let flags = Int32(entry.ifa_flags)
            let isUp = (flags & IFF_UP) == IFF_UP
            let isLoopback = (flags & IFF_LOOPBACK) == IFF_LOOPBACK
            if isUp, !isLoopback, let raw = entry.ifa_addr,
               raw.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    raw,
                    socklen_t(raw.pointee.sa_len),
                    &host,
                    socklen_t(host.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let value = String(cString: host)
                    if !value.isEmpty, value != "127.0.0.1" {
                        let name = entry.ifa_name.map { String(cString: $0) } ?? ""
                        if name == "en0" { return value }
                        if fallback == nil { fallback = value }
                    }
                }
            }
            pointer = entry.ifa_next
        }
        return fallback
    }

    // MARK: - 连接与 HTTP

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        buffers[key] = Data()
        connection.start(queue: connectionQueue)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.connections[key] != nil else { return }
                self.closeConnection(
                    key,
                    status: "408 Request Timeout",
                    body: Data("{\"error\":\"request timeout\"}".utf8)
                )
            }
        }
        timeouts[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectionTimeout, execute: work)
        receive(connection, key: key)
    }

    private func receive(_ connection: NWConnection, key: ObjectIdentifier) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.connections[key] != nil else { return }
                var buffer = self.buffers[key] ?? Data()
                if let data, !data.isEmpty {
                    buffer.append(data)
                }
                self.buffers[key] = buffer
                if buffer.count > Self.maxRequestBytes {
                    self.closeConnection(
                        key,
                        status: "413 Payload Too Large",
                        body: Data("{\"error\":\"request too large\"}".utf8)
                    )
                    return
                }
                if let request = Self.parseRequest(buffer) {
                    self.buffers[key] = Data()
                    self.handle(request, key: key)
                    return
                }
                if self.sendContinueIfNeeded(buffer, key: key) {
                    self.receive(connection, key: key)
                    return
                }
                if isComplete || error != nil {
                    self.closeConnection(
                        key,
                        status: "400 Bad Request",
                        body: Data("{\"error\":\"bad request\"}".utf8)
                    )
                    return
                }
                self.receive(connection, key: key)
            }
        }
    }

    /// 有的客户端发大请求前会先发 Expect: 100-continue，等服务器点头才发正文。
    private func sendContinueIfNeeded(_ buffer: Data, key: ObjectIdentifier) -> Bool {
        guard !continuedConnections.contains(key) else { return false }
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return false }
        let headerData = buffer.subdata(in: 0..<headerEnd.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return false }
        let expectsContinue = headerText
            .components(separatedBy: "\r\n")
            .dropFirst()
            .contains { line in
                let lowered = line.lowercased()
                return lowered.hasPrefix("expect:") && lowered.contains("100-continue")
            }
        guard expectsContinue, let connection = connections[key] else { return false }
        continuedConnections.insert(key)
        connection.send(
            content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
            completion: .contentProcessed { _ in }
        )
        return true
    }

    private func closeConnection(_ key: ObjectIdentifier, status: String, body: Data) {
        guard let connection = connections[key] else { return }
        respond(
            connection: connection,
            key: key,
            status: status,
            contentType: "application/json; charset=utf-8",
            body: body
        )
    }

    private func respond(
        connection: NWConnection,
        key: ObjectIdentifier,
        status: String,
        contentType: String,
        headers: [String: String] = [:],
        body: Data
    ) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Connection: close\r\n"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
        cleanup(key)
    }

    private func cleanup(_ key: ObjectIdentifier) {
        timeouts.removeValue(forKey: key)?.cancel()
        buffers.removeValue(forKey: key)
        connections.removeValue(forKey: key)
        continuedConnections.remove(key)
    }

    private struct HTTPRequest {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let body: Data
    }

    private static func parseRequest(_ data: Data) -> HTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator) else { return nil }
        let headerData = data.subdata(in: 0..<headerRange.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine
            .split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 2 else { return nil }
        let method = parts[0].uppercased()
        let target = parts[1]
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                headers[name] = value
            }
        }

        let bodyStart = headerRange.upperBound
        var body = Data()
        let transfer = headers["transfer-encoding"]?.lowercased() ?? ""
        if transfer.contains("chunked") {
            guard let decoded = decodeChunkedBody(data, from: bodyStart) else { return nil }
            body = decoded.body
        } else {
            let length = max(0, Int(headers["content-length"] ?? "") ?? 0)
            if length > maxRequestBytes { return nil }
            guard data.count >= bodyStart + length else { return nil }
            if length > 0 {
                body = data.subdata(in: bodyStart..<(bodyStart + length))
            }
        }

        let targetParts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = targetParts.first.map(String.init) ?? "/"
        let queryString = targetParts.count > 1 ? String(targetParts[1]) : ""
        var query: [String: String] = [:]
        for pair in queryString.split(separator: "&", omittingEmptySubsequences: true) {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawName = pieces.first.map(String.init) ?? ""
            let rawValue = pieces.count > 1 ? String(pieces[1]) : ""
            let name = rawName.removingPercentEncoding ?? rawName
            let value = rawValue.removingPercentEncoding ?? rawValue
            if !name.isEmpty, query[name] == nil {
                query[name] = value
            }
        }
        return HTTPRequest(
            method: method,
            path: path,
            query: query,
            headers: headers,
            body: body
        )
    }

    private static func decodeChunkedBody(_ data: Data, from start: Int) -> (body: Data, end: Int)? {
        let crlf = Data("\r\n".utf8)
        var cursor = start
        var body = Data()
        while true {
            guard cursor <= data.count,
                  let lineEnd = data.range(of: crlf, options: [], in: cursor..<data.count) else {
                return nil
            }
            let lineData = data.subdata(in: cursor..<lineEnd.lowerBound)
            guard let line = String(data: lineData, encoding: .ascii) else { return nil }
            let sizeText = line.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                return nil
            }
            let chunkStart = lineEnd.upperBound
            if size == 0 {
                var tail = chunkStart
                while true {
                    guard tail <= data.count,
                          let tailEnd = data.range(of: crlf, options: [], in: tail..<data.count) else {
                        return nil
                    }
                    if tailEnd.lowerBound == tail {
                        return (body, tailEnd.upperBound)
                    }
                    tail = tailEnd.upperBound
                }
            }
            let chunkEnd = chunkStart + size
            guard chunkEnd + 2 <= data.count else { return nil }
            body.append(data.subdata(in: chunkStart..<chunkEnd))
            guard data[chunkEnd] == 0x0D, data[chunkEnd + 1] == 0x0A else { return nil }
            cursor = chunkEnd + 2
        }
    }

    // MARK: - 路由与令牌

    private func handle(_ request: HTTPRequest, key: ObjectIdentifier) {
        guard let connection = connections[key] else { return }
        if request.method == "OPTIONS" {
            respond(
                connection: connection,
                key: key,
                status: "204 No Content",
                contentType: "text/plain; charset=utf-8",
                headers: [
                    "Allow": "POST, GET, DELETE, OPTIONS",
                    "Access-Control-Allow-Methods": "POST, GET, DELETE, OPTIONS",
                    "Access-Control-Allow-Headers": "Authorization, Content-Type, Accept, Mcp-Session-Id, X-MCP-Token",
                    "Access-Control-Max-Age": "600"
                ],
                body: Data()
            )
            return
        }
        guard request.path == "/mcp" || request.path == "/mcp/" || request.path == "/" else {
            respond(
                connection: connection,
                key: key,
                status: "404 Not Found",
                contentType: "application/json; charset=utf-8",
                body: Data("{\"error\":\"not found\"}".utf8)
            )
            return
        }
        guard isAuthorized(request) else {
            respond(
                connection: connection,
                key: key,
                status: "401 Unauthorized",
                contentType: "application/json; charset=utf-8",
                headers: ["WWW-Authenticate": "Bearer realm=\"Muse Accounts\""],
                body: Data("{\"error\":\"unauthorized\"}".utf8)
            )
            return
        }
        switch request.method {
        case "GET":
            // Streamable HTTP 的 GET 是服务器主动推送的 SSE 流；这里没有主动推送，按规范回 405。
            respond(
                connection: connection,
                key: key,
                status: "405 Method Not Allowed",
                contentType: "application/json; charset=utf-8",
                headers: ["Allow": "POST, DELETE, OPTIONS"],
                body: Data("{\"error\":\"use POST for MCP requests\"}".utf8)
            )
        case "DELETE":
            respond(
                connection: connection,
                key: key,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                body: Data()
            )
        case "POST":
            handleJSONRPC(body: request.body, connection: connection, key: key)
        default:
            respond(
                connection: connection,
                key: key,
                status: "405 Method Not Allowed",
                contentType: "application/json; charset=utf-8",
                headers: ["Allow": "POST, GET, DELETE, OPTIONS"],
                body: Data("{\"error\":\"method not allowed\"}".utf8)
            )
        }
    }

    private func isAuthorized(_ request: HTTPRequest) -> Bool {
        if let header = request.headers["authorization"] {
            let trimmed = header.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("bearer ") {
                let candidate = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)
                if matchesToken(candidate) { return true }
            }
        }
        if let header = request.headers["x-mcp-token"],
           matchesToken(header.trimmingCharacters(in: .whitespaces)) {
            return true
        }
        if let value = request.query["token"], matchesToken(value) {
            return true
        }
        return false
    }

    // MARK: - JSON-RPC（MCP）

    private enum DispatchResult {
        case result([String: Any])
        case error(code: Int, message: String)
    }

    private func handleJSONRPC(body: Data, connection: NWConnection, key: ObjectIdentifier) {
        guard !body.isEmpty else {
            respondJSONRPCError(
                id: NSNull(),
                code: -32700,
                message: "请求内容为空。",
                status: "400 Bad Request",
                connection: connection,
                key: key
            )
            return
        }
        guard let object = try? JSONSerialization.jsonObject(with: body) else {
            respondJSONRPCError(
                id: NSNull(),
                code: -32700,
                message: "请求内容不是有效的 JSON。",
                status: "400 Bad Request",
                connection: connection,
                key: key
            )
            return
        }
        if let batch = object as? [[String: Any]] {
            var responses: [[String: Any]] = []
            for message in batch {
                if let response = process(message) {
                    responses.append(response)
                }
            }
            if responses.isEmpty {
                respond(
                    connection: connection,
                    key: key,
                    status: "202 Accepted",
                    contentType: "application/json; charset=utf-8",
                    body: Data()
                )
            } else {
                respondJSON(responses, connection: connection, key: key)
            }
            return
        }
        guard let message = object as? [String: Any] else {
            respondJSONRPCError(
                id: NSNull(),
                code: -32600,
                message: "请求不是 JSON 对象。",
                connection: connection,
                key: key
            )
            return
        }
        if let response = process(message) {
            respondJSON(response, connection: connection, key: key)
        } else {
            respond(
                connection: connection,
                key: key,
                status: "202 Accepted",
                contentType: "application/json; charset=utf-8",
                body: Data()
            )
        }
    }

    /// 处理一条 JSON-RPC 消息；通知（没有 id）不需要回复，返回 nil。
    private func process(_ message: [String: Any]) -> [String: Any]? {
        let hasID = message.keys.contains("id")
        let id: Any = hasID ? (message["id"] ?? NSNull()) : NSNull()
        guard let method = message["method"] as? String, !method.isEmpty else {
            guard hasID else { return nil }
            return [
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": -32600, "message": "请求缺少 method。"]
            ]
        }
        guard hasID else {
            // 通知（例如 notifications/initialized）直接收下，没有回复。
            return nil
        }
        let params = message["params"] as? [String: Any] ?? [:]
        switch dispatch(method: method, params: params) {
        case .result(let result):
            return ["jsonrpc": "2.0", "id": id, "result": result]
        case .error(let code, let text):
            return ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]]
        }
    }

    private func dispatch(method: String, params: [String: Any]) -> DispatchResult {
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let supported = ["2025-06-18", "2025-03-26", "2024-11-05"]
            let version = requested.flatMap { supported.contains($0) ? $0 : nil } ?? "2025-06-18"
            return .result([
                "protocolVersion": version,
                "capabilities": [
                    "tools": ["listChanged": false]
                ],
                "serverInfo": [
                    "name": "Muse Accounts",
                    "title": "Muse 账号 MCP 服务",
                    "version": appVersion
                ],
                "instructions": "只在 App 处于前台时可用。可以列出账号、读取额度、列出群聊、发送群消息、搜索，以及读写笔记。只返回账号、用量、群聊和笔记数据，不包含密码与 Cookie。"
            ])
        case "ping":
            return .result([:])
        case "tools/list":
            let tools: [[String: Any]] = MCPServerTools.all.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "inputSchema": tool.inputSchema,
                    "annotations": [
                        "readOnlyHint": tool.readOnly
                    ]
                ]
            }
            return .result(["tools": tools])
        case "tools/call":
            guard let name = params["name"] as? String, !name.isEmpty else {
                return .error(code: -32602, message: "tools/call 需要工具名 name。")
            }
            guard let tool = MCPServerTools.tool(named: name) else {
                return .error(code: -32602, message: "没有这个工具：\(name)")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let result = tool.execute(arguments)
            var payload: [String: Any] = [
                "content": [
                    ["type": "text", "text": result.text]
                ]
            ]
            if result.isError {
                payload["isError"] = true
            }
            return .result(payload)
        default:
            return .error(code: -32601, message: "不支持的方法：\(method)")
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    private func respondJSON(
        _ object: Any,
        status: String = "200 OK",
        connection: NWConnection,
        key: ObjectIdentifier
    ) {
        let data = (try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )) ?? Data("{}".utf8)
        respond(
            connection: connection,
            key: key,
            status: status,
            contentType: "application/json; charset=utf-8",
            body: data
        )
    }

    private func respondJSONRPCError(
        id: Any,
        code: Int,
        message: String,
        status: String = "200 OK",
        connection: NWConnection,
        key: ObjectIdentifier
    ) {
        let object: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": message]
        ]
        respondJSON(object, status: status, connection: connection, key: key)
    }
}
