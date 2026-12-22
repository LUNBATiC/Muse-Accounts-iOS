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

/// 一次直连对话的来源；Muse 走 Noise 加密通道，Hark 走网页自己的 HTTP 接口，
/// Cue 走它的实时消息接口，Dot 走系统浏览器登录后的 OAuth 令牌，
/// 小豆用账号自己网页存储里的 Cookie 走它的流式接口。
enum MuseChatProvider: Equatable {
    case muse
    case hark
    case cue
    case dot
    case doubao
}

/// 直连对话里审批卡片的四种选择，与 Muse 的审批接口对应。
enum MuseApprovalDecision: String, CaseIterable, Identifiable {
    case allowOnce = "allow_once"
    case allowAlways = "allow_always"
    case deny = "deny"
    case denyAlways = "deny_always"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .allowOnce: return "允许一次"
        case .allowAlways: return "始终允许"
        case .deny: return "拒绝"
        case .denyAlways: return "始终拒绝"
        }
    }

    var resolvedLabel: String {
        switch self {
        case .allowOnce: return "已允许一次"
        case .allowAlways: return "已始终允许"
        case .deny: return "已拒绝"
        case .denyAlways: return "已始终拒绝"
        }
    }

    var isDestructive: Bool {
        self == .deny || self == .denyAlways
    }

    var option: MuseApprovalOption {
        MuseApprovalOption(
            label: label,
            decision: rawValue,
            destructive: isDestructive
        )
    }

    static func normalized(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "allow", "approve", "approve_once", "allow_this_time":
            return MuseApprovalDecision.allowOnce.rawValue
        case "allow_always_scoped":
            return MuseApprovalDecision.allowAlways.rawValue
        default:
            return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    static func fromWire(_ raw: String) -> MuseApprovalDecision? {
        let clean = normalized(raw)
        if let direct = MuseApprovalDecision(rawValue: clean) { return direct }
        switch clean {
        case "allow": return .allowOnce
        case "allow_session": return .allowOnce
        default:
            if clean.contains("deny") { return .deny }
            return nil
        }
    }
}

/// 按账号的自动批准设置：开关与这一轮最多自动批准的次数。
struct MuseAutoApprovePolicy {
    let enabled: Bool
    let maxRounds: Int

    func pickDecision(for request: MuseApprovalRequest) -> MuseApprovalDecision? {
        guard enabled, maxRounds > 0 else { return nil }
        return .allowOnce
    }
}

struct MuseApprovalOption: Equatable, Identifiable {
    let label: String
    let decision: String
    let destructive: Bool
    var id: String { decision + "|" + label }

    var isDestructive: Bool { destructive }

    /// 卡片上已经选过这一项时显示的说明；Muse 的四种决定有固定文字。
    var resolvedLabel: String {
        switch decision.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "allow_once":
            return "已允许一次"
        case "allow_always":
            return "已始终允许"
        case "deny":
            return "已拒绝"
        case "deny_always":
            return "已始终拒绝"
        default:
            return "已选择：\(label)"
        }
    }
}

/// 一次直连审批请求：卡片展示的文字、可选范围和发回决定要用的信息。
/// Muse 用加密通道提交 revision；Hark 用会话、dispatch 与原始选择值提交。
struct MuseApprovalRequest: Equatable, Identifiable {
    let approvalID: String
    let summary: String
    let displayHint: String?
    let allowAlwaysScope: String?
    let messageRevision: Int?
    let options: [MuseApprovalOption]
    let provider: MuseChatProvider
    let conversationID: String?
    let dispatchID: String?

    var id: String { approvalID }

    init(
        approvalID: String,
        summary: String,
        displayHint: String?,
        allowAlwaysScope: String?,
        messageRevision: Int?,
        options: [MuseApprovalOption],
        provider: MuseChatProvider = .muse,
        conversationID: String? = nil,
        dispatchID: String? = nil
    ) {
        self.approvalID = approvalID
        self.summary = summary
        self.displayHint = displayHint
        self.allowAlwaysScope = allowAlwaysScope
        self.messageRevision = messageRevision
        self.options = options
        self.provider = provider
        self.conversationID = conversationID
        self.dispatchID = dispatchID
    }
}

enum MuseApprovalError: LocalizedError {
    case invalidID

    var errorDescription: String? {
        switch self {
        case .invalidID:
            return "Muse 审批 ID 格式无效"
        }
    }
}

/// 直连回复的结果：真正读到文字才算成功；协议用不上时由调用方回到网页会话。
enum MuseChatOutcome {
    case success(String)
    case awaitingApproval(partial: String, approval: MuseApprovalRequest)
    case needsAuth(String)
    case unavailable(String)
    case failed(String)
    case stopped
}

// MARK: - 走 Noise 的连接里收到的事件

enum MuseStreamEvent {
    case response(streamID: UInt64, status: UInt64, body: Data, endBody: Bool)
    case bodyChunk(streamID: UInt64, data: Data, endBody: Bool)
    case reset(streamID: UInt64, code: UInt64, reason: String)
}

enum MuseWSReadResult {
    case message(Data)
    case timeout
    case closed(String?)
}

enum MuseApprovalFetchOutcome {
    case requests([MuseApprovalRequest])
    case needsAuth
    case failed(String)
}

