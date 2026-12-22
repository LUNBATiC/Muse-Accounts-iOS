import Foundation
import Security
import SwiftUI

/// 一条 QQ WebSocket 连接：一次只挂一个 receive，等消息时可超时或等到断开。
@MainActor
private final class QQWSChannel {
    private let socket: URLSessionWebSocketTask
    private var buffer: [String] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<QQWSReadResult, Never>)] = []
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

    func next(timeout: TimeInterval) async -> QQWSReadResult {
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

    private func resumeWaiters(_ result: QQWSReadResult) {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(returning: result)
        }
    }
}

private enum QQWSReadResult {
    case message(String)
    case timeout
    case closed(String?)
}

/// 微信与 QQ 的远程桥梁：微信扫码绑定 iLink 机器人、绑定 QQ 机器人，
/// 把白名单联系人发来的消息交给 App 里保存的群聊，再把群聊的新发言按选定方式发回去。
///
/// 只在 App 处于前台时收取消息和连接 QQ；微信扫码登录可以切到微信确认时继续等。
@MainActor
final class RemoteChatBridge: ObservableObject {
    static let shared = RemoteChatBridge()

    // MARK: 存储键

    private static let whitelistKey = "muse-accounts:ios:remote-chat:whitelist:v1"
    private static let recentKey = "muse-accounts:ios:remote-chat:recent:v1"
    private static let threadKey = "muse-accounts:ios:remote-chat:thread:v1"
    private static let modeKey = "muse-accounts:ios:remote-chat:mode:v1"
    private static let wechatMetaKey = "muse-accounts:ios:remote-chat:wechat-meta:v1"
    private static let qqAppIDKey = "muse-accounts:ios:remote-chat:qq-appid:v1"

    private static let wechatKeychainService = "com.organizationName.Muse-Accounts-iOS.remote-chat.wechat"
    private static let qqKeychainService = "com.organizationName.Muse-Accounts-iOS.remote-chat.qq"

    private static let wechatSegmentLimit = 1500
    private static let qqSegmentLimit = 1800
    /// 等群聊回答的上限，留出 QQ 被动回复 5 分钟的有效时间。
    private static let replyWaitDeadline: TimeInterval = 210
    private static let maxRecentSenders = 20
    private static let maxSavedThreads = 50

    private struct WeChatMeta: Codable {
        var botID = ""
        var baseURL = ""
        var userID = ""
        var cursor = ""
        var contextTokens: [String: String] = [:]
    }

    // MARK: 微信

    @Published private(set) var wechatBound = false
    /// 要画成二维码的文字；还没取到或已过期时为空。
    @Published private(set) var wechatQRContent: String?
    @Published private(set) var wechatLoginStatus = ""
    @Published private(set) var wechatNeedsVerifyCode = false
    @Published private(set) var wechatNeedsReLogin = false
    @Published private(set) var wechatError: String?
    @Published private(set) var isLoggingInWeChat = false

    // MARK: QQ

    @Published var qqAppID: String = "" {
        didSet {
            guard qqAppID != oldValue else { return }
            UserDefaults.standard.set(qqAppID, forKey: Self.qqAppIDKey)
            let hasSecret = !(Self.readKeychain(service: Self.qqKeychainService) ?? "").isEmpty
            let hasAppID = !qqAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            qqHasCredentials = hasSecret && hasAppID
        }
    }
    @Published private(set) var qqHasCredentials = false
    @Published private(set) var qqConnected = false
    @Published private(set) var qqStatusText = ""
    @Published private(set) var qqError: String?
    @Published private(set) var isLinkingQQ = false

    // MARK: 白名单、最近联系与回复方式

    @Published private(set) var contacts: [RemoteContact] = []
    @Published private(set) var recentSenders: [RemoteRecentSender] = []
    /// 指定的默认群聊；为空时用最近更新的一条。
    @Published private(set) var selectedThreadID: UUID?
    @Published private(set) var savedThreads: [RoomThreadSummary] = []
    @Published var replyMode: RemoteReplyMode = .summary {
        didSet {
            guard replyMode != oldValue else { return }
            UserDefaults.standard.set(replyMode.rawValue, forKey: Self.modeKey)
        }
    }

    private let runner = MuseRoomRunner()
    private var isForeground = false

    private var wechatMeta = WeChatMeta()
    private var wechatLoginTask: Task<Void, Never>?
    private var wechatLoginTaskID: UUID?
    private var submittedVerifyCode: String?
    private var wechatPollingTask: Task<Void, Never>?
    private var wechatPollingID: UUID?

