import Foundation
import WebKit

/// 网关一次 lease/token 之后的连接凭据；只在内存里按账号缓存几分钟。
struct MuseGatewayCredentials: Equatable {
    let vmID: String
    let vmName: String
    let gatewayURL: String
    let authToken: String
    let notaryToken: String?
}

/// 直连回复的结果：真正读到文字才算成功；协议用不上时由调用方回到网页会话。
enum MuseChatOutcome {
    case success(String)
    case needsAuth(String)
    case unavailable(String)
    case failed(String)
    case stopped
}

// MARK: - 走 Noise 的连接里收到的事件

private enum MuseStreamEvent {
    case response(streamID: UInt64, status: UInt64, body: Data, endBody: Bool)
    case bodyChunk(streamID: UInt64, data: Data, endBody: Bool)
    case reset(streamID: UInt64, code: UInt64, reason: String)
}

private enum MuseWSReadResult {
    case message(Data)
    case timeout
    case closed
}

/// 一次只允许一个 receive 挂起；超时只是不占用等待者，连接仍然能继续收后面的消息。
@MainActor
private final class MuseWSChannel {
    private let socket: URLSessionWebSocketTask
    private var buffer: [Data] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<MuseWSReadResult, Never>)] = []
    private var finished = false
    private var receiving = false

    init(socket: URLSessionWebSocketTask) {
        self.socket = socket
        startReceive()
    }

    func send(_ data: Data) async throws {
        try await socket.send(.data(data))
    }

    func next(timeout: TimeInterval) async -> MuseWSReadResult {
        if !buffer.isEmpty {
            return .message(buffer.removeFirst())
        }
        if finished { return .closed }

        let waiterID = UUID()
        return await withCheckedContinuation { continuation in
            waiters.append((id: waiterID, continuation: continuation))
            let nanoseconds = UInt64(max(timeout, 0.01) * 1_000_000_000)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                self?.timeout(waiterID: waiterID)
            }
        }
    }

    func close() {
        guard !finished else { return }
        finished = true
        socket.cancel(with: .goingAway, reason: nil)
        resumeWaiters(.closed)
    }

    private func startReceive() {
        guard !finished, !receiving else { return }
        receiving = true
        socket.receive { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handle(result)
            }
        }
    }

    private func handle(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
        receiving = false
        switch result {
        case .success(let message):
            if case .data(let data) = message {
                if waiters.isEmpty {
                    buffer.append(data)
                } else {
                    let waiter = waiters.removeFirst()
                    waiter.continuation.resume(returning: .message(data))
                }
            }
            startReceive()
        case .failure:
            finished = true
            resumeWaiters(.closed)
        }
    }

    private func timeout(waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: .timeout)
    }

    private func resumeWaiters(_ result: MuseWSReadResult) {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(returning: result)
        }
    }
}

/// 握手完成后的 Muse Noise 连接：负责分帧、加密、protobuf 和请求/响应。
@MainActor
private final class MuseNoiseConnection {
    private let channel: MuseWSChannel
    private let session: URLSession
    private var transport: MuseNoiseTransport
    private var nextStreamID: UInt64 = 2
    private var assemblies: [UInt64: [Int: Data]] = [:]
    private var subLineBuffer = ""
    private var queuedSubLines: [String] = []
    private var endedStreamIDs: Set<UInt64> = []
    private var closed = false

    init(channel: MuseWSChannel, session: URLSession, transport: MuseNoiseTransport) {
        self.channel = channel
        self.session = session
        self.transport = transport
    }

    func allocStreamID() -> UInt64 {
        let id = nextStreamID
        nextStreamID += 1
        return id
    }

    func sendRequest(
        streamID: UInt64,
        service: UInt64,
        verb: String,
        path: String,
        body: Data
    ) async throws {
        let frames = try encryptRequest(
            streamID: streamID,
            service: service,
            verb: verb,
            path: path,
            body: body
        )
        for frame in frames {
            try await channel.send(frame)
        }
    }