/// 一次只允许一个 receive 挂起；超时只是不占用等待者，连接仍然能继续收后面的消息。
@MainActor
final class MuseWSChannel {
    private let socket: URLSessionWebSocketTask
    private var buffer: [Data] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<MuseWSReadResult, Never>)] = []
    private var finished = false
    private var receiving = false
    private var closeReason: String?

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
            if case .data(let data) = message {
                if waiters.isEmpty {
                    buffer.append(data)
                } else {
                    let waiter = waiters.removeFirst()
                    waiter.continuation.resume(returning: .message(data))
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
final class MuseNoiseConnection {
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
            case .closed(let reason):
                throw MuseNoiseError.closed(reason)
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

    // MARK: - 审批请求与决定

    func fetchAllPendingApprovals() async -> MuseApprovalFetchOutcome {
        do {
            let result = try await unary(
                service: 1,
                verb: "GET",
                path: "/approvals",
                body: Data(),
                timeout: 8
            )
            let status = Int(result.status)
            if status == 401 || status == 403 { return .needsAuth }
            guard (200..<300).contains(status) else {
                return .failed("Muse 审批列表返回 HTTP \(status)")
            }
            guard let json = try? JSONSerialization.jsonObject(
                with: result.data,
                options: [.fragmentsAllowed]
            ) else {
                return .failed("Muse 审批列表无法解析")
            }
            return .requests(parseMuseApprovalRequests(json))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 查一次待处理的审批；需要时再等一小会儿重查一遍。
    func fetchPendingApproval(
        ignoring ignoredIDs: Set<String>,
        retryDelay: TimeInterval = 0
    ) async -> MuseApprovalFetchOutcome {
        var outcome = await fetchAllPendingApprovals()
        if case .requests(let requests) = outcome,
           requests.contains(where: { !ignoredIDs.contains($0.approvalID) }) {
            return outcome
        }
        if case .needsAuth = outcome { return outcome }
        guard retryDelay > 0 else { return outcome }
        if Task.isCancelled { return outcome }
        try? await Task.sleep(nanoseconds: UInt64(max(retryDelay, 0.01) * 1_000_000_000))
        if Task.isCancelled { return outcome }
        outcome = await fetchAllPendingApprovals()
        return outcome
    }

    /// 把卡片上的选择发回 Muse：/approvals/{id}/decide（走 SENTINEL 服务）。
    func decideApproval(
        approvalID: String,
        rawDecision: String,
        expectedMessageRevision: Int?,
        allowAlwaysScope: String?,
        timeout: TimeInterval = 15
    ) async throws -> (status: UInt64, data: Data) {
        let cleanID = approvalID.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanID.isEmpty
            || cleanID.contains("/")
            || cleanID.contains("?")
            || cleanID.contains("#")
            || cleanID.contains("\\")
            || cleanID.contains("..") {
            throw MuseApprovalError.invalidID
        }
        let decision = MuseApprovalDecision.normalized(rawDecision)
        var body: [String: Any] = [
            "approval_id": cleanID,
            "decision": decision,
            "notification_channel": "ui"
        ]
        if decision == MuseApprovalDecision.allowAlways.rawValue
            || decision == MuseApprovalDecision.denyAlways.rawValue {
            let scope = allowAlwaysScope?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedScope = scope.isEmpty ? "destination_domain" : scope
            body["always_scope"] = resolvedScope
            if decision == MuseApprovalDecision.allowAlways.rawValue {
                body["allow_always_scope"] = resolvedScope
            }
        }
        if let revision = expectedMessageRevision {
            body["expected_message_revision"] = revision
        }
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        return try await unary(
            service: 1,
            verb: "POST",
            path: "/approvals/\(cleanID)/decide",
            body: bodyData,
            timeout: timeout
        )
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

    private static let httpSessionConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        return configuration
    }()

    private static let sharedHTTPSession = URLSession(configuration: httpSessionConfiguration)

    private static func httpSession(for profileID: UUID) -> URLSession {
        ProfileProxySupport.session(
            for: profileID,
            base: httpSessionConfiguration,
            shared: sharedHTTPSession
        )
    }

    init(profileID: UUID) {
        self.profileID = profileID
    }

    func cancel() {
        cancelled = true
        activeChannel?.close()
        connection?.close()
    }

    /// 直接发一条文字（可以带图片/文件）；成功后返回完整回复（流里没收全时再从历史补最后一条）。
    func send(
        prompt: String,
        attachments: [MuseUploadAttachment] = [],
        autoApprove: MuseAutoApprovePolicy? = nil,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalDecision, Int) -> Void)? = nil,
        onAttachmentsUploaded: (@MainActor () -> Void)? = nil,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)? = nil
    ) async -> MuseChatOutcome {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty || !attachments.isEmpty else { return .failed("消息为空") }
        if attachments.count > MuseMediaLimits.maxCount {
            return .failed("一条消息最多 12 个附件")
        }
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

        var items: [[String: Any]] = []
        if !attachments.isEmpty {
            do {
                items = try await connection.uploadMuseAttachments(attachments)
                onAttachmentsUploaded?()
            } catch {
                if cancelled || Task.isCancelled { return .stopped }
                return .unavailable("\(error.localizedDescription)，已回到网页会话")
            }
        }
        if cancelled || Task.isCancelled { return .stopped }

        let effectivePrompt = trimmedPrompt.isEmpty && !items.isEmpty
            ? "请查看并处理我上传的附件。"
            : trimmedPrompt
        if !effectivePrompt.isEmpty || items.isEmpty {
            items.append(["type": "text", "text": effectivePrompt])
        }
        let nodeID = UUID().uuidString.lowercased()
        let bodyObject: [String: Any] = [
            "items": items,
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
            isCancelled: { [weak self] in self?.cancelled ?? true },
            ignoredApprovalIDs: [],
            autoApprove: autoApprove,
            onAutoApproved: onAutoApproved
        )
        let result = await reader.run()
        if result.stopped || cancelled || Task.isCancelled { return .stopped }
        if let approval = result.approval {
            return .awaitingApproval(
                partial: MuseMediaCollector.stripSandboxPlaceholders(from: result.text),
                approval: approval
            )
        }
        if let approvalFailure = result.approvalFailure {
            return result.approvalNeedsAuth
                ? .needsAuth(approvalFailure)
                : .unavailable(approvalFailure)
        }

        let history = await fetchHistorySupplement(
            connection: connection,
            sentNodeID: nodeID,
            replyText: result.text
        )
        var finalText = result.text
        if let historyText = history.text,
           !historyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || historyText.count > finalText.count {
                finalText = historyText
            }
        }
        let media = await resolveReplyMedia(
            connection: connection,
            cookieHeader: cookieHeader,
            result: result,
            history: history,
            replyText: finalText
        )
        if cancelled || Task.isCancelled { return .stopped }
        if !media.isEmpty {
            onMedia?(media)
        }
        finalText = MuseMediaCollector.stripSandboxPlaceholders(from: finalText)

        if !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !media.isEmpty {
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

    /// 把审批卡片上的决定发回 Muse，再接着读同一段回复；协议处理不了时回到网页会话。
    func resolveApproval(
        approval: MuseApprovalRequest,
        decision: MuseApprovalDecision,
        autoApprove: MuseAutoApprovePolicy? = nil,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalDecision, Int) -> Void)? = nil,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)? = nil
    ) async -> MuseChatOutcome {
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
            return .unavailable("Muse chat.subscribe 发送失败：\(error.localizedDescription)，已回到网页会话")
        }
        if cancelled || Task.isCancelled { return .stopped }

        do {
            let decided = try await connection.decideApproval(
                approvalID: approval.approvalID,
                rawDecision: decision.rawValue,
                expectedMessageRevision: approval.messageRevision,
                allowAlwaysScope: approval.allowAlwaysScope,
                timeout: 15
            )
            let status = Int(decided.status)
            if status == 401 || status == 403 {
                return .needsAuth("Muse 登录已过期")
            }
            if !(200..<300).contains(status) && ![404, 409, 410].contains(status) {
                return .unavailable("Muse 审批提交返回 HTTP \(status)，已回到网页会话")
            }
        } catch MuseApprovalError.invalidID {
            return .unavailable("Muse 审批 ID 格式无效，已回到网页会话")
        } catch {
            if cancelled || Task.isCancelled { return .stopped }
            return .unavailable("Muse 审批提交失败：\(error.localizedDescription)，已回到网页会话")
        }
        if cancelled || Task.isCancelled { return .stopped }

        let reader = MuseChatStreamReader(
            connection: connection,
            chatStreamID: nil,
            onPartial: onPartial,
            isCancelled: { [weak self] in self?.cancelled ?? true },
            ignoredApprovalIDs: [approval.approvalID],
            autoApprove: autoApprove,
            onAutoApproved: onAutoApproved
        )
        let result = await reader.run()
        if result.stopped || cancelled || Task.isCancelled { return .stopped }
        if let nextApproval = result.approval {
            return .awaitingApproval(
                partial: MuseMediaCollector.stripSandboxPlaceholders(from: result.text),
                approval: nextApproval
            )
        }
        if let approvalFailure = result.approvalFailure {
            return result.approvalNeedsAuth
                ? .needsAuth(approvalFailure)
                : .unavailable(approvalFailure)
        }
        if result.needsAuth {
            return .needsAuth(result.failure ?? "Muse 登录已过期")
        }
        if let failure = result.failure {
            return .unavailable("\(failure)，已回到网页会话")
        }

        let history = await fetchHistorySupplement(
            connection: connection,
            sentNodeID: "",
            replyText: result.text
        )
        let media = await resolveReplyMedia(
            connection: connection,
            cookieHeader: cookieHeader,
            result: result,
            history: history,
            replyText: result.text
        )
        if cancelled || Task.isCancelled { return .stopped }
        if !media.isEmpty {
            onMedia?(media)
        }
        return .success(MuseMediaCollector.stripSandboxPlaceholders(from: result.text))
    }

    /// 定时刷新时：只用账号自己的登录 Cookie 走一次加密通道，读一次 /chat/history
    /// 里最后一条助手回复；不发消息，也不改账号资料。
    func fetchLatestAssistantReply() async -> DirectReplyOutcome {
        if cancelled || Task.isCancelled { return .unavailable("已停止") }
        let cookieHeader = await Self.cookieHeader(for: profileID)
        guard !cookieHeader.isEmpty else {
            return .needsAuth("缺少 Muse 登录 Cookie")
        }
        if cancelled || Task.isCancelled { return .unavailable("已停止") }

        let connection: MuseNoiseConnection
        switch await connect(cookieHeader: cookieHeader) {
        case .ok(let value):
            connection = value
        case .needsAuth:
            return .needsAuth("Muse 登录已过期")
        case .unavailable(let reason):
            return .unavailable(reason)
        case .stopped:
            return .unavailable("已停止")
        }
        self.connection = connection
        defer {
            connection.close()
            self.connection = nil
        }
        if cancelled || Task.isCancelled { return .unavailable("已停止") }

        do {
            let result = try await connection.unary(
                service: 0,
                verb: "GET",
                path: "/chat/history?limit=15",
                body: Data(),
                timeout: 8
            )
            let status = Int(result.status)
            if status == 401 || status == 403 {
                return .needsAuth("Muse 登录已过期")
            }
            guard (200..<300).contains(status) else {
                return .unavailable("Muse 历史返回 HTTP \(status)")
            }
            guard !result.data.isEmpty else { return .success("") }
            let json = try JSONSerialization.jsonObject(
                with: result.data,
                options: [.fragmentsAllowed]
            )
            let text = Self.lastAssistantHistoryText(json, sentNodeID: "")
            return .success(text ?? "")
        } catch {
            if cancelled || Task.isCancelled { return .unavailable("已停止") }
            return .unavailable("Muse 读取最新回复失败：\(error.localizedDescription)")
        }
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

            let configuration = Self.webSocketConfiguration()
            let proxyResolution = ProfileProxySupport.applyProxy(for: profileID, to: configuration)
            if let proxyError = proxyResolution.errorMessage {
                return .unavailable(proxyError)
            }
            let proxyNodeID = proxyResolution.nodeID
            let session = URLSession(configuration: configuration)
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
                    ProfileProxySupport.recordFailure(for: proxyNodeID)
                    lastError = "Muse Noise WS 连接超时"
                    if cancelled || Task.isCancelled { return .stopped }
                    continue
                case .closed(let reason):
                    activeChannel = nil
                    channel.close()
                    session.invalidateAndCancel()
                    ProfileProxySupport.recordFailure(for: proxyNodeID)
                    let detail = reason?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    lastError = detail.isEmpty
                        ? "Muse Noise WS 连接失败"
                        : "Muse Noise WS 连接失败：\(detail)"
                    if cancelled || Task.isCancelled { return .stopped }
                    continue
                }

                let payload = try noise.readMessage2(message2)
                if payload.range(of: Data("confidential".utf8)) != nil {
                    ProfileProxySupport.recordSuccess(for: proxyNodeID)
                    activeChannel = nil
                    channel.close()
                    session.invalidateAndCancel()
                    return .unavailable("Muse 机密实例需要网页端，已回到网页会话")
                }

                try await channel.send(try noise.message3())
                let keys = try noise.transportKeys()
                ProfileProxySupport.recordSuccess(for: proxyNodeID)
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
                ProfileProxySupport.recordFailure(for: proxyNodeID)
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

    // MARK: - 从 /chat/history 补拉最后一条助手回复与当前轮的媒体

    private struct MuseHistorySupplement {
        var text: String?
        var mediaCandidates: [MuseMediaCandidate]
    }

    private func fetchHistorySupplement(
        connection: MuseNoiseConnection,
        sentNodeID: String,
        replyText: String
    ) async -> MuseHistorySupplement {
        do {
            let result = try await connection.unary(
                service: 0,
                verb: "GET",
                path: "/chat/history?limit=15",
                body: Data(),
                timeout: 8
            )
            guard (200..<300).contains(Int(result.status)), !result.data.isEmpty else {
                return MuseHistorySupplement(text: nil, mediaCandidates: [])
            }
            let json = try JSONSerialization.jsonObject(with: result.data, options: [.fragmentsAllowed])
            let text = Self.lastAssistantHistoryText(json, sentNodeID: sentNodeID)
            let media = Self.historyMediaCandidates(
                json,
                sentNodeID: sentNodeID,
                replyText: replyText
            )
            return MuseHistorySupplement(text: text, mediaCandidates: media)
        } catch {
            return MuseHistorySupplement(text: nil, mediaCandidates: [])
        }
    }

    private func resolveReplyMedia(
        connection: MuseNoiseConnection,
        cookieHeader: String,
        result: MuseChatStreamResult,
        history: MuseHistorySupplement,
        replyText: String
    ) async -> [MuseChatMediaItem] {
        var candidates = result.mediaCandidates
        var seen = Set(candidates.map(\.dedupKey))
        let textCandidates = MuseMediaCollector.markdownRelativeDaemonImages(in: replyText)
            + MuseMediaCollector.bracketMediaTags(in: replyText)
            + MuseMediaCollector.markdownMedia(in: replyText)
        for candidate in textCandidates {
            MuseMediaCollector.append(candidate, to: &candidates, seen: &seen)
        }
        for candidate in history.mediaCandidates {
            MuseMediaCollector.append(candidate, to: &candidates, seen: &seen)
        }
        guard !candidates.isEmpty else { return [] }
        return await connection.resolveMuseMediaCandidates(
            candidates,
            cookieHeader: cookieHeader,
            profileID: profileID
        )
    }

    private static func historyMediaCandidates(
        _ json: Any,
        sentNodeID: String,
        replyText: String
    ) -> [MuseMediaCandidate] {
        var rawEntries: [Any] = []
        if let root = historyRoot(json) {
            if let entries = root["chat_events"] as? [Any] {
                rawEntries = entries
            } else if let entries = root["messages"] as? [Any] {
                rawEntries = entries
            } else if let entries = root["items"] as? [Any] {
                rawEntries = entries
            }
        } else if let entries = json as? [Any] {
            rawEntries = entries
        }
        let entries = rawEntries.compactMap { $0 as? [String: Any] }
        guard !entries.isEmpty else { return [] }

        let matchedUserIndex: Int?
        if !sentNodeID.isEmpty {
            matchedUserIndex = entries.lastIndex { entry in
                historyRole(entry) == "user" && historyEntryMatchesID(entry, target: sentNodeID)
            }
        } else {
            matchedUserIndex = nil
        }
        let startIndex: Int
        if let matchedUserIndex {
            startIndex = matchedUserIndex + 1
        } else if let lastUserIndex = entries.lastIndex(where: { historyRole($0) == "user" }) {
            startIndex = lastUserIndex + 1
        } else {
            startIndex = 0
        }
        guard startIndex < entries.count else { return [] }

        var out: [MuseMediaCandidate] = []
        var seen: Set<String> = []
        for entry in entries[startIndex...] {
            if historyRole(entry) == "user" { continue }
            for candidate in MuseMediaCollector.candidates(from: entry) {
                MuseMediaCollector.append(candidate, to: &out, seen: &seen)
            }
            let payload = entry["payload"] as? [String: Any] ?? entry
            for container in [entry, payload] {
                for key in ["display_text", "content"] {
                    guard let text = container[key] as? String else { continue }
                    let candidates = MuseMediaCollector.markdownRelativeDaemonImages(in: text)
                        + MuseMediaCollector.bracketMediaTags(in: text)
                        + MuseMediaCollector.markdownMedia(in: text)
                    for candidate in candidates {
                        MuseMediaCollector.append(candidate, to: &out, seen: &seen)
                    }
                }
            }
        }
        return out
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

        let (data, response) = try await Self.httpSession(for: profileID).data(for: request)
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
    var approval: MuseApprovalRequest?
    var approvalFailure: String?
    var approvalNeedsAuth = false
    var mediaCandidates: [MuseMediaCandidate] = []
}