    private var qqClient: QQBotClient?
    private var qqLoopTask: Task<Void, Never>?
    private var qqLoopID: UUID?
    private var qqSocket: URLSessionWebSocketTask?
    private var qqChannel: QQWSChannel?
    private var qqHeartbeatTask: Task<Void, Never>?
    private var qqSessionID = ""
    private var qqLastSequence: Int?
    private var qqNextMessageSeq = 0

    private struct InboundContext {
        let channel: RemoteChatChannel
        let senderID: String
        let groupID: String?
        let reply: (String) async -> Void
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.wechatMetaKey),
           let meta = try? JSONDecoder().decode(WeChatMeta.self, from: data) {
            wechatMeta = meta
        }
        qqAppID = UserDefaults.standard.string(forKey: Self.qqAppIDKey) ?? ""
        if let data = UserDefaults.standard.data(forKey: Self.whitelistKey),
           let saved = try? JSONDecoder().decode([RemoteContact].self, from: data) {
            contacts = saved
        }
        if let data = UserDefaults.standard.data(forKey: Self.recentKey),
           let saved = try? JSONDecoder().decode([RemoteRecentSender].self, from: data) {
            recentSenders = saved
        }
        if let raw = UserDefaults.standard.string(forKey: Self.modeKey),
           let saved = RemoteReplyMode(rawValue: raw) {
            replyMode = saved
        }
        let token = Self.readKeychain(service: Self.wechatKeychainService) ?? ""
        wechatBound = !wechatMeta.botID.isEmpty && !token.isEmpty
        let secret = Self.readKeychain(service: Self.qqKeychainService) ?? ""
        let hasAppID = !qqAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        qqHasCredentials = !secret.isEmpty && hasAppID
        storedSelectedThreadID = UserDefaults.standard.string(forKey: Self.threadKey)
            .flatMap { UUID(uuidString: $0) }
        refreshSelectedThread()
        reloadSavedThreads()
    }

    private var storedSelectedThreadID: UUID?

    /// 我的页面上显示的绑定状态。
    var hubDetail: String? {
        if wechatBound || qqHasCredentials { return "已绑定" }
        return nil
    }

    // MARK: - 前台与后台

    /// App 回到前台、界面出现或启动时调用：开始收微信消息、连接 QQ。
    func refreshForForeground() {
        isForeground = true
        refreshSelectedThread()
        reloadSavedThreads()
        startWeChatPollingIfNeeded()
        startQQConnectionIfNeeded()
    }

    /// 离开 App 前调用：停掉收消息和 QQ 连接；微信扫码登录还能继续等。
    func stopForLeavingForeground() {
        isForeground = false
        stopWeChatPolling()
        stopQQConnection()
    }

    // MARK: - 默认群聊

    /// 回复和命令用的默认群聊：指定过且还在就用它，否则用最近更新的一条。
    var activeThreadID: UUID? {
        if let stored = storedSelectedThreadID,
           ChatHistoryDatabase.shared.roomThreadTopic(id: stored) != nil {
            return stored
        }
        return ChatHistoryDatabase.shared.roomThreadSummaries(limit: 1).first?.id
    }

    func reloadSavedThreads() {
        savedThreads = ChatHistoryDatabase.shared.roomThreadSummaries(limit: Self.maxSavedThreads)
        refreshSelectedThread()
    }

    /// 指定默认群聊；传 nil 表示自动用最近更新的一条。
    func setSelectedThread(_ id: UUID?) {
        storedSelectedThreadID = id
        if let id {
            UserDefaults.standard.set(id.uuidString, forKey: Self.threadKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.threadKey)
        }
        if selectedThreadID != id { selectedThreadID = id }
        refreshSelectedThread()
    }

    private func refreshSelectedThread() {
        if let stored = storedSelectedThreadID,
           ChatHistoryDatabase.shared.roomThreadTopic(id: stored) == nil {
            storedSelectedThreadID = nil
            UserDefaults.standard.removeObject(forKey: Self.threadKey)
        }
        if selectedThreadID != storedSelectedThreadID {
            selectedThreadID = storedSelectedThreadID
        }
    }

    // MARK: - 白名单与最近联系

    func addContact(channel: RemoteChatChannel, senderID: String, groupID: String?, name: String) {
        let trimmedSender = senderID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSender.isEmpty else { return }
        let contact = RemoteContact(
            channel: channel,
            senderID: trimmedSender,
            groupID: groupID,
            name: name
        )
        if let index = contacts.firstIndex(where: {
            $0.channel == contact.channel
                && $0.senderID == contact.senderID
                && $0.groupID == contact.groupID
        }) {
            contacts[index].name = contact.name
            persistContacts()
            return
        }
        contacts.append(contact)
        persistContacts()
        pruneRecentAgainstWhitelist()
    }

    func addRecentSender(_ recent: RemoteRecentSender) {
        addContact(
            channel: recent.channel,
            senderID: recent.senderID,
            groupID: recent.groupID,
            name: recent.name
        )
    }

    func removeContact(_ id: UUID) {
        contacts.removeAll { $0.id == id }
        persistContacts()
    }

    private func recordRecentSender(
        channel: RemoteChatChannel,
        senderID: String,
        groupID: String?,
        name: String,
        preview: String
    ) {
        let flattened = preview
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let clipped = flattened.count > 60
            ? String(flattened.prefix(60)) + "…"
            : flattened
        let entry = RemoteRecentSender(
            channel: channel,
            senderID: senderID,
            groupID: groupID,
            name: name,
            preview: clipped,
            at: Date()
        )
        recentSenders.removeAll { $0.id == entry.id }
        recentSenders.insert(entry, at: 0)
        if recentSenders.count > Self.maxRecentSenders {
            recentSenders = Array(recentSenders.prefix(Self.maxRecentSenders))
        }
        pruneRecentAgainstWhitelist()
        persistRecentSenders()
    }

    private func pruneRecentAgainstWhitelist() {
        let filtered = recentSenders.filter { recent in
            !contacts.contains {
                $0.allows(
                    channel: recent.channel,
                    senderID: recent.senderID,
                    groupID: recent.groupID
                )
            }
        }
        if filtered.count != recentSenders.count {
            recentSenders = filtered
            persistRecentSenders()
        }
    }

    // MARK: - 微信绑定

    /// 获取登录二维码并开始等用户用微信扫码；二维码过期会自动换，最多换 3 次。
    func startWeChatLogin() {
        guard !isLoggingInWeChat else { return }
        wechatError = nil
        wechatNeedsVerifyCode = false
        submittedVerifyCode = nil
        wechatQRContent = nil
        wechatLoginStatus = "正在获取微信登录二维码…"
        isLoggingInWeChat = true
        let id = UUID()
        wechatLoginTaskID = id
        wechatLoginTask = Task { [weak self] in
            await self?.runWeChatLogin(id: id)
        }
    }

    func submitWeChatVerifyCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submittedVerifyCode = trimmed
        wechatNeedsVerifyCode = false
        wechatLoginStatus = "正在确认验证码…"
    }

    func cancelWeChatLogin() {
        wechatLoginTask?.cancel()
        wechatLoginTask = nil
        wechatLoginTaskID = nil
        isLoggingInWeChat = false
        wechatQRContent = nil
        wechatNeedsVerifyCode = false
        submittedVerifyCode = nil
        wechatLoginStatus = "已取消扫码登录"
        wechatError = nil
    }

    func unbindWeChat() {
        wechatLoginTask?.cancel()
        wechatLoginTask = nil
        wechatLoginTaskID = nil
        isLoggingInWeChat = false
        submittedVerifyCode = nil
        stopWeChatPolling()
        Self.deleteKeychain(service: Self.wechatKeychainService)
        wechatMeta = WeChatMeta()
        persistWeChatMeta()
        wechatBound = false
        wechatNeedsReLogin = false
        wechatNeedsVerifyCode = false
        wechatQRContent = nil
        wechatLoginStatus = ""
        wechatError = nil
    }

    private func runWeChatLogin(id: UUID) async {
        defer {
            if wechatLoginTaskID == id {
                wechatLoginTask = nil
                wechatLoginTaskID = nil
                isLoggingInWeChat = false
            }
        }
        var refreshes = 0
        while !Task.isCancelled {
            let ticket: WeChatLoginQRCode
            do {
                ticket = try await WeChatILinkClient.fetchLoginQRCode()
            } catch {
                if Task.isCancelled { return }
                wechatQRContent = nil
                wechatLoginStatus = ""
                wechatError = error.localizedDescription
                return
            }
            wechatQRContent = ticket.content
            wechatNeedsVerifyCode = false
            submittedVerifyCode = nil
            wechatLoginStatus = "用微信扫一扫上面的二维码，并在微信里确认"

            var pollHost: String?
            var verifyCode: String?
            pollLoop: while !Task.isCancelled {
                // 需要验证码时先等用户填好，再带着验证码继续查。
                while wechatNeedsVerifyCode && submittedVerifyCode == nil && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if Task.isCancelled { return }
                if let submitted = submittedVerifyCode {
                    verifyCode = submitted
                    submittedVerifyCode = nil
                }
                do {
                    let state = try await WeChatILinkClient.pollLoginState(
                        code: ticket.code,
                        verifyCode: verifyCode,
                        host: pollHost
                    )
                    switch state {
                    case .waiting:
                        wechatLoginStatus = "用微信扫一扫上面的二维码，并在微信里确认"
                        try? await Task.sleep(for: .milliseconds(400))
                    case .scanned:
                        wechatLoginStatus = "已扫码，请在微信里点确认"
                    case .needsVerifyCode:
                        submittedVerifyCode = nil
                        verifyCode = nil
                        wechatNeedsVerifyCode = true
                        wechatLoginStatus = "请输入微信里显示的数字验证码"
                    case .verifyCodeBlocked:
                        wechatNeedsVerifyCode = false
                        wechatQRContent = nil
                        wechatLoginStatus = ""
                        wechatError = "验证码输错太多次了，请重新获取二维码。"
                        return
                    case .expired:
                        break pollLoop
                    case .redirect(let host):
                        pollHost = host
                        wechatLoginStatus = "正在按微信的提示继续…"
                    case .binded:
                        if finishStoredWeChatLogin() { return }
                        wechatQRContent = nil
                        wechatLoginStatus = ""
                        wechatError = "这个微信已经绑定过，请重新获取二维码。"
                        return
                    case .confirmed(let credentials):
                        saveWeChat(credentials)
                        return
                    }
                } catch RemoteChatError.unauthorized {
                    if Task.isCancelled { return }
                    wechatNeedsVerifyCode = false
                    wechatQRContent = nil
                    wechatLoginStatus = ""
                    wechatError = "微信登录过期了，请重新获取二维码。"
                    return
                } catch {
                    if Task.isCancelled { return }
                    wechatNeedsVerifyCode = false
                    wechatQRContent = nil
                    wechatLoginStatus = ""
                    wechatError = error.localizedDescription
                    return
                }
            }
            if Task.isCancelled { return }
            guard refreshes < 3 else {
                wechatQRContent = nil
                wechatLoginStatus = ""
                wechatError = "二维码已过期，请重新获取。"
                return
            }
            refreshes += 1
            wechatNeedsVerifyCode = false
            submittedVerifyCode = nil
            verifyCode = nil
            wechatLoginStatus = "二维码已过期，正在换一张…"
        }
    }

    private func finishStoredWeChatLogin() -> Bool {
        let token = Self.readKeychain(service: Self.wechatKeychainService) ?? ""
        guard !wechatMeta.botID.isEmpty, !token.isEmpty else { return false }
        completeWeChatBinding()
        return true
    }

    private func saveWeChat(_ credentials: WeChatBotCredentials) {
        Self.saveKeychain(credentials.botToken, service: Self.wechatKeychainService)
        wechatMeta = WeChatMeta(
            botID: credentials.botID,
            baseURL: credentials.baseURL,
            userID: credentials.userID,
            cursor: "",
            contextTokens: [:]
        )
        persistWeChatMeta()
        completeWeChatBinding()
    }

    private func completeWeChatBinding() {
        // 换了新令牌，旧的收消息循环要先停掉，免得用旧令牌报登录过期。
        stopWeChatPolling()
        wechatBound = true
        wechatNeedsReLogin = false
        wechatNeedsVerifyCode = false
        wechatQRContent = nil
        wechatLoginStatus = "已绑定微信"
        wechatError = nil
        startWeChatPollingIfNeeded()
    }

    // MARK: - 微信收消息

    private func startWeChatPollingIfNeeded() {
        guard isForeground, wechatBound, !wechatNeedsReLogin, wechatPollingTask == nil else {
            return
        }
        let token = Self.readKeychain(service: Self.wechatKeychainService) ?? ""
        guard !token.isEmpty else {
            wechatNeedsReLogin = true
            return
        }
        let cleaned = wechatMeta.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = URL(string: cleaned) ?? WeChatILinkClient.defaultBaseURL
        let client = WeChatILinkClient(baseURL: base, botToken: token)
        let id = UUID()
        wechatPollingID = id
        wechatPollingTask = Task { [weak self] in
            await self?.runWeChatPolling(client: client, id: id)
        }
    }

    private func stopWeChatPolling() {
        wechatPollingTask?.cancel()
        wechatPollingTask = nil
        wechatPollingID = nil
    }

    private func runWeChatPolling(client: WeChatILinkClient, id: UUID) async {
        defer {
            if wechatPollingID == id {
                wechatPollingTask = nil
                wechatPollingID = nil
            }
        }
        while !Task.isCancelled {
            do {
                let page = try await client.fetchUpdates(
                    cursor: wechatMeta.cursor.isEmpty ? nil : wechatMeta.cursor
                )
                if let cursor = page.cursor, !cursor.isEmpty, cursor != wechatMeta.cursor {
                    wechatMeta.cursor = cursor
                    persistWeChatMeta()
                }
                for message in page.messages {
                    if !message.contextToken.isEmpty {
                        wechatMeta.contextTokens[message.senderID] = message.contextToken
                        persistWeChatMeta()
                    }
                    let context = InboundContext(
                        channel: .wechat,
                        senderID: message.senderID,
                        groupID: nil,
                        reply: { [weak self] replyText in
                            await self?.sendWeChatReply(
                                replyText,
                                client: client,
                                senderID: message.senderID
                            )
                        }
                    )
                    Task { @MainActor [weak self] in
                        await self?.handleInbound(context, text: message.text)
                    }
                }
            } catch RemoteChatError.unauthorized {
                if Task.isCancelled { return }
                wechatNeedsReLogin = true
                wechatLoginStatus = "登录已过期，请重新扫码绑定"
                return
            } catch {
                if Task.isCancelled { return }
                // 掉线时先等着再试，不打断正在用的界面。
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func sendWeChatReply(
        _ text: String,
        client: WeChatILinkClient,
        senderID: String
    ) async {
        guard let contextToken = wechatMeta.contextTokens[senderID], !contextToken.isEmpty else {
            wechatError = "还没收到这位联系人最近的来信，暂时没法回复。"
            return
        }
        let segments = RemoteTextSegmenter.split(text, limit: Self.wechatSegmentLimit)
        guard !segments.isEmpty else { return }
        for segment in segments {
            do {
                try await client.sendText(
                    to: senderID,
                    contextToken: contextToken,
                    text: segment
                )
            } catch {
                wechatError = "发回微信失败：\(error.localizedDescription)"
                return
            }
        }
    }

    // MARK: - QQ 绑定与连接

    /// 连接 QQ 机器人；AppSecret 留空时沿用钥匙串里上次保存的。
    func connectQQ(appSecret: String) {
        let appID = qqAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty else {
            qqError = "请先填写 QQ 机器人的 AppID。"
            return
        }
        let typed = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = Self.readKeychain(service: Self.qqKeychainService) ?? ""
        let secret = typed.isEmpty ? stored : typed
        guard !secret.isEmpty else {
            qqError = "请先填写 QQ 机器人的 AppSecret。"
            return
        }
        guard !isLinkingQQ, !qqConnected, qqLoopTask == nil else { return }
        Self.saveKeychain(secret, service: Self.qqKeychainService)
        qqHasCredentials = true
        qqError = nil
        startQQConnectionIfNeeded()
    }

    func unbindQQ() {
        stopQQConnection()
        Self.deleteKeychain(service: Self.qqKeychainService)
        qqHasCredentials = false
        qqConnected = false
        qqError = nil
        qqStatusText = ""
        qqClient = nil
    }

    private func startQQConnectionIfNeeded() {
        guard isForeground, qqHasCredentials, qqLoopTask == nil else { return }
        let appID = qqAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = Self.readKeychain(service: Self.qqKeychainService) ?? ""
        guard !appID.isEmpty, !secret.isEmpty else { return }
        let client = QQBotClient(appID: appID, clientSecret: secret)
        qqClient = client
        qqConnected = false
        isLinkingQQ = true
        qqError = nil
        qqStatusText = "正在连接 QQ…"
        let id = UUID()
        qqLoopID = id
        qqLoopTask = Task { [weak self] in
            await self?.runQQConnectionLoop(client: client, id: id)
        }
    }

    private func stopQQConnection() {
        qqLoopTask?.cancel()
        qqLoopTask = nil
        qqLoopID = nil
        stopQQHeartbeat()
        qqSocket?.cancel(with: .goingAway, reason: nil)
        qqSocket = nil
        qqChannel?.close()
        qqChannel = nil
        qqConnected = false
        isLinkingQQ = false
        if qqHasCredentials {
            qqStatusText = "离开 App 时已暂停，回来后自动连接"
        } else {
            qqStatusText = ""
        }
    }

    private func runQQConnectionLoop(client: QQBotClient, id: UUID) async {
        var localSocket: URLSessionWebSocketTask?
        var localChannel: QQWSChannel?
        defer {
            localChannel?.close()
            localSocket?.cancel(with: .goingAway, reason: nil)
            if qqLoopID == id {
                stopQQHeartbeat()
                qqSocket = nil
                qqChannel = nil
                qqConnected = false
                isLinkingQQ = false
                qqLoopTask = nil
                qqLoopID = nil
            }
        }
        var backoff: TimeInterval = 1
        while !Task.isCancelled {
            do {
                let gateway = try await client.gatewayURL()
                if Task.isCancelled { return }
                let token = try await client.accessToken()
                guard qqLoopID == id, !Task.isCancelled else { return }
                let socket = URLSession.shared.webSocketTask(with: gateway)
                socket.maximumMessageSize = 4 * 1024 * 1024
                localSocket = socket
                qqSocket = socket
                socket.resume()
                let channel = QQWSChannel(socket: socket)
                localChannel = channel
                qqChannel = channel
                qqConnected = false
                qqSessionID = ""
                qqLastSequence = nil
                qqStatusText = "正在连接 QQ…"
                let reason = await runQQSocketSession(
                    channel: channel,
                    client: client,
                    token: token,
                    id: id
                )
                channel.close()
                localChannel = nil
                localSocket = nil
                guard qqLoopID == id, !Task.isCancelled else { return }
                stopQQHeartbeat()
                qqSocket = nil
                qqChannel = nil
                qqConnected = false
                isLinkingQQ = false
                qqStatusText = reason.isEmpty
                    ? "连接已断开，正在重连…"
                    : "连接已断开（\(reason)），正在重连…"
                let wait = backoff
                backoff = min(backoff * 2, 15)
                try? await Task.sleep(for: .seconds(wait))
            } catch RemoteChatError.unauthorized {
                guard qqLoopID == id, !Task.isCancelled else { return }
                qqConnected = false
                isLinkingQQ = false
                qqError = "QQ 登录已过期，请检查 AppID 和 AppSecret 后重新连接。"
                qqStatusText = "未连接"
                return
            } catch {
                guard qqLoopID == id, !Task.isCancelled else { return }
                qqConnected = false
                isLinkingQQ = false
                qqError = error.localizedDescription
                qqStatusText = "未连接，正在重试…"
                let wait = backoff
                backoff = min(backoff * 2, 15)
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func runQQSocketSession(
        channel: QQWSChannel,
        client: QQBotClient,
        token: String,
        id: UUID
    ) async -> String {
        let helloDeadline = Date().addingTimeInterval(15)
        var heartbeatSeconds: TimeInterval = 30
        helloLoop: while true {
            if Task.isCancelled { return "" }
            let remaining = helloDeadline.timeIntervalSinceNow
            if remaining <= 0 { return "等待 QQ 握手超时" }
            switch await channel.next(timeout: remaining) {
            case .message(let text):
                guard qqLoopID == id, !Task.isCancelled else { return "" }
                guard let payload = Self.jsonObject(text) else { continue }
                if let sequence = payload["s"] as? Int { qqLastSequence = sequence }
                let op = payload["op"] as? Int ?? -1
                if op == 10 {
                    let data = payload["d"] as? [String: Any] ?? [:]
                    let interval = (data["heartbeat_interval"] as? NSNumber)?.doubleValue ?? 30000
                    let seconds = max(5, interval / 1000)
                    heartbeatSeconds = seconds
                    if let sessionID = data["session_id"] as? String, !sessionID.isEmpty {
                        qqSessionID = sessionID
                    }
                    guard let identify = Self.qqIdentifyPayload(token: token) else {
                        return "无法生成 QQ 握手内容"
                    }
                    do {
                        try await channel.send(identify)
                    } catch {
                        return "发送 QQ 身份验证失败"
                    }
                    startQQHeartbeat(channel: channel, interval: seconds)
                    qqStatusText = "正在等待 QQ 就绪…"
                    break helloLoop
                }
            case .timeout:
                return "等待 QQ 握手超时"
            case .closed(let reason):
                return reason ?? "连接已关闭"
            }
        }

        while !Task.isCancelled {
            let timeout = max(60, heartbeatSeconds * 2 + 5)
            switch await channel.next(timeout: timeout) {
            case .message(let text):
                guard qqLoopID == id, !Task.isCancelled else { return "" }
                guard let payload = Self.jsonObject(text) else { continue }
                if let sequence = payload["s"] as? Int { qqLastSequence = sequence }
                let op = payload["op"] as? Int ?? -1
                switch op {
                case 0:
                    let type = (payload["t"] as? String) ?? ""
                    let data = payload["d"] as? [String: Any] ?? [:]
                    handleQQDispatch(type: type, data: data, client: client)
                case 1:
                    await sendQQHeartbeat(channel: channel)
                case 7:
                    return "需要重连"
                case 9:
                    return "会话失效"
                default:
                    break
                }
            case .timeout:
                // 心跳回执也没等到，重新连接。
                return "等待 QQ 消息超时"
            case .closed(let reason):
                return reason ?? "连接已关闭"
            }
        }
        return ""
    }

    private func startQQHeartbeat(channel: QQWSChannel, interval: TimeInterval) {
        stopQQHeartbeat()
        qqHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(max(5, interval)))
                if Task.isCancelled { return }
                guard let self else { return }
                await self.sendQQHeartbeat(channel: channel)
            }
        }
    }

    private func sendQQHeartbeat(channel: QQWSChannel) async {
        var payload: [String: Any] = ["op": 1]
        payload["d"] = qqLastSequence.map { $0 as Any } ?? NSNull()
        guard let text = Self.jsonString(payload) else { return }
        try? await channel.send(text)
    }

    private func stopQQHeartbeat() {
        qqHeartbeatTask?.cancel()
        qqHeartbeatTask = nil
    }

    private func handleQQDispatch(
        type: String,
        data: [String: Any],
        client: QQBotClient
    ) {
        switch type {
        case "READY":
            if let sessionID = data["session_id"] as? String, !sessionID.isEmpty {
                qqSessionID = sessionID
            }
            qqConnected = true
            isLinkingQQ = false
            qqStatusText = "已连接"
            qqError = nil
        case "C2C_MESSAGE_CREATE":
            let author = data["author"] as? [String: Any] ?? [:]
            let sender = ((author["user_openid"] as? String)
                ?? (author["id"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sender.isEmpty else { return }
            enqueueQQMessage(
                data: data,
                senderID: sender,
                groupID: nil,
                client: client
            )
        case "GROUP_AT_MESSAGE_CREATE":
            let author = data["author"] as? [String: Any] ?? [:]
            let sender = ((author["member_openid"] as? String)
                ?? (author["user_openid"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let group = (data["group_openid"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sender.isEmpty, !group.isEmpty else { return }
            enqueueQQMessage(
                data: data,
                senderID: sender,
                groupID: group,
                client: client
            )
        default:
            break
        }
    }

    private func enqueueQQMessage(
        data: [String: Any],
        senderID: String,
        groupID: String?,
        client: QQBotClient
    ) {
        let raw = (data["content"] as? String) ?? ""
        let content = Self.strippingQQMentions(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        let messageID = ((data["id"] as? String)
            ?? (data["msg_id"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !messageID.isEmpty else { return }
        let target: QQTarget = groupID.map { .group($0) } ?? .user(senderID)
        let context = InboundContext(
            channel: .qq,
            senderID: senderID,
            groupID: groupID,
            reply: { [weak self] replyText in
                await self?.sendQQReply(
                    replyText,
                    client: client,
                    target: target,
                    msgID: messageID
                )
            }
        )
        Task { @MainActor [weak self] in
            await self?.handleInbound(context, text: content)
        }
    }

    private func sendQQReply(
        _ text: String,
        client: QQBotClient,
        target: QQTarget,
        msgID: String
    ) async {
        let segments = RemoteTextSegmenter.split(text, limit: Self.qqSegmentLimit)
        guard !segments.isEmpty else { return }
        for segment in segments {
            qqNextMessageSeq += 1
            let seq = qqNextMessageSeq
            do {
                try await client.sendText(
                    to: target,
                    content: segment,
                    msgID: msgID,
                    msgSeq: seq
                )
            } catch {
                qqError = "发回 QQ 失败：\(error.localizedDescription)"
                return
            }
        }
    }

    // MARK: - 处理收到的消息

    private func handleInbound(_ context: InboundContext, text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let allowed = contacts.contains {
            $0.allows(
                channel: context.channel,
                senderID: context.senderID,
                groupID: context.groupID
            )
        }
        if !allowed {
            recordRecentSender(
                channel: context.channel,
                senderID: context.senderID,
                groupID: context.groupID,
                name: "",
                preview: trimmed
            )
            return
        }
        if trimmed.hasPrefix("/") {
            await context.reply(commandReply(for: trimmed))
            return
        }
        let reply = await forwardToGroupChat(trimmed)
        await context.reply(reply)
    }

    private func commandReply(for command: String) -> String {
        let parts = command
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let name = parts.first ?? command
        let argument = parts.dropFirst()
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "/群聊":
            return groupChatCommand(argument: argument)
        case "/账号":
            return accountCommand()
        default:
            return Self.helpText
        }
    }

    private static let helpText = """
    可用命令：
    /群聊 — 查看保存的群聊；/群聊 名称或序号 切换默认群聊
    /账号 — 查看保存的账号
    其他文字会交给默认群聊，等成员回复后再发回来。
    """

    private func groupChatCommand(argument: String) -> String {
        reloadSavedThreads()
        let threads = savedThreads
        guard !threads.isEmpty else {
            return "还没有保存的群聊，先在 App 里开始一局群聊。"
        }
        if argument.isEmpty {
            let current = activeThreadID
            let lines = threads.enumerated().map { index, thread -> String in
                let marker = thread.id == current ? "（当前）" : ""
                return "\(index + 1). \(thread.displayTitle) · \(thread.turnCount) 条发言\(marker)"
            }
            return "保存的群聊：\n" + lines.joined(separator: "\n")
                + "\n\n用 /群聊 名称或序号 切换。"
        }
        if let number = Int(argument), number >= 1, number <= threads.count {
            let thread = threads[number - 1]
            setSelectedThread(thread.id)
            return "已切换到「\(thread.displayTitle)」。"
        }
        let lowered = argument.lowercased()
        let exact = threads.first {
            $0.topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowered
        }
        let partial = exact ?? threads.first { $0.topic.lowercased().contains(lowered) }
        if let match = partial {
            setSelectedThread(match.id)
            return "已切换到「\(match.displayTitle)」。"
        }
        return "没有找到「\(argument)」这条群聊，用 /群聊 查看保存的群聊。"
    }

    private func accountCommand() -> String {
        let profiles = ProfileStore.readSavedProfiles()
        guard !profiles.isEmpty else { return "还没有保存的账号。" }
        let lines = profiles.map { profile -> String in
            let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "未命名账号" : name
        }
        return "保存的账号：\n" + lines.joined(separator: "\n")
    }

    /// 把白名单联系人的话交给默认群聊，等新发言说完再整理成回复文字。
    private func forwardToGroupChat(_ text: String) async -> String {
        guard let threadID = activeThreadID else {
            return "还没有群聊，先在 App 里开始一局群聊。"
        }
        guard runner.phase != .running else {
            return "群聊还在回答，稍后再试。"
        }
        let profiles = ProfileStore.readSavedProfiles()
        let existingIDs = Set(
            (ChatHistoryDatabase.shared.allRoomTurns(threadID: threadID) ?? []).map(\.id)
        )
        let outcome = runner.sendToSavedThread(text, threadID: threadID, profiles: profiles)
        switch outcome {
        case .busy:
            return "群聊还在回答，稍后再试。"
        case .failed(let message):
            return message
        case .sent(let threadID, _, _):
            return await waitForGroupReply(threadID: threadID, existingIDs: existingIDs)
        }
    }

    private func waitForGroupReply(threadID: UUID, existingIDs: Set<UUID>) async -> String {
        let deadline = Date().addingTimeInterval(Self.replyWaitDeadline)
        var timedOut = false
        while !Task.isCancelled
            && runner.activeThreadID == threadID
            && runner.phase == .running {
            if Date() >= deadline {
                timedOut = true
                break
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        if timedOut && runner.activeThreadID == threadID && runner.phase == .running {
            return "群聊还在回答，稍后再试。"
        }
        let turns = ChatHistoryDatabase.shared.allRoomTurns(threadID: threadID) ?? []
        let newTurns = turns.filter {
            $0.status == .done
                && !existingIDs.contains($0.id)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return RemoteReplyFormatter.format(turns: newTurns, mode: replyMode)
    }

    // MARK: - 存储

    private func persistContacts() {
        if let data = try? JSONEncoder().encode(contacts) {
            UserDefaults.standard.set(data, forKey: Self.whitelistKey)
        }
    }

    private func persistRecentSenders() {
        if let data = try? JSONEncoder().encode(recentSenders) {
            UserDefaults.standard.set(data, forKey: Self.recentKey)
        }
    }

    private func persistWeChatMeta() {
        if let data = try? JSONEncoder().encode(wechatMeta) {
            UserDefaults.standard.set(data, forKey: Self.wechatMetaKey)
        }
    }

    private static func saveKeychain(_ value: String, service: String) {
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

    private static func readKeychain(service: String) -> String? {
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

    private static func deleteKeychain(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "token"
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - JSON 与 QQ 文本

    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func jsonString(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private static func qqIdentifyPayload(token: String) -> String? {
        jsonString([
            "op": 2,
            "d": [
                "token": "QQBot \(token)",
                "intents": 1 << 25,
                "shard": [0, 1],
                "properties": [
                    "$os": "iOS",
                    "$browser": "MuseAccounts",
                    "$device": "iPhone"
                ]
            ]
        ])
    }

    private static func strippingQQMentions(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<@!?[^>]*>") else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: ""
        )
    }
}