    func readNextEvent(timeout: TimeInterval) async throws -> MuseStreamEvent? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if Task.isCancelled { throw CancellationError() }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return nil }

            switch await channel.next(timeout: remaining) {
            case .timeout:
                return nil
            case .closed:
                throw MuseNoiseError.closed
            case .message(let raw):
                let plain = try transport.decrypt(raw)
                if let event = decodeEvent(plain) {
                    return event
                }
            }
        }
    }

    func awaitSubscribeAck(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            do {
                guard let event = try await readNextEvent(timeout: remaining) else { break }
                switch event {
                case .response(let streamID, _, let body, let endBody):
                    if streamID == 1 {
                        pushSubBytes(body)
                        return
                    }
                    if endBody { endedStreamIDs.insert(streamID) }
                    pushSubBytes(body)
                case .bodyChunk(let streamID, let data, let endBody):
                    if endBody { endedStreamIDs.insert(streamID) }
                    pushSubBytes(data)
                case .reset(let streamID, _, _):
                    if streamID == 1 { return }
                    endedStreamIDs.insert(streamID)
                }
            } catch {
                break
            }
        }
    }

    func unary(
        service: UInt64,
        verb: String,
        path: String,
        body: Data,
        timeout: TimeInterval
    ) async throws -> (status: UInt64, data: Data) {
        let target = allocStreamID()
        try await sendRequest(streamID: target, service: service, verb: verb, path: path, body: body)

        let deadline = Date().addingTimeInterval(timeout)
        var status: UInt64 = 200
        var data = Data()

        while true {
            if Task.isCancelled { throw CancellationError() }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { throw MuseNoiseError.timeout(path) }
            guard let event = try await readNextEvent(timeout: remaining) else {
                throw MuseNoiseError.timeout(path)
            }
            switch event {
            case .response(let streamID, let statusValue, let bodyValue, let endBody):
                if streamID == target {
                    status = statusValue
                    data.append(bodyValue)
                    if endBody { return (status, data) }
                } else {
                    if endBody { endedStreamIDs.insert(streamID) }
                    pushSubBytes(bodyValue)
                }
            case .bodyChunk(let streamID, let chunk, let endBody):
                if streamID == target {
                    data.append(chunk)
                    if endBody { return (status, data) }
                } else {
                    if endBody { endedStreamIDs.insert(streamID) }
                    pushSubBytes(chunk)
                }
            case .reset(let streamID, let code, let reason):
                if streamID == target {
                    throw MuseNoiseError.reset(code, reason, path)
                }
                endedStreamIDs.insert(streamID)
            }
        }
    }

    func takeQueuedSubLine() -> String? {
        guard !queuedSubLines.isEmpty else { return nil }
        return queuedSubLines.removeFirst()
    }

    func pushSubBytes(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        subLineBuffer += String(decoding: bytes, as: UTF8.self)
        while let newline = subLineBuffer.firstIndex(of: "\n") {
            let line = String(subLineBuffer[..<newline])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            subLineBuffer = String(subLineBuffer[subLineBuffer.index(after: newline)...])
            if !line.isEmpty {
                queuedSubLines.append(line)
            }
        }
        let trimmed = subLineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           trimmed.hasSuffix("}"),
           (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) != nil {
            subLineBuffer = ""
            queuedSubLines.append(trimmed)
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        channel.close()
        session.invalidateAndCancel()
    }

    private func encryptRequest(
        streamID: UInt64,
        service: UInt64,
        verb: String,
        path: String,
        body: Data
    ) throws -> [Data] {
        var app = MusePBWriter()
        app.string(1, verb)
        app.string(2, path)
        var identity = MusePBWriter()
        identity.string(1, "Accept-Encoding")
        identity.string(2, "identity")
        app.bytes(3, identity.data)
        if verb != "GET" || !body.isEmpty {
            var contentType = MusePBWriter()
            contentType.string(1, "content-type")
            contentType.string(2, "application/json")
            app.bytes(3, contentType.data)
        }
        if !body.isEmpty {
            app.bytes(4, body)
        }
        app.bool(5, true)

        var serviceFrame = MusePBWriter()
        serviceFrame.uint(1, streamID)
        serviceFrame.bytes(2, app.data)

        var serviceRequest = MusePBWriter()
        if service != 0 {
            serviceRequest.uint(1, service)
        }
        serviceRequest.bytes(2, serviceFrame.data)

        let payload = serviceRequest.data
        let chunkSize = 60_000
        let total = max((payload.count + chunkSize - 1) / chunkSize, 1)
        let chunkID = UInt64.random(in: UInt64.min...UInt64.max)

        var frames: [Data] = []
        frames.reserveCapacity(total)
        for index in 0..<total {
            let start = index * chunkSize
            let end = min((index + 1) * chunkSize, payload.count)
            let chunk = start < payload.count ? Data(payload[start..<end]) : Data()
            var plain = MusePBWriter()
            plain.uint(1, chunkID)
            plain.uint(2, UInt64(index))
            plain.uint(3, UInt64(total))
            plain.bytes(4, chunk)
            frames.append(try transport.encrypt(plain.data))
        }
        return frames
    }

    private func decodeEvent(_ plain: Data) -> MuseStreamEvent? {
        guard let outer = MusePB.decode(plain) else { return nil }
        let chunkID = MusePB.field(1, in: outer)?.int ?? 0
        let index = Int(MusePB.field(2, in: outer)?.int ?? 0)
        let total = Int(MusePB.field(3, in: outer)?.int ?? 1)
        let part = MusePB.field(4, in: outer)?.bytes ?? Data()

        let whole: Data
        if total <= 1 {
            whole = part
        } else {
            var pieces = assemblies[chunkID] ?? [:]
            pieces[index] = part
            assemblies[chunkID] = pieces
            guard pieces.count >= total else { return nil }
            var joined = Data()
            for pieceIndex in 0..<total {
                if let piece = pieces[pieceIndex] {
                    joined.append(piece)
                }
            }
            assemblies[chunkID] = nil
            whole = joined
        }

        guard let serviceResponse = MusePB.decode(whole),
              let serviceFrameData = MusePB.field(1, in: serviceResponse)?.bytes,
              let serviceFrame = MusePB.decode(serviceFrameData) else {
            return nil
        }
        let streamID = MusePB.field(1, in: serviceFrame)?.int ?? 0

        if let responseData = MusePB.field(3, in: serviceFrame)?.bytes,
           let response = MusePB.decode(responseData) {
            let status = MusePB.field(1, in: response)?.int ?? 200
            let body = MusePB.field(3, in: response)?.bytes ?? Data()
            let endBody = (MusePB.field(4, in: response)?.int ?? 0) != 0
            return .response(streamID: streamID, status: status, body: body, endBody: endBody)
        }
        if let chunkData = MusePB.field(4, in: serviceFrame)?.bytes,
           let chunk = MusePB.decode(chunkData) {
            let data = MusePB.field(1, in: chunk)?.bytes ?? Data()
            let endBody = (MusePB.field(2, in: chunk)?.int ?? 0) != 0
            return .bodyChunk(streamID: streamID, data: data, endBody: endBody)
        }
        if let resetData = MusePB.field(5, in: serviceFrame)?.bytes,
           let reset = MusePB.decode(resetData) {
            let code = MusePB.field(1, in: reset)?.int ?? 0
            let reason = String(
                decoding: MusePB.field(2, in: reset)?.bytes ?? Data(),
                as: UTF8.self
            )
            return .reset(streamID: streamID, code: code, reason: reason)
        }
        return nil
    }
}

// MARK: - 一个账号一次发送的客户端

@MainActor
final class MuseChatClient {
    private let profileID: UUID
    private var connection: MuseNoiseConnection?
    private var activeChannel: MuseWSChannel?
    private var cancelled = false

    private static let origin = "https://muse.ai"
    private static let defaultNoiseURL = URL(string: "wss://hatch.metaaivm.com/v1/noise")!
    private static let credentialsTTL: TimeInterval = 240
    private static var credentialsCache: [UUID: (credentials: MuseGatewayCredentials, expiresAt: Date)] = [:]

    private static let httpSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    init(profileID: UUID) {
        self.profileID = profileID
    }

    func cancel() {
        cancelled = true
        activeChannel?.close()
        connection?.close()
    }

    /// 直接发一条文字；成功后返回完整回复（流里没收全时再从历史补最后一条）。
    func send(
        prompt: String,
        onPartial: @escaping @MainActor (String) -> Void
    ) async -> MuseChatOutcome {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return .failed("消息为空") }
        if cancelled || Task.isCancelled { return .stopped }

        let cookieHeader = await Self.cookieHeader(for: profileID)
        guard !cookieHeader.isEmpty else { return .needsAuth("缺少 Muse 登录 Cookie") }
        if cancelled || Task.isCancelled { return .stopped }

        let connection: MuseNoiseConnection
        switch await connect(cookieHeader: cookieHeader) {
        case .ok(let value):
            connection = value
        case .needsAuth:
            return .needsAuth("Muse 登录已过期")
        case .unavailable(let reason):
            return .unavailable(reason)
        case .stopped:
            return .stopped
        }
        self.connection = connection
        defer {
            connection.close()
            self.connection = nil
        }
        if cancelled || Task.isCancelled { return .stopped }

