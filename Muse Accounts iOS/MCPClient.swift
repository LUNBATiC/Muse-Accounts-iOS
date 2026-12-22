import Foundation

/// 外部 MCP 工具：连到一个远程 MCP 服务器，列出它的工具，需要时调用。
///
/// 支持 MCP 的 Streamable HTTP 传输（`POST <url>`，带 `application/json`，接受 JSON 或 SSE 回复），
/// 以及旧的 SSE 传输（`GET <url>` 先拿一条 endpoint 事件再往那里 POST）。
/// 服务器要 API key 时用 `Authorization: Bearer`。
@MainActor
final class MCPClient: ObservableObject {
    struct Tool: Identifiable, Equatable {
        let name: String
        let description: String
        let inputSchema: String
        /// MCP 工具自己标的只读提示；标了只读就不用再问，没标就当作写入先问。
        let readOnlyHint: Bool?
        var id: String { name }
    }

    enum Transport: String, CaseIterable, Identifiable {
        case streamableHTTP
        case sse

        var id: String { rawValue }
        var title: String {
            switch self {
            case .streamableHTTP: "Streamable HTTP"
            case .sse: "SSE（旧式）"
            }
        }
    }

    @Published private(set) var tools: [Tool] = []
    @Published private(set) var isBusy = false
    @Published private(set) var log: [String] = []
    @Published var errorMessage: String?

    private var nextID = 1
    private var sessionID: String?
    private var sseEndpoint: URL?
    private var endpointContinuation: CheckedContinuation<URL, Error>?
    private var sseTask: URLSessionDataTask?
    private var pendingSSE: [String: CheckedContinuation<[String: Any], Error>] = [:]

    private let urlKey = "muse-accounts:ios:mcp-url:v1"
    private let transportKey = "muse-accounts:ios:mcp-transport:v1"
    private let keychainService = "com.organizationName.Muse-Accounts-iOS.mcp"

    // MARK: 设置

    var serverURL: String {
        get { UserDefaults.standard.string(forKey: urlKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: urlKey) }
    }

