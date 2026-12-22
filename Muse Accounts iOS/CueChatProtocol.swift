import Foundation

enum CueChatError: LocalizedError {
    case needsAuth(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .needsAuth(let message), .unavailable(let message):
            return message
        }
    }
}

enum CueWSReadResult {
    case message(String)
    case timeout
    case closed(String?)
}

/// 一条 Socket.IO WebSocket 连接：一次只允许一个 receive 挂起，超时只是不占用等待者。
@MainActor
final class CueWSChannel {
    private let socket: URLSessionWebSocketTask
    private var buffer: [String] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<CueWSReadResult, Never>)] = []
    private var finished = false
    private var receiving = false
    private var closeReason: String?

    init(socket: URLSessionWebSocketTask) {
        self.socket = socket
        startReceive()
    }

    func send(_ text: String) async throws {
        try await socket.send(.string(text))
    }

    func next(timeout: TimeInterval) async -> CueWSReadResult {
        if !buffer.isEmpty {
            return .message(buffer.removeFirst())
        }
        if finished { return .closed(closeReason) }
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
        resumeWaiters(.closed(nil))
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
            let text: String?
            switch message {
            case .string(let value):
                text = value
            case .data(let data):
                text = String(data: data, encoding: .utf8)
            @unknown default:
                text = nil
            }
            if let text {
                if waiters.isEmpty {
                    buffer.append(text)
                } else {
                    let waiter = waiters.removeFirst()
                    waiter.continuation.resume(returning: .message(text))
                }
            }
            startReceive()
        case .failure(let error):
            finished = true
            closeReason = error.localizedDescription
            resumeWaiters(.closed(closeReason))
        }
    }

    private func timeout(waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: .timeout)
    }

    private func resumeWaiters(_ result: CueWSReadResult) {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(returning: result)
        }
    }
}

/// 一个 Cue 账号一次直连发送：用账号自己的网页 Cookie 连接 Cue 的实时通道，
/// 发送消息并累积回复与附件；协议处理不了时交给调用方回到网页会话。
@MainActor
final class CueChatClient {
    private let profileID: UUID
    private let agent: CueAgentProfile?
    private var cancelled = false
    private var activeChannel: CueWSChannel?