        do {
            try await connection.sendRequest(
                streamID: 1,
                service: 0,
                verb: "POST",
                path: "/chat/subscribe",
                body: Data("{\"delta_stream\":true}".utf8)
            )
            await connection.awaitSubscribeAck(timeout: 2.0)
        } catch {
            if cancelled || Task.isCancelled { return .stopped }
            return .failed("Muse chat.subscribe 发送失败：\(error.localizedDescription)")
        }
        if cancelled || Task.isCancelled { return .stopped }

        let nodeID = UUID().uuidString.lowercased()
        let bodyObject: [String: Any] = [
            "items": [["type": "text", "text": trimmedPrompt]],
            "node_id": nodeID,
            "capabilities": ["delta_stream"]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObject) else {
            return .failed("消息内容无效")
        }
        let streamID = connection.allocStreamID()
        do {
            try await connection.sendRequest(
                streamID: streamID,
                service: 0,
                verb: "POST",
                path: "/chat/stream",
                body: bodyData
            )
        } catch {
            if cancelled || Task.isCancelled { return .stopped }
            return .failed("Muse chat.stream 发送失败：\(error.localizedDescription)")
        }

        let reader = MuseChatStreamReader(
            connection: connection,
            chatStreamID: streamID,
            onPartial: onPartial,
            isCancelled: { [weak self] in self?.cancelled ?? true }
        )
        let result = await reader.run()
        if result.stopped || cancelled || Task.isCancelled { return .stopped }