    var transport: Transport {
        get { Transport(rawValue: UserDefaults.standard.string(forKey: transportKey) ?? "") ?? .streamableHTTP }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: transportKey) }
    }

    var apiKey: String? {
        get { Self.readValue(service: keychainService) }
        set {
            Self.deleteValue(service: keychainService)
            guard let newValue, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            Self.saveValue(newValue.trimmingCharacters(in: .whitespacesAndNewlines), service: keychainService)
        }
    }

    var hasKey: Bool { apiKey != nil }

    private static func saveValue(_ value: String, service: String) {
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "token"
        ]
        SecItemDelete(item as CFDictionary)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func readValue(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "token",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    private static func deleteValue(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "token"
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: 连接与工具

    /// 握手、列出工具。失败时把原因放在 errorMessage 里，不假装成功。
    func connect() async {
        guard let url = URL(string: serverURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            errorMessage = "服务器地址需要是 https:// 开头的完整地址。"
            return
        }
        isBusy = true
        errorMessage = nil
        log = []
        tools = []
        defer { isBusy = false }

        do {
            _ = try await request(method: "initialize", params: [
                "protocolVersion": "2025-06-18",
                "capabilities": [:],
                "clientInfo": ["name": "Muse Turbo", "version": appVersion]
            ], url: url)
            try await notify(method: "notifications/initialized", url: url)
            let result = try await request(method: "tools/list", params: [:], url: url)
            tools = Self.parseTools(result)
            append("已连接，读到 \(tools.count) 个工具")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 调用一个工具，参数按 JSON 文本传；结果原样返回成文本。
    func call(tool name: String, argumentsJSON: String) async -> String? {
        guard let url = URL(string: serverURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = "服务器地址不正确。"
            return nil
        }
        var arguments: [String: Any] = [:]
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                errorMessage = "参数需要是一段 JSON 对象，例如 {\"query\": \"天气\"}。"
                return nil
            }
            arguments = object
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await request(method: "tools/call", params: [
                "name": name,
                "arguments": arguments
            ], url: url)
            append("已调用 \(name)")
            return Self.flatten(result)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func disconnect() {
        sseTask?.cancel()
        sseTask = nil
        sseEndpoint = nil
        sessionID = nil
        tools = []
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 60 { log.removeFirst(log.count - 60) }
    }

    // MARK: JSON-RPC

    private func request(method: String, params: [String: Any], url: URL) async throws -> [String: Any] {
        let id = nextID
        nextID += 1
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            throw MCPError.badRequest
        }
        let reply = try await post(payload, url: url)
        if let error = reply["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "服务器返回了错误"
            throw MCPError.server(message)
        }
        return (reply["result"] as? [String: Any]) ?? [:]
    }

    private func notify(method: String, url: URL) async throws {
        let body: [String: Any] = ["jsonrpc": "2.0", "method": method]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
            throw MCPError.badRequest
        }
        _ = try? await post(payload, url: url)
    }

    private func post(_ payload: Data, url: URL) async throws -> [String: Any] {
        switch transport {
        case .streamableHTTP:
            return try await postStreamable(payload, url: url)
        case .sse:
            return try await postSSE(payload, url: url)
        }
    }

    private func makeRequest(url: URL, payload: Data?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = payload == nil ? "GET" : "POST"
        request.timeoutInterval = 45
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if payload != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload
        }
        if let key = apiKey {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        return request
    }

    private func postStreamable(_ payload: Data, url: URL) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: makeRequest(url: url, payload: payload))
        guard let http = response as? HTTPURLResponse else { throw MCPError.badResponse }
        if let newSession = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !newSession.isEmpty {
            sessionID = newSession
        }
        // 202 表示这条通知被收下了，没有内容要读。
        if http.statusCode == 202 { return [:] }
        guard (200...299).contains(http.statusCode) else {
            throw MCPError.server("服务器返回 \(http.statusCode)：\(String(data: data, encoding: .utf8)?.prefix(200) ?? "")")
        }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.contains("text/event-stream") {
            return try Self.parseSSEForResult(String(data: data, encoding: .utf8) ?? "")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPError.badResponse
        }
        return object
    }

    /// 旧式 SSE：先 GET 拿到 endpoint 事件，再往 endpoint POST，回复从同一条流里读。
    private func postSSE(_ payload: Data, url: URL) async throws -> [String: Any] {
        if sseEndpoint == nil {
            try await openSSE(url: url)
        }
        guard let endpoint = sseEndpoint else { throw MCPError.server("没有从 SSE 流里拿到 endpoint") }

        // 解析这一条请求的 id，好把流里的回复对上。
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let id = object["id"] as? Int else {
            // 通知没有 id，直接发出去不等回复。
            _ = try? await URLSession.shared.data(for: makeRequest(url: endpoint, payload: payload))
            return [:]
        }
        let key = String(id)
        return try await withCheckedThrowingContinuation { continuation in
            pendingSSE[key] = continuation
            Task {
                do {
                    _ = try await URLSession.shared.data(for: makeRequest(url: endpoint, payload: payload))
                } catch {
                    await MainActor.run {
                        self.pendingSSE.removeValue(forKey: key)?.resume(throwing: error)
                    }
                }
                // 没等到就按超时处理，免得一条请求永远挂着。
                try? await Task.sleep(for: .seconds(45))
                await MainActor.run {
                    self.pendingSSE.removeValue(forKey: key)?.resume(throwing: MCPError.timeout)
                }
            }
        }
    }

    private func openSSE(url: URL) async throws {
        // 用一条普通的数据任务读流，读到 endpoint 事件就返回；之后继续用同一个会话读回复。
        let session = URLSession(configuration: .default, delegate: SSEReader(self), delegateQueue: nil)
        let task = session.dataTask(with: makeRequest(url: url, payload: nil))
        sseTask = task
        task.resume()
        let endpoint = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            self.endpointContinuation = continuation
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(15))
                if let pending = self.endpointContinuation {
                    self.endpointContinuation = nil
                    pending.resume(throwing: MCPError.server("SSE 流里没有给出 endpoint，服务器可能不支持旧式传输。"))
                }
            }
        }
        sseEndpoint = endpoint
    }

    /// SSE 流里的一条事件：`event: message` / `data: {...}`。
    fileprivate func receiveSSEEvent(_ name: String?, _ data: String) {
        if name == "endpoint" {
            // 有的是纯地址，有的是 {"endpoint": "..."}。
            var raw = data.trimmingCharacters(in: .whitespacesAndNewlines)
            if let payloadData = raw.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
               let value = object["endpoint"] as? String {
                raw = value
            }
            if let resolved = URL(string: raw, relativeTo: URL(string: serverURL))?.absoluteURL {
                if let pending = endpointContinuation {
                    endpointContinuation = nil
                    pending.resume(returning: resolved)
                } else {
                    sseEndpoint = resolved
                }
            }
            return
        }
        guard let payloadData = data.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else { return }
        if let id = object["id"] as? Int, let continuation = pendingSSE.removeValue(forKey: String(id)) {
            continuation.resume(returning: object)
        } else if let method = object["method"] as? String, method.contains("request") {
            append("服务器发起请求：\(method)（暂不处理）")
        }
    }

    // MARK: 解析

    private static func parseTools(_ result: [String: Any]) -> [Tool] {
        guard let list = result["tools"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let schema = item["inputSchema"] as? [String: Any] ?? [:]
            let schemaText = (try? JSONSerialization.data(withJSONObject: schema, options: [.prettyPrinted, .sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let annotations = item["annotations"] as? [String: Any]
            let readOnlyHint = annotations?["readOnlyHint"] as? Bool
            return Tool(
                name: name,
                description: item["description"] as? String ?? "",
                inputSchema: schemaText,
                readOnlyHint: readOnlyHint
            )
        }
    }

    /// 把 tools/call 的结果摊平成一段好读的文字。
    private static func flatten(_ result: [String: Any]) -> String {
        guard let content = result["content"] as? [[String: Any]] else {
            return (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        var parts: [String] = []
        for item in content {
            if let text = item["text"] as? String {
                parts.append(text)
            } else if let resource = item["resource"] as? [String: Any],
                      let text = resource["text"] as? String {
                parts.append(text)
            } else {
                parts.append("（返回了非文字内容）")
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// 从一段 SSE 文本里找出结果对象。
    static func parseSSEForResult(_ text: String) throws -> [String: Any] {
        var lastError: Error = MCPError.badResponse
        for block in text.components(separatedBy: "\n\n") {
            let dataLines = block
                .split(whereSeparator: \.isNewline)
                .filter { $0.hasPrefix("data:") }
                .map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces) }
            guard !dataLines.isEmpty else { continue }
            let payload = dataLines.joined()
            guard let data = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let error = object["error"] as? [String: Any] {
                lastError = MCPError.server(error["message"] as? String ?? "服务器返回了错误")
                continue
            }
            if object["result"] != nil || object["id"] != nil {
                return object
            }
        }
        throw lastError
    }

    enum MCPError: LocalizedError {
        case badRequest
        case badResponse
        case timeout
        case server(String)

        var errorDescription: String? {
            switch self {
            case .badRequest:
                "请求内容不正确。"
            case .badResponse:
                "服务器返回的内容不是 MCP 能识别的格式。"
            case .timeout:
                "服务器一直没有回应，超时了。"
            case .server(let message):
                message
            }
        }
    }
}

/// 读 SSE 流：按空行切分事件，把 `event:` 和 `data:` 交给客户端。
private final class SSEReader: NSObject, URLSessionDataDelegate {
    private unowned let client: MCPClient
    private var buffer = ""

    init(_ client: MCPClient) {
        self.client = client
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let chunk = String(data: data, encoding: .utf8) else { return }
        buffer += chunk
        while let range = buffer.range(of: "\n\n") {
            let block = String(buffer[buffer.startIndex..<range.lowerBound])
            buffer = String(buffer[range.upperBound...])
            var eventName: String?
            var dataLines: [String] = []
            for line in block.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("event:") {
                    eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:") {
                    dataLines.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                }
            }
            guard !dataLines.isEmpty else { continue }
            let payload = dataLines.joined(separator: "\n")
            Task { @MainActor in
                self.client.receiveSSEEvent(eventName, payload)
            }
        }
    }
}