@MainActor
private final class MuseChatStreamReader {
    private let connection: MuseNoiseConnection
    private let chatStreamID: UInt64?
    private let onPartial: (String) -> Void
    private let isCancelled: () -> Bool
    private let autoApprove: MuseAutoApprovePolicy?
    private let onAutoApproved: ((MuseApprovalRequest, MuseApprovalDecision, Int) -> Void)?

    private var replyText = ""
    private var mediaCandidates: [MuseMediaCandidate] = []
    private var seenMediaKeys: Set<String> = []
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

    private var ignoredApprovalIDs: Set<String>
    private var autoApprovalRounds = 0
    private var approvalCheckTrigger: ApprovalCheckTrigger?
    private var pendingApproval: MuseApprovalRequest?
    private var approvalFailure: String?
    private var approvalNeedsAuth = false
    private var lastApprovalProbeAt = Date.distantPast

    private var hasReplyContent: Bool {
        !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !mediaCandidates.isEmpty
    }

    private func appendMediaCandidates(_ candidates: [MuseMediaCandidate]) {
        for candidate in candidates {
            guard mediaCandidates.count < 64 else { return }
            if seenMediaKeys.insert(candidate.dedupKey).inserted {
                mediaCandidates.append(candidate)
            }
        }
    }

    private func collectEventMedia(_ event: [String: Any], payload: [String: Any]) {
        appendMediaCandidates(MuseMediaCollector.candidates(from: event))
        for container in [event, payload] {
            for key in ["display_text", "content"] {
                guard let text = container[key] as? String else { continue }
                appendMediaCandidates(MuseMediaCollector.markdownRelativeDaemonImages(in: text))
                appendMediaCandidates(MuseMediaCollector.bracketMediaTags(in: text))
                appendMediaCandidates(MuseMediaCollector.markdownMedia(in: text))
            }
        }
    }