        var finalText = result.text
        if let historyText = await fetchLastHistoryText(connection: connection, sentNodeID: nodeID),
           !historyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || historyText.count > finalText.count {
                finalText = historyText
            }
        }

        if !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .success(finalText)
        }
        if result.needsAuth {
            return .needsAuth(result.failure ?? "Muse 登录已过期")
        }
        if let failure = result.failure {
            return .failed(failure)
        }
        return .failed("Muse 没有返回文字回复")
    }

    // MARK: - 连接

    private enum CredentialsOutcome {
        case ok(MuseGatewayCredentials)
        case needsAuth
        case unavailable(String)
        case stopped
    }

    private enum ConnectOutcome {
        case ok(MuseNoiseConnection)
        case needsAuth
        case unavailable(String)
        case stopped
    }

    private func connect(cookieHeader: String) async -> ConnectOutcome {
        var lastError: String?

        for attempt in 0..<3 {
            if attempt > 0 {
                do {
                    try await sleep(seconds: 0.8)
                } catch {
                    return .stopped
                }
            }
            if cancelled || Task.isCancelled { return .stopped }

            let gatewayCredentials: MuseGatewayCredentials
            switch await credentials(cookieHeader: cookieHeader, forceRefresh: attempt > 0) {
            case .ok(let value):
                gatewayCredentials = value
            case .needsAuth:
                return .needsAuth
            case .unavailable(let reason):
                return .unavailable(reason)
            case .stopped:
                return .stopped
            }

            let baseURL: URL
            if attempt == 0 {
                baseURL = Self.resolveNoiseWebSocketURL(gatewayCredentials.gatewayURL)
            } else {
                baseURL = Self.defaultNoiseURL
            }
            guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
                lastError = "Muse 网关地址无效"
                continue
            }
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "vm_id", value: gatewayCredentials.vmID))
            items.append(URLQueryItem(name: "auth_token", value: gatewayCredentials.authToken))
            if let notaryToken = gatewayCredentials.notaryToken, !notaryToken.isEmpty {
                items.append(URLQueryItem(name: "notary_token", value: notaryToken))
            }
            items.append(URLQueryItem(name: "app_id", value: "hatch-web"))
            items.append(URLQueryItem(name: "request_id", value: UUID().uuidString.lowercased()))
            components.queryItems = items
            guard let wsURL = components.url else {
                lastError = "Muse 网关地址无效"
                continue
            }

            let session = URLSession(configuration: Self.webSocketConfiguration())
            var request = URLRequest(url: wsURL)
            request.timeoutInterval = 12
            let socket = session.webSocketTask(with: request)
            socket.maximumMessageSize = 16 * 1024 * 1024
            socket.resume()
            let channel = MuseWSChannel(socket: socket)
            activeChannel = channel

            do {
                let noise = MuseNoiseInitiator()
                try await channel.send(try noise.message1())

                let read = await channel.next(timeout: 15)
                let message2: Data
                switch read {
                case .message(let value):
                    message2 = value
                case .timeout:
                    activeChannel = nil
                    channel.close()
                    session.invalidateAndCancel()
                    lastError = "Muse Noise WS 连接超时"
                    if cancelled || Task.isCancelled { return .stopped }
                    continue
                case .closed:
                    activeChannel = nil
                    channel.close()
                    session.invalidateAndCancel()
                    lastError = "Muse Noise WS 连接失败"
                    if cancelled || Task.isCancelled { return .stopped }
                    continue
                }

                let payload = try noise.readMessage2(message2)
                if payload.range(of: Data("confidential".utf8)) != nil {
                    activeChannel = nil
                    channel.close()
                    session.invalidateAndCancel()
                    return .unavailable("Muse 机密实例需要网页端，已回到网页会话")
                }

                try await channel.send(try noise.message3())
                let keys = try noise.transportKeys()
                let transport = MuseNoiseTransport(sendKey: keys.send, recvKey: keys.recv)
                let connection = MuseNoiseConnection(channel: channel, session: session, transport: transport)
                activeChannel = nil
                if cancelled || Task.isCancelled {
                    connection.close()
                    return .stopped
                }
                return .ok(connection)
            } catch {
                activeChannel = nil
                channel.close()
                session.invalidateAndCancel()
                if cancelled || Task.isCancelled { return .stopped }
                lastError = error.localizedDescription
                continue
            }
        }

        return .unavailable(lastError ?? "Muse Noise 连接失败，已回到网页会话")
    }

    private func credentials(cookieHeader: String, forceRefresh: Bool) async -> CredentialsOutcome {
        if !forceRefresh, let cached = Self.cachedCredentials(for: profileID) {
            return .ok(cached)
        }
        if forceRefresh {
            Self.credentialsCache[profileID] = nil
        }

        let outcome = await fetchGatewayCredentials(cookieHeader: cookieHeader)
        switch outcome {
        case .ok(let value):
            Self.cacheCredentials(value, for: profileID)
        case .needsAuth:
            Self.credentialsCache[profileID] = nil
        default:
            break
        }
        return outcome
    }

    private func fetchGatewayCredentials(cookieHeader: String) async -> CredentialsOutcome {
        let deadline = Date().addingTimeInterval(50)
        var leased: (vmID: String, vmName: String, gatewayURL: String)?
        var fatalStatus: String?
        var lastLeaseError: String?
        var consecutiveNetworkErrors = 0
        var round = 0

        while round < 14 {
            if cancelled || Task.isCancelled { return .stopped }
            let remaining = deadline.timeIntervalSinceNow
            if remaining < 2 { break }

            if round % 3 == 0 {
                _ = try? await postJSON(
                    path: "/api/hatch/vm/wake",
                    body: ["retry_count": round],
                    cookieHeader: cookieHeader,
                    timeout: min(remaining, 4)
                )
            }

            for vmType in ["standard", "hatch_vm"] {
                let stepRemaining = deadline.timeIntervalSinceNow
                if stepRemaining < 2 { break }
                do {
                    let response = try await postJSONWithRetry(
                        path: "/api/hatch/lease-vm",
                        body: ["vmType": vmType],
                        cookieHeader: cookieHeader,
                        timeout: min(stepRemaining, 15)
                    )
                    consecutiveNetworkErrors = 0
                    if response.status == 401 || response.status == 403 {
                        return .needsAuth
                    }
                    guard (200..<300).contains(response.status) else { continue }
                    guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
                        continue
                    }
                    let status = json["status"] as? String ?? ""
                    let gatewayURL = json["gatewayUrl"] as? String ?? ""
                    let vmName = json["vmName"] as? String ?? ""
                    let vmIDField = json["vmId"] as? String ?? ""
                    let vmID = vmIDField.isEmpty ? vmName : vmIDField
                    if status == "assigned", !gatewayURL.isEmpty, !vmID.isEmpty {
                        leased = (vmID, vmName.isEmpty ? vmID : vmName, gatewayURL)
                        break
                    }
                    let lowered = status
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    if ["error", "failed", "disconnected", "suspended", "banned", "denied", "disabled"]
                        .contains(lowered) {
                        fatalStatus = status
                        break
                    }
                } catch {
                    if cancelled || Task.isCancelled { return .stopped }
                    consecutiveNetworkErrors += 1
                    lastLeaseError = error.localizedDescription
                    if consecutiveNetworkErrors >= 3 { break }
                }
            }

            if leased != nil || fatalStatus != nil { break }
            if consecutiveNetworkErrors >= 3 { break }
            if round < 13 {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0.2 { break }
                do {
                    try await sleep(seconds: min(remaining, 1.8))
                } catch {
                    return .stopped
                }
            }
            round += 1
        }

        guard let leased else {
            let reason = fatalStatus.map { "Muse VM 状态异常（\($0)）" }
                ?? lastLeaseError.map { "Muse lease-vm 失败：\($0)" }
                ?? "Muse VM 暂未分配"
            return .unavailable("\(reason)，已回到网页会话")
        }

        let tokenResponse: MuseHTTPResponse
        do {
            tokenResponse = try await postJSONWithRetry(
                path: "/api/hatch/token",
                body: ["vmAddress": leased.gatewayURL, "vmName": leased.vmName],
                cookieHeader: cookieHeader,
                timeout: 30
            )
        } catch {
            if cancelled || Task.isCancelled { return .stopped }
            return .unavailable("Muse 获取 token 失败：\(error.localizedDescription)")
        }
        if tokenResponse.status == 401 || tokenResponse.status == 403 {
            return .needsAuth
        }
        guard let tokenJSON = try? JSONSerialization.jsonObject(with: tokenResponse.data) as? [String: Any],
              let authToken = tokenJSON["token"] as? String,
              !authToken.isEmpty else {
            return .unavailable("Muse 缺少 gateway auth_token，已回到网页会话")
        }

        var notaryToken = tokenJSON["notary_token"] as? String
        if notaryToken?.isEmpty != false {
            if let response = try? await postJSON(
                path: "/api/hatch/noise-notary-token",
                body: ["vmName": leased.vmName],
                cookieHeader: cookieHeader,
                timeout: 15
            ),
               let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] {
                notaryToken = (json["notaryToken"] as? String) ?? (json["notary_token"] as? String)
            }
        }
        if let notaryToken, notaryToken.hasPrefix("delegation.") {
            return .unavailable("Muse 机密实例需要网页端，已回到网页会话")
        }

        return .ok(
            MuseGatewayCredentials(
                vmID: leased.vmID,
                vmName: leased.vmName,
                gatewayURL: leased.gatewayURL,
                authToken: authToken,
                notaryToken: (notaryToken?.isEmpty == true ? nil : notaryToken)
            )
        )
    }

    // MARK: - 从 /chat/history 补拉最后一条助手回复

    private func fetchLastHistoryText(
        connection: MuseNoiseConnection,
        sentNodeID: String
    ) async -> String? {
        do {
            let result = try await connection.unary(
                service: 0,
                verb: "GET",
                path: "/chat/history?limit=15",
                body: Data(),
                timeout: 8
            )
            guard (200..<300).contains(Int(result.status)), !result.data.isEmpty else { return nil }
            let json = try JSONSerialization.jsonObject(with: result.data, options: [.fragmentsAllowed])
            return Self.lastAssistantHistoryText(json, sentNodeID: sentNodeID)
        } catch {
            return nil
        }
    }

    private static func lastAssistantHistoryText(_ json: Any, sentNodeID: String) -> String? {
        guard let root = historyRoot(json) else { return nil }
        let rawEntries: [Any]
        if let entries = root["chat_events"] as? [Any] {
            rawEntries = entries
        } else if let entries = root["messages"] as? [Any] {
            rawEntries = entries
        } else if let entries = root["items"] as? [Any] {
            rawEntries = entries
        } else {
            return nil
        }
        let entries = rawEntries.compactMap { $0 as? [String: Any] }
        guard !entries.isEmpty else { return nil }

        let matchedUserIndex = entries.lastIndex { entry in
            historyRole(entry) == "user" && historyEntryMatchesID(entry, target: sentNodeID)
        }
        let startIndex: Int
        if let matchedUserIndex {
            startIndex = matchedUserIndex + 1
        } else if let lastUserIndex = entries.lastIndex(where: { historyRole($0) == "user" }) {
            startIndex = lastUserIndex + 1
        } else {
            startIndex = 0
        }
        guard startIndex < entries.count else { return nil }

        for entry in entries[startIndex...].reversed() {
            guard historyRole(entry) == "assistant" else { continue }
            let payload = entry["payload"] as? [String: Any] ?? entry
            if let text = historyEntryText(entry, payload: payload),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }

    private static func historyRoot(_ json: Any) -> [String: Any]? {
        if let dict = json as? [String: Any] {
            if let data = dict["data"] as? [String: Any] { return data }
            return dict
        }
        return nil
    }

    private static func historyRole(_ entry: [String: Any]) -> String {
        let payload = entry["payload"] as? [String: Any] ?? entry
        if let role = (entry["role"] as? String) ?? (payload["role"] as? String) {
            return role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let event = ((entry["event"] as? String)
            ?? (entry["type"] as? String)
            ?? (payload["type"] as? String)
            ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if event == "message.user" || event.hasSuffix(".user") { return "user" }
        if event == "message.assistant" || event.hasSuffix(".assistant") { return "assistant" }
        return event
    }

    private static func historyEntryMatchesID(_ entry: [String: Any], target: String) -> Bool {
        guard !target.isEmpty else { return false }
        let payload = entry["payload"] as? [String: Any] ?? entry
        for container in [entry, payload] {
            for key in ["node_id", "message_id", "id", "reply_to_message_id"] {
                if let value = container[key] as? String, value == target {
                    return true
                }
            }
        }
        return false
    }

    private static func historyEntryText(_ entry: [String: Any], payload: [String: Any]) -> String? {
        for container in [entry, payload] {
            for key in ["display_text", "content", "text"] {
                if let text = container[key] as? String, !text.isEmpty {
                    return text
                }
            }
        }
        for container in [entry, payload] {
            if let text = messageContentText(container), !text.isEmpty {
                return text
            }
        }
        if let transcript = transcriptValue(payload["transcript"]) {
            if let text = transcript["displayText"] as? String, !text.isEmpty {
                return text
            }
            if let text = transcriptText(transcript) {
                return text
            }
        }
        if let transcript = transcriptValue(entry["transcript"]) {
            if let text = transcript["displayText"] as? String, !text.isEmpty {
                return text
            }
            if let text = transcriptText(transcript) {
                return text
            }
        }
        return nil
    }

    // MARK: - 账号自己的 Cookie 与 HTTP

    private struct MuseHTTPResponse {
        let status: Int
        let data: Data
    }

    private static func cookieHeader(for profileID: UUID) async -> String {
        guard #available(iOS 17.0, *) else { return "" }
        let store = WKWebsiteDataStore(forIdentifier: profileID).httpCookieStore
        let all: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let museCookies = all.filter { cookie in
            let domain = cookie.domain
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domain == "muse.ai" || domain.hasSuffix(".muse.ai")
        }
        guard !museCookies.isEmpty else { return "" }
        return museCookies
            .sorted { $0.path.count > $1.path.count }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    private static func storeCookies(from response: URLResponse, for profileID: UUID) async {
        guard #available(iOS 17.0, *),
              let http = response as? HTTPURLResponse,
              let url = http.url else { return }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                headers[key] = value
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        guard !cookies.isEmpty else { return }
        let store = WKWebsiteDataStore(forIdentifier: profileID).httpCookieStore
        for cookie in cookies {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) {
                    continuation.resume()
                }
            }
        }
    }

    private static func applyMuseHeaders(
        to request: inout URLRequest,
        cookieHeader: String,
        accept: String
    ) {
        if !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue(
            "\"Chromium\";v=\"136\", \"Google Chrome\";v=\"136\", \"Not.A/Brand\";v=\"99\"",
            forHTTPHeaderField: "sec-ch-ua"
        )
        request.setValue("?0", forHTTPHeaderField: "sec-ch-ua-mobile")
        request.setValue("\"macOS\"", forHTTPHeaderField: "sec-ch-ua-platform")
    }

    private func postJSON(
        path: String,
        body: [String: Any],
        cookieHeader: String,
        timeout: TimeInterval
    ) async throws -> MuseHTTPResponse {
        guard let url = URL(string: "\(Self.origin)\(path)") else {
            throw MuseNoiseError.handshake("Muse 地址无效")
        }
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        Self.applyMuseHeaders(to: &request, cookieHeader: cookieHeader, accept: "application/json")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData

        let (data, response) = try await Self.httpSession.data(for: request)
        await Self.storeCookies(from: response, for: profileID)
        guard let http = response as? HTTPURLResponse else {
            throw MuseNoiseError.handshake("Muse 返回无效")
        }
        return MuseHTTPResponse(status: http.statusCode, data: data)
    }

    private func postJSONWithRetry(
        path: String,
        body: [String: Any],
        cookieHeader: String,
        timeout: TimeInterval
    ) async throws -> MuseHTTPResponse {
        do {
            return try await postJSON(
                path: path,
                body: body,
                cookieHeader: cookieHeader,
                timeout: timeout
            )
        } catch {
            if cancelled || Task.isCancelled { throw CancellationError() }
            do {
                try await sleep(seconds: 0.25)
            } catch {
                throw CancellationError()
            }
            return try await postJSON(
                path: path,
                body: body,
                cookieHeader: cookieHeader,
                timeout: timeout
            )
        }
    }

    private func sleep(seconds: TimeInterval) async throws {
        let nanoseconds = UInt64(max(seconds, 0) * 1_000_000_000)
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    private static func cachedCredentials(for profileID: UUID) -> MuseGatewayCredentials? {
        guard let entry = credentialsCache[profileID] else { return nil }
        guard entry.expiresAt > Date() else {
            credentialsCache[profileID] = nil
            return nil
        }
        return entry.credentials
    }

    private static func cacheCredentials(_ credentials: MuseGatewayCredentials, for profileID: UUID) {
        if credentialsCache.count > 64 {
            credentialsCache.removeAll()
        }
        credentialsCache[profileID] = (
            credentials: credentials,
            expiresAt: Date().addingTimeInterval(credentialsTTL)
        )
    }

    private static func webSocketConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        return configuration
    }

    /// 自建网关地址归一到 /v1/noise；公开网关和无法解析的地址回退默认 WS。
    private static func resolveNoiseWebSocketURL(_ gatewayURL: String) -> URL {
        let trimmed = gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultNoiseURL }

        let normalized: String
        if trimmed.hasPrefix("wss://") || trimmed.hasPrefix("ws://") {
            normalized = trimmed
        } else if trimmed.hasPrefix("https://") {
            normalized = "wss://" + trimmed.dropFirst("https://".count)
        } else if trimmed.hasPrefix("http://") {
            normalized = "ws://" + trimmed.dropFirst("http://".count)
        } else if trimmed.contains(".") {
            normalized = "wss://" + trimmed
        } else {
            return defaultNoiseURL
        }

        guard var components = URLComponents(string: normalized),
              let host = components.host?.lowercased() else {
            return defaultNoiseURL
        }
        let isPublicGateway = host == "hatch.metaaivm.com"
            || host.hasSuffix(".metaaivm.com")
            || host.hasSuffix(".muse.ai")
            || host.hasSuffix(".meta.ai")
        if isPublicGateway {
            let currentPath = components.path.hasSuffix("/")
                ? String(components.path.dropLast())
                : components.path
            if currentPath.isEmpty || !currentPath.hasSuffix("/v1/noise") {
                components.path = "/v1/noise"
            }
            components.query = nil
        }
        return components.url ?? defaultNoiseURL
    }
}