    private static let webSocketConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 600
        return configuration
    }()

    private static let sharedWebSocketSession = URLSession(configuration: webSocketConfiguration)

    private static func webSocketSession(for profileID: UUID) -> URLSession {
        ProfileProxySupport.session(
            for: profileID,
            base: webSocketConfiguration,
            shared: sharedWebSocketSession
        )
    }

    init(profileID: UUID, agent: CueAgentProfile? = nil) {
        self.profileID = profileID
        self.agent = agent
    }

    func cancel() {
        cancelled = true
        activeChannel?.close()
        activeChannel = nil
    }

    func send(
        prompt: String,
        attachments: [MuseUploadAttachment] = [],
        autoApprove: MuseAutoApprovePolicy? = nil,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalOption, Int) -> Void)? = nil,
        onAttachmentsUploaded: (@MainActor () -> Void)? = nil,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)? = nil
    ) async -> MuseChatOutcome {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty || !attachments.isEmpty else { return .failed("消息为空") }
        if !attachments.isEmpty {
            return .unavailable("Cue 直连暂不支持附件，已回到网页会话")
        }
        if cancelled || Task.isCancelled { return .stopped }

        let cookieHeader = await CueHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth("缺少 Cue 登录 Cookie")
        }
        if cancelled || Task.isCancelled { return .stopped }
        let token = CueHTTP.token(from: cookieHeader)

        let sessionUID: String
        if let raw = agent?.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            sessionUID = CueProtocol.normalizeSessionUID(raw) ?? raw
        } else {
            switch await CueProtocol.resolveSessionUID(
                profileID: profileID,
                preferredSessionUID: agent?.sessionUID
            ) {
            case .success(let uid):
                sessionUID = uid
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable(message)
            }
        }
        if cancelled || Task.isCancelled { return .stopped }

        let effectivePrompt = CueProtocol.formatRolePrompt(agent, content: trimmedPrompt)
        let channel: CueWSChannel
        do {
            channel = try await openSocket(
                cookieHeader: cookieHeader,
                token: token,
                sessionUID: sessionUID
            )
        } catch let error as CueChatError {
            return outcome(for: error)
        } catch {
            if cancelled || Task.isCancelled { return .stopped }
            return .unavailable("Cue 连接失败：\(error.localizedDescription)，已回到网页会话")
        }
        activeChannel = channel
        defer {
            channel.close()
            activeChannel = nil
        }
        if cancelled || Task.isCancelled { return .stopped }

        let messageID = CueProtocol.newCueID22()
        let sentAt = CueProtocol.nowMs()
        let userBody: [String: Any] = [
            "id": messageID,
            "type": "user_message",
            "sessionId": sessionUID,
            "timestamp": sentAt,
            "agentVersion": "agent",
            "messageType": "text",
            "content": effectivePrompt
        ]
        let userEvent: [Any] = ["message", userBody]
        guard let userJSON = CueJSON.string(from: userEvent) else {
            return .unavailable("Cue user_message 编码失败，已回到网页会话")
        }
        do {
            try await channel.send("42\(userJSON)")
        } catch {
            if cancelled || Task.isCancelled { return .stopped }
            return .unavailable("Cue user_message 发送失败，已回到网页会话")
        }

        var accumulator = CueStreamAccumulator()
        accumulator.expectedUserMsgID = messageID
        accumulator.sendStartedMs = sentAt
        let totalDeadline = Date().addingTimeInterval(600)
        var settleGraceDeadline: Date?
        var lastActivity = Date()
        var lastEmitted = ""

        sendLoop: while Date() < totalDeadline {
            if cancelled || Task.isCancelled { return .stopped }
            let now = Date()
            let stepTimeout: TimeInterval
            if let grace = settleGraceDeadline {
                if now >= grace { break sendLoop }
                stepTimeout = grace.timeIntervalSince(now)
            } else {
                stepTimeout = min(totalDeadline.timeIntervalSince(now), 30)
            }
            switch await channel.next(timeout: max(stepTimeout, 0.01)) {
            case .message(let text):
                lastActivity = Date()
                if text == "2" {
                    try? await channel.send("3")
                    continue
                }
                if let (_, payload) = parseSocketIOEvent(text) {
                    let changed = accumulator.pushFrame(payload, targetSessionID: sessionUID)
                    if changed {
                        let current = accumulator.combinedText()
                        if !current.isEmpty && current != lastEmitted {
                            lastEmitted = current
                            onPartial(current)
                        }
                    }
                    if accumulator.settled {
                        if settleGraceDeadline == nil {
                            let current = accumulator.combinedText()
                            let delay: TimeInterval = (
                                current.isEmpty && accumulator.attachments.isEmpty
                            ) ? 0.8 : 0.6
                            settleGraceDeadline = Date().addingTimeInterval(delay)
                        }
                    } else {
                        settleGraceDeadline = nil
                    }
                }
            case .timeout:
                if settleGraceDeadline != nil { break sendLoop }
                if Date().timeIntervalSince(lastActivity) >= 90 { break sendLoop }
            case .closed(_):
                break sendLoop
            }
        }

        if cancelled || Task.isCancelled { return .stopped }
        let text = accumulator.combinedText()
        if text.isEmpty && accumulator.attachments.isEmpty {
            if let error = accumulator.errorMsg, !error.isEmpty {
                return .unavailable(error)
            }
            return .unavailable("Cue 未返回有效回复，已回到网页会话")
        }

        let media = await resolveMedia(
            attachments: accumulator.attachments,
            text: text,
            cookieHeader: cookieHeader
        )
        if cancelled || Task.isCancelled { return .stopped }
        if !media.isEmpty { onMedia?(media) }
        return .success(text)
    }

    func resolveApproval(
        approval: MuseApprovalRequest,
        decision: MuseApprovalOption,
        autoApprove: MuseAutoApprovePolicy? = nil,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalOption, Int) -> Void)? = nil,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)? = nil
    ) async -> MuseChatOutcome {
        if cancelled || Task.isCancelled { return .stopped }
        return .unavailable("Cue 直连没有需要处理的审批")
    }

    private func outcome(for error: CueChatError) -> MuseChatOutcome {
        switch error {
        case .needsAuth(let message):
            return .needsAuth(message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    // MARK: - Socket.IO 连接

    private func openSocket(
        cookieHeader: String,
        token: String?,
        sessionUID: String
    ) async throws -> CueWSChannel {
        guard var components = URLComponents(string: "wss://api.manus.im/socket.io/") else {
            throw CueChatError.unavailable("Cue WS 地址无效")
        }
        let timezone = TimeZone.current.identifier.isEmpty
            ? "Asia/Shanghai"
            : TimeZone.current.identifier
        components.queryItems = [
            URLQueryItem(name: "EIO", value: "4"),
            URLQueryItem(name: "transport", value: "websocket"),
            URLQueryItem(name: "locale", value: "zh-CN"),
            URLQueryItem(name: "tz", value: timezone),
            URLQueryItem(name: "clientType", value: "web"),
            URLQueryItem(name: "x-product-name", value: "manus-agents"),
            URLQueryItem(name: "branch", value: ""),
            URLQueryItem(name: "maxSessionSubscriptions", value: "16"),
            URLQueryItem(name: "sessionViewUpdates", value: "1")
        ]
        guard let url = components.url else {
            throw CueChatError.unavailable("Cue WS 地址无效")
        }
        if let proxyError = ProfileProxySupport.poolUnavailableMessage(for: profileID) {
            throw CueChatError.unavailable("\(proxyError)，已回到网页会话")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(CueHTTP.webOrigin, forHTTPHeaderField: "Origin")
        request.setValue(CueHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        let socket = Self.webSocketSession(for: profileID).webSocketTask(with: request)
        socket.maximumMessageSize = 16 * 1024 * 1024
        socket.resume()
        let channel = CueWSChannel(socket: socket)

        let openDeadline = Date().addingTimeInterval(10)
        openLoop: while true {
            let remaining = openDeadline.timeIntervalSinceNow
            if remaining <= 0 {
                channel.close()
                throw CueChatError.unavailable("Cue Engine.IO open 超时")
            }
            switch await channel.next(timeout: remaining) {
            case .message(let text):
                if text.hasPrefix("0") { break openLoop }
                if text == "2" { try? await channel.send("3") }
            case .timeout:
                channel.close()
                throw CueChatError.unavailable("Cue Engine.IO open 超时")
            case .closed(let reason):
                channel.close()
                let detail = reason?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw CueChatError.unavailable(
                    detail.isEmpty
                        ? "Cue Engine.IO open 读取失败"
                        : "Cue Engine.IO open 读取失败：\(detail)"
                )
            }
        }

        let connectPacket: String
        if let token, !token.isEmpty,
           let json = CueJSON.string(from: ["token": token] as [String: Any]) {
            connectPacket = "40\(json)"
        } else {
            connectPacket = "40"
        }
        do {
            try await channel.send(connectPacket)
        } catch {
            channel.close()
            throw CueChatError.unavailable("Cue Socket.IO CONNECT 发送失败")
        }

        let ackDeadline = Date().addingTimeInterval(10)
        ackLoop: while true {
            let remaining = ackDeadline.timeIntervalSinceNow
            if remaining <= 0 {
                channel.close()
                throw CueChatError.unavailable("Cue Socket.IO CONNECT 确认超时")
            }
            switch await channel.next(timeout: remaining) {
            case .message(let text):
                if text == "2" {
                    try? await channel.send("3")
                    continue ackLoop
                }
                if text.hasPrefix("40") { break ackLoop }
                if text.hasPrefix("44") {
                    channel.close()
                    throw CueChatError.needsAuth("Cue Socket.IO 鉴权失败: \(text)")
                }
            case .timeout:
                channel.close()
                throw CueChatError.unavailable("Cue Socket.IO CONNECT 确认超时")
            case .closed(let reason):
                channel.close()
                let detail = reason?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw CueChatError.unavailable(
                    detail.isEmpty
                        ? "Cue Socket.IO CONNECT 确认失败"
                        : "Cue Socket.IO CONNECT 确认失败：\(detail)"
                )
            }
        }

        let joinBody: [String: Any] = [
            "id": CueProtocol.newCueID22(),
            "type": "join_session",
            "sessionId": sessionUID,
            "lastMessageId": "new_session",
            "version": 2,
            "timestamp": CueProtocol.nowMs()
        ]
        let joinEvent: [Any] = ["message", joinBody]
        guard let joinJSON = CueJSON.string(from: joinEvent) else {
            channel.close()
            throw CueChatError.unavailable("Cue join_session 编码失败")
        }
        do {
            try await channel.send("42\(joinJSON)")
        } catch {
            channel.close()
            throw CueChatError.unavailable("Cue join_session 发送失败")
        }
        return channel
    }

    private func parseSocketIOEvent(_ text: String) -> (String, Any)? {
        guard text.hasPrefix("42") else { return nil }
        let rest = String(text.dropFirst(2))
        guard let start = rest.firstIndex(of: "[") else { return nil }
        let json = String(rest[start...])
        guard let array = CueJSON.object(from: Data(json.utf8)) as? [Any],
              array.count >= 2,
              let name = array[0] as? String,
              name == "message" else {
            return nil
        }
        return (name, array[1])
    }

    // MARK: - 累积实时事件

    private struct CueStreamAccumulator {
        var streams: [String: String] = [:]
        var activeOrder: [String] = []
        var seenDeltas: Set<String> = []
        var seenAttachments: Set<String> = []
        var attachments: [CueRemoteAttachment] = []
        var expectedUserMsgID: String?
        var sendStartedMs: UInt64 = 0
        var userMsgAcked = false
        var userMsgAckTs: UInt64?
        var lastEventID: String?
        var assistantMsgIDs: [String] = []
        var seenRunning = false
        var settled = false
        var errorMsg: String?

        mutating func recordEventID(_ event: [String: Any], topID: String?) {
            let candidate: String?
            if let id = event["id"] as? String {
                candidate = id
            } else {
                candidate = topID
            }
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                lastEventID = value
            }
        }

        mutating func pushSingleEvent(_ event: [String: Any], topID: String?) -> Bool {
            let eventType = (event["type"] as? String) ?? ""
            let eventTimestamp = CueJSON.uint64(event["timestamp"])
            let awaitingAck = expectedUserMsgID != nil && !userMsgAcked
            let cutoff: UInt64 = sendStartedMs > 2_000 ? sendStartedMs - 2_000 : 0
            let staleBeforeSend = sendStartedMs > 0
                && eventTimestamp.map { $0 < cutoff } == true

            switch eventType {
            case "chatDelta":
                if awaitingAck || staleBeforeSend { return false }
                if let ackTimestamp = userMsgAckTs,
                   let timestamp = eventTimestamp,
                   timestamp < ackTimestamp {
                    return false
                }
                let deltaID = (event["id"] as? String) ?? ""
                if !deltaID.isEmpty && !seenDeltas.insert(deltaID).inserted {
                    return false
                }
                let sender = (event["sender"] as? String) ?? "assistant"
                if sender != "assistant" { return false }
                let targetID = (event["targetEventId"] as? String) ?? "_default"
                let chunk = ((event["delta"] as? [String: Any])?["content"] as? String) ?? ""
                if chunk.isEmpty { return false }
                seenRunning = true
                settled = false
                if targetID != "_default" && !assistantMsgIDs.contains(targetID) {
                    assistantMsgIDs.append(targetID)
                }
                if streams[targetID] == nil {
                    activeOrder.append(targetID)
                }
                streams[targetID, default: ""].append(chunk)
                return true

            case "chat":
                let sender = (event["sender"] as? String) ?? ""
                if sender == "user" {
                    let eventID = (event["id"] as? String) ?? ""
                    if expectedUserMsgID == eventID && !eventID.isEmpty {
                        userMsgAcked = true
                        if let timestamp = eventTimestamp {
                            userMsgAckTs = timestamp
                        }
                        recordEventID(event, topID: topID)
                    } else if !awaitingAck && !staleBeforeSend {
                        recordEventID(event, topID: topID)
                    }
                    return false
                }
                if awaitingAck || staleBeforeSend || sender != "assistant" {
                    return false
                }
                recordEventID(event, topID: topID)
                if CueJSON.bool(event["noRender"]) == true
                    || CueJSON.bool(event["userCanceled"]) == true
                    || CueJSON.bool(event["fromSnapshot"]) == true {
                    return false
                }
                if let ackTimestamp = userMsgAckTs,
                   let timestamp = eventTimestamp,
                   timestamp < ackTimestamp {
                    return false
                }
                let messageID = (event["id"] as? String) ?? topID ?? "_default"
                let content = CueProtocol.extractEventContent(event)
                var changed = false
                if !content.isEmpty {
                    seenRunning = true
                    settled = false
                    if messageID != "_default" && !assistantMsgIDs.contains(messageID) {
                        assistantMsgIDs.append(messageID)
                    }
                    if streams[messageID] == nil {
                        activeOrder.append(messageID)
                    }
                    if streams[messageID] != content {
                        streams[messageID] = content
                        changed = true
                    }
                }
                for attachment in CueProtocol.extractEventAttachments(event) {
                    if seenAttachments.insert(attachment.url).inserted {
                        settled = false
                        attachments.append(attachment)
                        changed = true
                    }
                }
                if let errorType = CueJSON.string(event["errorType"]),
                   errorMsg == nil {
                    errorMsg = "Cue 响应异常: \(errorType)"
                }
                return changed

            case "statusUpdate":
                if awaitingAck || staleBeforeSend { return false }
                recordEventID(event, topID: topID)
                if CueJSON.bool(event["fromSnapshot"]) == true { return false }
                let status = (event["agentStatus"] as? String) ?? ""
                if ["running", "thinking", "working", "pending"].contains(status) {
                    seenRunning = true
                    settled = false
                    return false
                }
                if ["stopped", "error"].contains(status) {
                    if let ackTimestamp = userMsgAckTs,
                       let timestamp = eventTimestamp,
                       timestamp < ackTimestamp {
                        return false
                    }
                    if status == "error" {
                        let rawDescription = (event["description"] as? String)
                            ?? "Cue 任务运行出错"
                        let description = rawDescription
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !description.isEmpty {
                            errorMsg = description
                        }
                        settled = true
                        return true
                    }
                    if seenRunning
                        || userMsgAcked
                        || !streams.isEmpty
                        || !attachments.isEmpty {
                        settled = true
                        return true
                    }
                    return false
                }
                return false

            default:
                return false
            }
        }

        mutating func pushFrame(_ payload: Any, targetSessionID: String) -> Bool {
            guard let object = payload as? [String: Any] else { return false }
            if let sessionID = CueJSON.string(object["sessionId"]),
               sessionID != targetSessionID {
                return false
            }
            let topType = (object["type"] as? String) ?? ""
            if topType == "agent_error" {
                let rawMessage = (object["message"] as? String) ?? "Cue Agent 返回错误"
                let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                if !message.isEmpty { errorMsg = message }
                settled = true
                return true
            }
            if topType != "event" { return false }
            let topID = object["id"] as? String
            guard let event = object["event"] as? [String: Any] else { return false }
            let eventType = (event["type"] as? String) ?? ""
            if eventType == "eventsNotifyEventsAfter" {
                var anyChanged = false
                let items = (event["events"] as? [Any]) ?? (event["items"] as? [Any]) ?? []
                for item in items {
                    guard let itemObject = item as? [String: Any] else { continue }
                    let inner = (itemObject["event"] as? [String: Any]) ?? itemObject
                    let innerTopID = itemObject["id"] as? String
                    if pushSingleEvent(inner, topID: innerTopID) {
                        anyChanged = true
                    }
                }
                return anyChanged
            }
            return pushSingleEvent(event, topID: topID)
        }

        func combinedText() -> String {
            activeOrder.compactMap { id in
                streams[id]?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        }
    }

    // MARK: - 回复里的图片与文件

    private func resolveMedia(
        attachments: [CueRemoteAttachment],
        text: String,
        cookieHeader: String
    ) async -> [MuseChatMediaItem] {
        var media: [MuseChatMediaItem] = []
        var seen: Set<String> = []

        for attachment in attachments {
            if media.count >= MuseMediaLimits.maxCount { break }
            guard seen.insert(attachment.url).inserted else { continue }
            let kind = CueProtocol.classifyCueKind(
                url: attachment.url,
                mime: attachment.mimeType,
                name: attachment.filename
            )
            var mime = attachment.mimeType
            var localURL: URL?
            var remoteURL: URL?
            if kind == .image,
               let data = await CueHTTP.fetchMedia(
                profileID: profileID,
                urlString: attachment.url,
                cookieHeader: cookieHeader,
                maxBytes: MuseMediaLimits.imageFetchMax
               ) {
                let finalMime = mime
                    ?? MuseMediaCollector.detectMimeFromMagic(data)
                    ?? "image/png"
                mime = finalMime
                let filename = attachment.filename
                    ?? MuseMediaCollector.basename(attachment.url)
                    ?? MuseMediaCollector.defaultFilename(kind: .image, mime: finalMime)
                localURL = MuseMediaFileStore.writeTemporary(
                    data: data,
                    filename: filename,
                    mimeType: finalMime
                )
                if localURL == nil { remoteURL = URL(string: attachment.url) }
            } else {
                remoteURL = URL(string: attachment.url)
            }
            let filename = attachment.filename
                ?? MuseMediaCollector.basename(attachment.url)
                ?? MuseMediaCollector.defaultFilename(kind: kind, mime: mime)
            let sizeBytes = localURL.flatMap { MuseMediaFileStore.size(of: $0) }
            media.append(
                MuseChatMediaItem(
                    id: "url:\(attachment.url)",
                    kind: kind,
                    filename: filename,
                    mimeType: mime,
                    sizeBytes: sizeBytes,
                    localURL: localURL,
                    remoteURL: localURL == nil ? remoteURL : nil,
                    direction: .incoming,
                    state: .received
                )
            )
        }

        for candidate in MuseMediaCollector.markdownMedia(in: text) {
            if media.count >= MuseMediaLimits.maxCount { break }
            guard case .httpURL(let urlString) = candidate.source else { continue }
            guard seen.insert(urlString).inserted else { continue }
            let kind = candidate.kind
            let mime = candidate.mimeType
            let filename = candidate.name
                ?? MuseMediaCollector.basename(urlString)
                ?? MuseMediaCollector.defaultFilename(kind: kind, mime: mime)
            var localURL: URL?
            var remoteURL: URL?
            if kind == .image,
               let data = await CueHTTP.fetchMedia(
                profileID: profileID,
                urlString: urlString,
                cookieHeader: cookieHeader,
                maxBytes: MuseMediaLimits.imageFetchMax
               ) {
                let finalMime = mime
                    ?? MuseMediaCollector.detectMimeFromMagic(data)
                    ?? "image/png"
                localURL = MuseMediaFileStore.writeTemporary(
                    data: data,
                    filename: filename,
                    mimeType: finalMime
                )
                if localURL == nil { remoteURL = URL(string: urlString) }
            } else {
                remoteURL = URL(string: urlString)
            }
            let sizeBytes = localURL.flatMap { MuseMediaFileStore.size(of: $0) }
            media.append(
                MuseChatMediaItem(
                    id: candidate.dedupKey,
                    kind: kind,
                    filename: filename,
                    mimeType: mime,
                    sizeBytes: sizeBytes,
                    localURL: localURL,
                    remoteURL: localURL == nil ? remoteURL : nil,
                    direction: .incoming,
                    state: .received
                )
            )
        }
        return media
    }
}