    private enum ApprovalCheckTrigger {
        case direct
        case retry
        case probe
    }

    private enum ApprovalCheckResult {
        case none
        case continued
        case waiting(MuseApprovalRequest)
        case stopped
        case failed
    }

    init(
        connection: MuseNoiseConnection,
        chatStreamID: UInt64?,
        onPartial: @escaping (String) -> Void,
        isCancelled: @escaping () -> Bool,
        ignoredApprovalIDs: Set<String>,
        autoApprove: MuseAutoApprovePolicy?,
        onAutoApproved: ((MuseApprovalRequest, MuseApprovalDecision, Int) -> Void)?
    ) {
        self.connection = connection
        self.chatStreamID = chatStreamID
        self.onPartial = onPartial
        self.isCancelled = isCancelled
        self.ignoredApprovalIDs = ignoredApprovalIDs
        self.autoApprove = autoApprove
        self.onAutoApproved = onAutoApproved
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

            switch await drainQueuedSubLines() {
            case .proceed:
                break
            case .continueStream:
                continue
            case .returned(let value):
                return value
            }
            if hadProgress {
                idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                hadProgress = false
            }
            if needsAuth || failure != nil { break }

            let now = Date()
            if let settle = settleDeadline, now >= settle {
                switch await handleApprovalCheck(.direct) {
                case .proceed:
                    if hasReplyContent {
                        emitIfNeeded(force: true)
                        return result(stopped: false)
                    }
                    settleDeadline = nil
                case .continueStream:
                    idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                    continue
                case .returned(let value):
                    return value
                }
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
                if Date().timeIntervalSince(lastApprovalProbeAt) >= 2 {
                    lastApprovalProbeAt = Date()
                    switch await handleApprovalCheck(.probe) {
                    case .proceed:
                        break
                    case .continueStream:
                        idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                        continue
                    case .returned(let value):
                        return value
                    }
                }
                if let settle = settleDeadline, Date() >= settle,
                   hasReplyContent {
                    switch await handleApprovalCheck(.direct) {
                    case .proceed:
                        emitIfNeeded(force: true)
                        return result(stopped: false)
                    case .continueStream:
                        idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                        continue
                    case .returned(let value):
                        return value
                    }
                }
                if quietReady() {
                    switch await handleApprovalCheck(.direct) {
                    case .proceed:
                        emitIfNeeded(force: true)
                        return result(stopped: false)
                    case .continueStream:
                        idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                        continue
                    case .returned(let value):
                        return value
                    }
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
                    if !hasReplyContent && !sawMessageDone {
                        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                        failure = trimmedReason.isEmpty
                            ? "Muse chat.stream 重置（\(code)）"
                            : "Muse chat.stream 重置（\(code)）：\(trimmedReason)"
                        stopReading = true
                    } else if sawMessageDone
                                && activeSubagentCount == 0
                                && !isMuseWaitingActivity(lastActivityCode)
                                && settleDeadline == nil
                                && hasReplyContent {
                        settleDeadline = Date().addingTimeInterval(2.5)
                    }
                }
            }

            if stopReading { break }

            switch await drainQueuedSubLines() {
            case .proceed:
                break
            case .continueStream:
                continue
            case .returned(let value):
                return value
            }
            if hadProgress {
                idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                hadProgress = false
            }
            if needsAuth || failure != nil { break }

            if let settle = settleDeadline, Date() >= settle,
               hasReplyContent {
                switch await handleApprovalCheck(.direct) {
                case .proceed:
                    emitIfNeeded(force: true)
                    return result(stopped: false)
                case .continueStream:
                    idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                    continue
                case .returned(let value):
                    return value
                }
            }
            if quietReady() {
                switch await handleApprovalCheck(.direct) {
                case .proceed:
                    emitIfNeeded(force: true)
                    return result(stopped: false)
                case .continueStream:
                    idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                    continue
                case .returned(let value):
                    return value
                }
            }
        }