// MARK: - 读流与事件

private struct MuseChatStreamResult {
    var text: String
    var failure: String?
    var needsAuth = false
    var stopped = false
}

@MainActor
private final class MuseChatStreamReader {
    private let connection: MuseNoiseConnection
    private let chatStreamID: UInt64
    private let onPartial: (String) -> Void
    private let isCancelled: () -> Bool

    private var replyText = ""
    private var appendedMessageIDs: Set<String> = []
    private var curMessageHasText = false
    private var needParagraphSep = false
    private var sawMessageDone = false
    private var lastActivityCode = ""
    private var activeSubagentCount: UInt64 = 0
    private var chatStreamEnded = false
    private var lastMeaningfulEventAt = Date()
    private var settleDeadline: Date?
    private var rootCompletedBubbles = 0
    private var lastStatusSignature: String?
    private var rootAgentID: String?
    private var lastEmitAt = Date()
    private var lastEmitLength = 0
    private var hadProgress = false
    private var failure: String?
    private var needsAuth = false

    init(
        connection: MuseNoiseConnection,
        chatStreamID: UInt64,
        onPartial: @escaping (String) -> Void,
        isCancelled: @escaping () -> Bool
    ) {
        self.connection = connection
        self.chatStreamID = chatStreamID
        self.onPartial = onPartial
        self.isCancelled = isCancelled
    }

    func run() async -> MuseChatStreamResult {
        let startedAt = Date()
        let hardDeadline = startedAt.addingTimeInterval(360)
        var idleDeadline = startedAt.addingTimeInterval(90)
        var stopped = false
        var chatStreamErrorStatus: UInt64?
        var chatStreamErrorBody = Data()

        while Date() < idleDeadline && Date() < hardDeadline {
            if Task.isCancelled || isCancelled() {
                stopped = true
                break
            }

            while let line = connection.takeQueuedSubLine() {
                processEventLine(line)
            }
            if hadProgress {
                idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                hadProgress = false
            }
            if needsAuth || failure != nil { break }

            let now = Date()
            if let settle = settleDeadline, now >= settle {
                if !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emitIfNeeded(force: true)
                    return result(stopped: false)
                }
                settleDeadline = nil
            }

            let readTimeout: TimeInterval
            if let settle = settleDeadline {
                readTimeout = max(0.01, min(2.5, settle.timeIntervalSinceNow))
            } else {
                readTimeout = 2.5
            }

            let event: MuseStreamEvent?
            do {
                event = try await connection.readNextEvent(timeout: readTimeout)
            } catch is CancellationError {
                stopped = true
                break
            } catch {
                if isCancelled() || Task.isCancelled {
                    stopped = true
                    break
                }
                failure = error.localizedDescription
                break
            }

            guard let event else {
                if Task.isCancelled || isCancelled() {
                    stopped = true
                    break
                }
                if Date().timeIntervalSince(lastMeaningfulEventAt) < 60
                    && (isMuseWaitingActivity(lastActivityCode) || activeSubagentCount > 0) {
                    idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                }
                if let settle = settleDeadline, Date() >= settle,
                   !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emitIfNeeded(force: true)
                    return result(stopped: false)
                }
                if quietReady() {
                    emitIfNeeded(force: true)
                    return result(stopped: false)
                }
                continue
            }