        if stopped || isCancelled() || Task.isCancelled {
            return result(stopped: true)
        }
        if hasReplyContent {
            emitIfNeeded(force: true)
            return result(stopped: false)
        }
        return result(stopped: false)
    }

    private enum ApprovalLoopResult {
        case proceed
        case continueStream
        case returned(MuseChatStreamResult)
    }

    private func drainQueuedSubLines() async -> ApprovalLoopResult {
        while let line = connection.takeQueuedSubLine() {
            processEventLine(line)
            guard let trigger = approvalCheckTrigger else { continue }
            approvalCheckTrigger = nil
            switch await handleApprovalCheck(trigger) {
            case .proceed:
                continue
            case .continueStream:
                hadProgress = true
                continue
            case .returned(let value):
                return .returned(value)
            }
        }
        return .proceed
    }

    private func handleApprovalCheck(_ trigger: ApprovalCheckTrigger) async -> ApprovalLoopResult {
        switch await runApprovalCheck(trigger) {
        case .none:
            return .proceed
        case .continued:
            return .continueStream
        case .waiting(let request):
            pendingApproval = request
            emitIfNeeded(force: true)
            return .returned(result(stopped: false))
        case .stopped:
            return .returned(result(stopped: true))
        case .failed:
            return .returned(result(stopped: false))
        }
    }

    private func runApprovalCheck(_ trigger: ApprovalCheckTrigger) async -> ApprovalCheckResult {
        if isCancelled() || Task.isCancelled { return .stopped }
        let retryDelay: TimeInterval = trigger == .retry ? 0.35 : 0
        let outcome = await connection.fetchPendingApproval(
            ignoring: ignoredApprovalIDs,
            retryDelay: retryDelay
        )
        if isCancelled() || Task.isCancelled { return .stopped }

        let requests: [MuseApprovalRequest]
        switch outcome {
        case .requests(let list):
            requests = list
        case .needsAuth:
            approvalFailure = "Muse 登录已过期"
            approvalNeedsAuth = true
            return .failed
        case .failed(let message):
            if trigger == .retry {
                approvalFailure = "无法读取 Muse 审批（\(message)），已回到网页会话"
                return .failed
            }
            return .none
        }

        guard let request = requests.first(where: { !ignoredApprovalIDs.contains($0.approvalID) }) else {
            return .none
        }

        if let policy = autoApprove,
           autoApprovalRounds < policy.maxRounds,
           let decision = policy.pickDecision(for: request) {
            do {
                let result = try await connection.decideApproval(
                    approvalID: request.approvalID,
                    rawDecision: decision.rawValue,
                    expectedMessageRevision: request.messageRevision,
                    allowAlwaysScope: request.allowAlwaysScope,
                    timeout: 12
                )
                if isCancelled() || Task.isCancelled { return .stopped }
                let status = Int(result.status)
                if (200..<300).contains(status) || [404, 409, 410].contains(status) {
                    ignoredApprovalIDs.insert(request.approvalID)
                    autoApprovalRounds += 1
                    settleDeadline = nil
                    lastMeaningfulEventAt = Date()
                    onAutoApproved?(request, decision, autoApprovalRounds)
                    return .continued
                }
                if status == 401 || status == 403 {
                    approvalFailure = "Muse 登录已过期"
                    approvalNeedsAuth = true
                    return .failed
                }
            } catch {
                if isCancelled() || Task.isCancelled { return .stopped }
                // 自动批准没发出去时，把这张卡片留给用户自己选。
            }
        }
        return .waiting(request)
    }

    private func result(stopped: Bool) -> MuseChatStreamResult {
        MuseChatStreamResult(
            text: replyText,
            failure: failure,
            needsAuth: needsAuth,
            stopped: stopped,
            approval: pendingApproval,
            approvalFailure: approvalFailure,
            approvalNeedsAuth: approvalNeedsAuth,
            mediaCandidates: mediaCandidates
        )
    }

    private func noteChatStreamEnded() {
        chatStreamEnded = true
        if sawMessageDone
            && activeSubagentCount == 0
            && !isMuseWaitingActivity(lastActivityCode)
            && settleDeadline == nil
            && hasReplyContent {
            settleDeadline = Date().addingTimeInterval(2.5)
        }
    }

    private func quietReady() -> Bool {
        guard sawMessageDone,
              hasReplyContent else {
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
        onPartial(MuseMediaCollector.stripSandboxPlaceholders(from: replyText))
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
                    approvalCheckTrigger = .retry
                } else if isMuseActiveActivity(code) {
                    settleDeadline = nil
                }
                return
            }
            let code = applyRootAgentStatus(payload: payload)
            if isMuseApprovalActivity(code) || isMuseActiveActivity(code) || activeSubagentCount > 0 {
                settleDeadline = nil
                if isMuseApprovalActivity(code) {
                    approvalCheckTrigger = .retry
                }
                return
            }
            if isMuseIdleActivity(code)
                && activeSubagentCount == 0
                && sawMessageDone
                && hasReplyContent {
                settleDeadline = Date().addingTimeInterval(2.5)
                approvalCheckTrigger = .direct
            }

        case "delta.message_done":
            collectEventMedia(event, payload: payload)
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
            if hasReplyContent {
                if museTurnStillWorking(payload: payload) {
                    settleDeadline = nil
                } else {
                    let wait: TimeInterval = (isMuseIdleActivity(lastActivityCode) || chatStreamEnded) ? 2.5 : 4.5
                    settleDeadline = Date().addingTimeInterval(wait)
                }
            }
            approvalCheckTrigger = .direct

        case "message.assistant":
            collectEventMedia(event, payload: payload)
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
            if hasReplyContent {
                if museTurnStillWorking(payload: payload) {
                    settleDeadline = nil
                } else {
                    let wait: TimeInterval = (isMuseIdleActivity(lastActivityCode) || chatStreamEnded) ? 2.5 : 4.5
                    settleDeadline = Date().addingTimeInterval(wait)
                }
            }

        default:
            if eventLower.contains("image")
                || eventLower.contains("media")
                || eventLower.contains("file")
                || eventLower.contains("attach")
                || eventLower.contains("artifact")
                || eventLower.contains("content")
                || eventLower.contains("part")
                || eventLower.contains("item")
                || eventLower.contains("message")
                || eventLower.contains("tool")
                || eventLower.contains("presentation")
                || eventLower.contains("placeholder")
                || eventLower.contains("widget")
                || eventLower.contains("resource") {
                collectEventMedia(event, payload: payload)
            }
            if (eventLower.hasPrefix("tool.")
                || eventLower.contains("tool_call")
                || eventLower.contains("tool_use"))
                && !isMuseTerminalToolEvent(eventLower) {
                settleDeadline = nil
            }
            if eventLower.contains("approval")
                || eventLower.contains("permission")
                || eventLower.contains("confirm")
                || eventLower.contains("consent")
                || eventLower.contains("authorize")
                || eventLower.contains("egress")
                || string(payload["approval_id"]) != nil
                || string(payload["approvalId"]) != nil {
                settleDeadline = nil
                approvalCheckTrigger = .retry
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

private func approvalArray(in dict: [String: Any]) -> [Any]? {
    for key in ["pending_approvals", "pending", "approvals", "items"] {
        if let value = dict[key], let array = value as? [Any] { return array }
    }
    return nil
}

private func parseMuseApprovalRequests(_ json: Any) -> [MuseApprovalRequest] {
    var rawArray: [Any]?
    if let array = json as? [Any] {
        rawArray = array
    } else if let dict = json as? [String: Any] {
        rawArray = approvalArray(in: dict)
        if rawArray == nil, let data = dict["data"] as? [String: Any] {
            rawArray = approvalArray(in: data)
        }
    }
    guard let array = rawArray else { return [] }

    var requests: [MuseApprovalRequest] = []
    for raw in array {
        guard let item = raw as? [String: Any] else { continue }
        let status = string(item["status"])?.lowercased() ?? "pending"
        if !["", "pending", "waiting", "awaiting_decision", "open"].contains(status) {
            continue
        }
        let approvalID = string(item["approval_id"])
            ?? string(item["approvalId"])
            ?? string(item["id"])
            ?? ""
        if approvalID.isEmpty { continue }
        requests.append(buildMuseApprovalRequest(item: item, approvalID: approvalID))
    }
    return requests
}

private func buildMuseApprovalRequest(item: [String: Any], approvalID: String) -> MuseApprovalRequest {
    var title: String?
    var detail: String?
    if let display = item["display"] as? [String: Any] {
        title = string(display["title"]) ?? string(display["heading"]) ?? string(display["label"])
        detail = string(display["summary"]) ?? string(display["description"]) ?? string(display["subtitle"])
    }
    if title == nil { title = string(item["title"]) }
    if detail == nil {
        detail = string(item["summary"])
            ?? string(item["description"])
            ?? string(item["command"])
            ?? string(item["destination"])
            ?? string(item["connector_slug"])
    }

    let summary: String
    if let title, let detail, title != detail {
        summary = "\(title)：\(detail)"
    } else if let title {
        summary = title
    } else if let detail {
        summary = detail
    } else {
        summary = "Muse 请求授权确认"
    }

    var resolvedScope = ""
    var options: [MuseApprovalOption] = []
    var rawOptions: [Any]?
    if let array = item["decision_options"] as? [Any] {
        rawOptions = array
    } else if let presentation = item["server_presentation"] as? [String: Any] {
        rawOptions = presentation["decision_options"] as? [Any]
    }
    if let rawOptions {
        for raw in rawOptions {
            if resolvedScope.isEmpty,
               let dict = raw as? [String: Any],
               let label = dict["label"] as? [String: Any],
               let scope = string(label["scope"]) {
                resolvedScope = scope
            }
            var kind: String?
            if let text = raw as? String {
                kind = string(text)
            } else if let dict = raw as? [String: Any] {
                kind = string(dict["kind"])
                    ?? string(dict["decision"])
                    ?? string(dict["value"])
                    ?? string(dict["id"])
            }
            if let kind {
                options.append(mapMuseApprovalOption(kind))
            }
        }
    }
    if options.isEmpty {
        options = [mapMuseApprovalOption("allow_once"), mapMuseApprovalOption("deny")]
    }

    let allowAlwaysScope: String
    if !resolvedScope.isEmpty {
        allowAlwaysScope = resolvedScope
    } else if let explicitScope = string(item["always_scope"])
                ?? string(item["allow_always_scope"]) {
        allowAlwaysScope = explicitScope
    } else if item["space_reader_grant_eligible"] as? Bool == true
                || string(item["connector_slug"]) != nil {
        allowAlwaysScope = "entity"
    } else {
        allowAlwaysScope = "destination_domain"
    }

    let revisionValue = (item["message_revision"] as? NSNumber)
        ?? (item["expected_message_revision"] as? NSNumber)
    let displayHint = ["approval_type", "tool_name", "action_type"]
        .compactMap { string(item[$0]) }
        .joined(separator: " | ")

    return MuseApprovalRequest(
        approvalID: approvalID,
        summary: summary,
        displayHint: displayHint.isEmpty ? nil : displayHint,
        allowAlwaysScope: allowAlwaysScope,
        messageRevision: revisionValue?.intValue,
        options: options
    )
}

private func mapMuseApprovalOption(_ raw: String) -> MuseApprovalOption {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let clean = trimmed.lowercased()
    let mapped: (label: String, decision: String, destructive: Bool)
    switch clean {
    case "allow":
        mapped = ("允许", "allow", false)
    case "allow_once":
        mapped = ("允许一次", "allow_once", false)
    case "allow_session":
        mapped = ("本次任务允许", "allow_session", false)
    case "allow_always", "allow_always_scoped":
        mapped = ("始终允许", "allow_always", false)
    case "deny":
        mapped = ("拒绝", "deny", true)
    case "deny_always":
        mapped = ("始终拒绝", "deny_always", true)
    default:
        mapped = (trimmed, clean, clean.contains("deny"))
    }
    return MuseApprovalOption(label: mapped.label, decision: mapped.decision, destructive: mapped.destructive)
}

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