            var stopReading = false
            switch event {
            case .response(let streamID, let status, let body, let endBody):
                if streamID == chatStreamID && !(200..<300).contains(Int(status)) {
                    chatStreamErrorStatus = status
                    chatStreamErrorBody.append(body)
                    if endBody {
                        let detail = Self.errorDetail(chatStreamErrorBody)
                        failure = detail.isEmpty
                            ? "Muse chat.stream 返回 HTTP \(status)"
                            : "Muse chat.stream 返回 HTTP \(status)：\(detail)"
                        stopReading = true
                    }
                    if stopReading { break }
                    continue
                }
                if streamID == chatStreamID && endBody {
                    noteChatStreamEnded()
                }
                connection.pushSubBytes(body)
            case .bodyChunk(let streamID, let data, let endBody):
                if streamID == chatStreamID {
                    if let status = chatStreamErrorStatus {
                        chatStreamErrorBody.append(data)
                        if endBody {
                            let detail = Self.errorDetail(chatStreamErrorBody)
                            failure = detail.isEmpty
                                ? "Muse chat.stream 返回 HTTP \(status)"
                                : "Muse chat.stream 返回 HTTP \(status)：\(detail)"
                            stopReading = true
                        }
                        if stopReading { break }
                        continue
                    }
                    if endBody { noteChatStreamEnded() }
                }
                connection.pushSubBytes(data)
            case .reset(let streamID, let code, let reason):
                if streamID == chatStreamID {
                    chatStreamEnded = true
                    if replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sawMessageDone {
                        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                        failure = trimmedReason.isEmpty
                            ? "Muse chat.stream 重置（\(code)）"
                            : "Muse chat.stream 重置（\(code)）：\(trimmedReason)"
                        stopReading = true
                    } else if sawMessageDone
                                && activeSubagentCount == 0
                                && !isMuseWaitingActivity(lastActivityCode)
                                && settleDeadline == nil
                                && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        settleDeadline = Date().addingTimeInterval(2.5)
                    }
                }
            }

            if stopReading { break }

            while let line = connection.takeQueuedSubLine() {
                processEventLine(line)
            }
            if hadProgress {
                idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                hadProgress = false
            }
            if needsAuth || failure != nil { break }

            if let settle = settleDeadline, Date() >= settle,
               !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emitIfNeeded(force: true)
                return result(stopped: false)
            }
            if quietReady() {
                emitIfNeeded(force: true)
                return result(stopped: false)
            }
        }

        if stopped || isCancelled() || Task.isCancelled {
            return result(stopped: true)
        }
        if !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emitIfNeeded(force: true)
            return result(stopped: false)
        }
        return result(stopped: false)
    }

    private func result(stopped: Bool) -> MuseChatStreamResult {
        MuseChatStreamResult(
            text: replyText,
            failure: failure,
            needsAuth: needsAuth,
            stopped: stopped
        )
    }

    private func noteChatStreamEnded() {
        chatStreamEnded = true
        if sawMessageDone
            && activeSubagentCount == 0
            && !isMuseWaitingActivity(lastActivityCode)
            && settleDeadline == nil
            && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settleDeadline = Date().addingTimeInterval(2.5)
        }
    }

    private func quietReady() -> Bool {
        guard sawMessageDone,
              !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let elapsed = Date().timeIntervalSince(lastMeaningfulEventAt)
        if activeSubagentCount == 0
            && !isMuseWaitingActivity(lastActivityCode)
            && elapsed >= 8 {
            return true
        }
        if rootCompletedBubbles >= 2 && elapsed >= 12 { return true }
        return elapsed >= 60
    }

    private func emitIfNeeded(force: Bool = false) {
        guard !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !force,
           replyText.count - lastEmitLength < 8,
           Date().timeIntervalSince(lastEmitAt) < 0.04 {
            return
        }
        onPartial(replyText)
        lastEmitAt = Date()
        lastEmitLength = replyText.count
    }

    // MARK: - 事件处理

    private func processEventLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        let eventName = event["event"] as? String ?? ""
        let eventLower = eventName.lowercased()
        let payload = event["payload"] as? [String: Any] ?? [:]
        let subagent = isMuseSubagentEvent(event, payload: payload)
        let agentID = string(payload["agent_id"] ?? event["agent_id"])

        var statusSignatureChanged = false
        if eventLower == "agent.status" {
            let code = museStatusCode(payload)
            let count = (payload["count"] as? NSNumber)?.uint64Value
                ?? (payload["subagent_count"] as? NSNumber)?.uint64Value
                ?? 0
            let signature = "\(agentID ?? "")|\(code)|\(count)"
            if signature != lastStatusSignature {
                lastStatusSignature = signature
                statusSignatureChanged = true
            }
        }

        let isProgressEvent = eventLower.hasPrefix("delta.")
            || ["message.assistant", "message.tool", "message.part"].contains(eventLower)
            || eventLower.hasPrefix("subagent.")
            || (eventLower.hasPrefix("tool.") && !isMuseTerminalToolEvent(eventLower))
            || statusSignatureChanged
        if isProgressEvent {
            lastMeaningfulEventAt = Date()
            hadProgress = true
        }

        if !subagent,
           rootAgentID == nil,
           ["delta.message_start", "delta.message_done", "agent.status", "message.assistant"].contains(eventName) {
            rootAgentID = agentID
        }

        switch eventName {
        case "delta.message_start":
            if !subagent {
                curMessageHasText = false
                if sawMessageDone {
                    activeSubagentCount = 0
                    if isMuseWaitingActivity(lastActivityCode) {
                        lastActivityCode = "responding"
                    }
                }
            }
            settleDeadline = nil

        case "delta.text_append":
            if subagent {
                settleDeadline = nil
                return
            }
            guard let text = payload["text"] as? String else { return }
            if !text.isEmpty && sawMessageDone {
                activeSubagentCount = 0
                if isMuseWaitingActivity(lastActivityCode) {
                    lastActivityCode = "responding"
                }
            }
            if needParagraphSep && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.isEmpty {
                if !replyText.hasSuffix("\n") && !text.hasPrefix("\n") {
                    replyText += "\n\n"
                } else if !replyText.hasSuffix("\n\n") && !text.hasPrefix("\n") {
                    replyText += "\n"
                }
                needParagraphSep = false
            }
            replyText += text
            if !text.isEmpty {
                curMessageHasText = true
                if let messageID = museEventMessageID(event, payload: payload) {
                    appendedMessageIDs.insert(messageID)
                }
            }
            settleDeadline = nil
            lastMeaningfulEventAt = Date()
            emitIfNeeded()

        case "agent.status":
            if subagent
                || (rootAgentID != nil && agentID != nil && rootAgentID != agentID) {
                let code = museStatusCode(payload)
                if isMuseApprovalActivity(code) {
                    settleDeadline = nil
                } else if isMuseActiveActivity(code) {
                    settleDeadline = nil
                }
                return
            }
            let code = applyRootAgentStatus(payload: payload)
            if isMuseApprovalActivity(code) || isMuseActiveActivity(code) || activeSubagentCount > 0 {
                settleDeadline = nil
                return
            }
            if isMuseIdleActivity(code)
                && activeSubagentCount == 0
                && sawMessageDone
                && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                settleDeadline = Date().addingTimeInterval(2.5)
            }

        case "delta.message_done":
            if subagent {
                settleDeadline = nil
                return
            }
            var messageText = ""
            if let transcript = transcriptValue(payload["transcript"]),
               let text = transcriptText(transcript) {
                messageText = text
            }
            if messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for container in [event, payload] {
                    if let text = container["display_text"] as? String ?? container["content"] as? String,
                       !text.isEmpty {
                        messageText = text
                        break
                    }
                }
            }
            if !curMessageHasText,
               !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               messageText.trimmingCharacters(in: .whitespacesAndNewlines)
                    != replyText.trimmingCharacters(in: .whitespacesAndNewlines) {
                if !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    replyText += "\n\n"
                }
                replyText += messageText
                if let messageID = museEventMessageID(event, payload: payload) {
                    appendedMessageIDs.insert(messageID)
                }
                lastMeaningfulEventAt = Date()
                emitIfNeeded(force: true)
            }
            if subagent {
                settleDeadline = nil
                return
            }
            sawMessageDone = true
            rootCompletedBubbles += 1
            curMessageHasText = false
            needParagraphSep = !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if museTurnStillWorking(payload: payload) {
                    settleDeadline = nil
                } else {
                    let wait: TimeInterval = (isMuseIdleActivity(lastActivityCode) || chatStreamEnded) ? 2.5 : 4.5
                    settleDeadline = Date().addingTimeInterval(wait)
                }
            }

        case "message.assistant":
            if subagent {
                settleDeadline = nil
                return
            }
            let messageID = museEventMessageID(event, payload: payload)
            var text = (event["display_text"] as? String)
                ?? (payload["display_text"] as? String)
                ?? (payload["content"] as? String)
            if text == nil,
               let transcript = transcriptValue(payload["transcript"]) {
                text = (transcript["displayText"] as? String) ?? transcriptText(transcript)
            }
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = appendBubbleText(text, messageID: messageID)
            }
            sawMessageDone = true
            rootCompletedBubbles += 1
            needParagraphSep = !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if museTurnStillWorking(payload: payload) {
                    settleDeadline = nil
                } else {
                    let wait: TimeInterval = (isMuseIdleActivity(lastActivityCode) || chatStreamEnded) ? 2.5 : 4.5
                    settleDeadline = Date().addingTimeInterval(wait)
                }
            }

        default:
            if (eventLower.hasPrefix("tool.")
                || eventLower.contains("tool_call")
                || eventLower.contains("tool_use"))
                && !isMuseTerminalToolEvent(eventLower) {
                settleDeadline = nil
            }
            if eventLower.contains("approval")
                || eventLower.contains("permission")
                || eventLower.contains("confirm")
                || eventLower.contains("consent") {
                settleDeadline = nil
            }
        }
    }

    @discardableResult
    private func appendBubbleText(_ rawText: String, messageID: String?) -> Bool {
        let clean = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        if let messageID, appendedMessageIDs.contains(messageID) {
            return false
        }
        if replyText.trimmingCharacters(in: .whitespacesAndNewlines) == clean
            || replyText.contains(clean) {
            if let messageID { appendedMessageIDs.insert(messageID) }
            return false
        }
        if !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            replyText += "\n\n"
        }
        replyText += clean
        if let messageID { appendedMessageIDs.insert(messageID) }
        lastMeaningfulEventAt = Date()
        emitIfNeeded()
        return true
    }

    private func applyRootAgentStatus(payload: [String: Any]) -> String {
        if let count = payload["count"] as? NSNumber {
            activeSubagentCount = count.uint64Value
        } else if let count = payload["subagent_count"] as? NSNumber {
            activeSubagentCount = count.uint64Value
        } else {
            activeSubagentCount = 0
        }
        let code = museStatusCode(payload)
        lastActivityCode = code
        return code
    }

    private static func errorDetail(_ data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let dict = json as? [String: Any] {
                for key in ["error", "message", "detail"] {
                    if let text = dict[key] as? String, !text.isEmpty {
                        return String(text.prefix(180))
                    }
                }
            }
            if let text = json as? String {
                return String(text.prefix(180))
            }
        }
        let text = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(text.prefix(180))
    }
}

// MARK: - 事件与历史用到的判断

private func string(_ value: Any?) -> String? {
    guard let value = value as? String else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func museStatusCode(_ payload: [String: Any]) -> String {
    for key in ["activity_code", "status", "state", "phase", "activity"] {
        if let value = payload[key] as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty { return trimmed }
        }
    }
    return ""
}

private func isMuseSubagentEvent(_ event: [String: Any], payload: [String: Any]) -> Bool {
    for container in [event, payload] {
        for key in ["stream_lane", "transcript_surface"] {
            if let value = container[key] as? String,
               value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "subagent" {
                return true
            }
        }
    }
    return false
}

private func isMuseIdleActivity(_ code: String) -> Bool {
    ["", "idle", "ready", "done", "completed", "finished", "stopped", "error", "failed",
     "available", "standby", "online", "sleeping", "waiting_for_user", "waiting_input"]
        .contains(code)
}

private func isMuseWaitingActivity(_ code: String) -> Bool {
    ["waiting_for_subagents", "waiting_subagent", "running_tool", "executing", "tool_use",
     "tool_call", "subagent_running"]
        .contains(code)
}

private func isMuseActiveActivity(_ code: String) -> Bool {
    !code.isEmpty && !isMuseIdleActivity(code)
}

private func isMuseApprovalActivity(_ code: String) -> Bool {
    let lower = code.lowercased()
    return lower.contains("approv")
        || lower.contains("permission")
        || lower.contains("consent")
        || lower.contains("confirm")
}

private func isMuseTerminalToolEvent(_ eventLower: String) -> Bool {
    ["result", "done", "complete", "finish", "end", "error", "fail", "cancel"]
        .contains { eventLower.contains($0) }
}

private func museEventMessageID(_ event: [String: Any], payload: [String: Any]) -> String? {
    if let value = string(event["message_id"] ?? payload["message_id"]) {
        return value
    }
    return nil
}

private func museMessageDoneHasPendingWork(_ payload: [String: Any]) -> Bool {
    let stopReason = ((payload["stop_reason"] as? String) ?? (payload["finish_reason"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    if ["tool_use", "tool_calls", "requires_action", "approval"].contains(stopReason) {
        return true
    }
    let status = (payload["status"] as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    if ["waiting_approval", "pending_approval", "in_progress", "running"].contains(status) {
        return true
    }
    if let actions = payload["actions"] as? [Any], !actions.isEmpty {
        return true
    }
    if let job = payload["background_job_id"] as? String, !job.trimmingCharacters(in: .whitespaces).isEmpty {
        return true
    }
    if payload["is_background"] as? Bool == true {
        return true
    }
    if let placeholders = payload["placeholders"] as? [Any] {
        for placeholder in placeholders.compactMap({ $0 as? [String: Any] }) {
            if placeholder["resolved"] as? Bool == false { return true }
            let state = (placeholder["status"] as? String ?? "").lowercased()
            if ["active", "pending", "queued", "running", "generating", "in_progress"].contains(state) {
                return true
            }
        }
    }
    return false
}

private func museTurnStillWorking(payload: [String: Any]) -> Bool {
    museMessageDoneHasPendingWork(payload) || isMuseWaitingActivity(museStatusCode(payload))
}

private func transcriptValue(_ raw: Any?) -> [String: Any]? {
    if let dict = raw as? [String: Any] { return dict }
    if let string = raw as? String,
       let data = string.data(using: .utf8),
       let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        return dict
    }
    return nil
}

private func transcriptText(_ transcript: [String: Any]) -> String? {
    guard let messages = transcript["messages"] as? [Any] else { return nil }
    let parsed = messages.compactMap { $0 as? [String: Any] }
    guard !parsed.isEmpty else { return nil }
    let startIndex = parsed.lastIndex { ($0["role"] as? String) == "user" }.map { $0 + 1 } ?? 0
    guard startIndex < parsed.count else { return nil }
    for message in parsed[startIndex...].reversed() {
        guard (message["role"] as? String) == "assistant" else { continue }
        if let text = messageContentText(message), !text.isEmpty {
            return text
        }
    }
    return nil
}

private func messageContentText(_ message: [String: Any]) -> String? {
    if let text = message["content"] as? String { return text }
    guard let parts = message["content"] as? [Any] else { return nil }
    var result = ""
    for part in parts.compactMap({ $0 as? [String: Any] }) {
        if let text = part["text"] as? String {
            result += text
        }
    }
    return result.isEmpty ? nil : result
}
