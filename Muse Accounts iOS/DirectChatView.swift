import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum DirectChatRole: Equatable {
    case user
    case assistant
}

enum DirectChatStatus: Equatable {
    case sending
    case streaming
    case waitingApproval
    case done
    case stopped
    case failed
    case unconfirmed
}

enum DirectChatApprovalState: Equatable {
    case waiting
    case submitting(MuseApprovalOption)
    case autoApproved(MuseApprovalOption, round: Int)
    case resolved(MuseApprovalOption)
    case cancelled
}

struct DirectChatApproval: Identifiable, Equatable {
    let approvalID: String
    let summary: String
    let displayHint: String?
    let allowAlwaysScope: String?
    let messageRevision: Int?
    let options: [MuseApprovalOption]
    var state: DirectChatApprovalState

    var id: String { approvalID }

    init(request: MuseApprovalRequest, state: DirectChatApprovalState) {
        self.approvalID = request.approvalID
        self.summary = request.summary
        self.displayHint = request.displayHint
        self.allowAlwaysScope = request.allowAlwaysScope
        self.messageRevision = request.messageRevision
        if request.provider == .hark {
            self.options = request.options.isEmpty
                ? [
                    MuseApprovalOption(label: "允许", decision: "approve", destructive: false),
                    MuseApprovalOption(label: "拒绝", decision: "deny", destructive: true)
                ]
                : request.options
        } else {
            self.options = MuseApprovalDecision.allCases.map(\.option)
        }
        self.state = state
    }

    init(
        approvalID: String,
        summary: String,
        displayHint: String?,
        allowAlwaysScope: String?,
        messageRevision: Int?,
        options: [MuseApprovalOption],
        state: DirectChatApprovalState
    ) {
        self.approvalID = approvalID
        self.summary = summary
        self.displayHint = displayHint
        self.allowAlwaysScope = allowAlwaysScope
        self.messageRevision = messageRevision
        self.options = options
        self.state = state
    }

    /// 始终允许 / 始终拒绝时写回的范围，换成看得懂的文字。
    var scopeText: String? {
        guard let scope = allowAlwaysScope?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !scope.isEmpty else { return nil }
        switch scope.lowercased() {
        case "entity":
            return "这个来源"
        case "destination_domain":
            return "这个网站"
        case "conversation", "session":
            return "这次对话"
        default:
            return scope
        }
    }
}

/// 每个账号自己的自动批准开关与最大次数，只保存在这台手机上。
@MainActor
final class DirectAutoApproveSettings: ObservableObject {
    static let shared = DirectAutoApproveSettings()
    static let roundOptions = [1, 3, 5, 10, 20]
    static let defaultRounds = 5

    @Published private var enabledByProfile: [UUID: Bool] = [:]
    @Published private var roundsByProfile: [UUID: Int] = [:]

    private func enabledKey(_ profileID: UUID) -> String {
        "muse-accounts:ios:direct-auto-approve:v1:\(profileID.uuidString)"
    }

    private func roundsKey(_ profileID: UUID) -> String {
        "muse-accounts:ios:direct-auto-approve-max:v1:\(profileID.uuidString)"
    }

    func isEnabled(for profileID: UUID) -> Bool {
        if let value = enabledByProfile[profileID] { return value }
        return UserDefaults.standard.bool(forKey: enabledKey(profileID))
    }

    func setEnabled(_ value: Bool, for profileID: UUID) {
        enabledByProfile[profileID] = value
        UserDefaults.standard.set(value, forKey: enabledKey(profileID))
    }

    func maxRounds(for profileID: UUID) -> Int {
        if let value = roundsByProfile[profileID] { return value }
        let stored = UserDefaults.standard.integer(forKey: roundsKey(profileID))
        guard stored > 0 else { return Self.defaultRounds }
        if Self.roundOptions.contains(stored) { return stored }
        return Self.roundOptions.min(by: { abs($0 - stored) < abs($1 - stored) })
            ?? Self.defaultRounds
    }

    func setMaxRounds(_ value: Int, for profileID: UUID) {
        let resolved = Self.roundOptions.min(by: { abs($0 - value) < abs($1 - value) })
            ?? Self.defaultRounds
        roundsByProfile[profileID] = resolved
        UserDefaults.standard.set(resolved, forKey: roundsKey(profileID))
    }

    func policy(for profileID: UUID) -> MuseAutoApprovePolicy {
        MuseAutoApprovePolicy(
            enabled: isEnabled(for: profileID),
            maxRounds: maxRounds(for: profileID)
        )
    }
}

/// 一条消息引用到的上一条消息：只带发送方和引用文字，不改被引用消息本身。
struct DirectChatQuote: Equatable {
    let role: DirectChatRole
    let text: String

    init(role: DirectChatRole, text: String) {
        self.role = role
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var senderTitle: String {
        role == .user ? "我" : "对方"
    }

    var isEmpty: Bool {
        text.isEmpty
    }
}

struct DirectChatMessage: Identifiable, Equatable {
    let id: UUID
    let role: DirectChatRole
    var text: String
    var status: DirectChatStatus
    var errorMessage: String?
    var approvals: [DirectChatApproval]
    var media: [MuseChatMediaItem]
    /// 这条消息引用到的上一条消息；引用为空时不保存也不显示。
    var quote: DirectChatQuote?

    init(
        id: UUID = UUID(),
        role: DirectChatRole,
        text: String,
        status: DirectChatStatus,
        errorMessage: String? = nil,
        approvals: [DirectChatApproval] = [],
        media: [MuseChatMediaItem] = [],
        quote: DirectChatQuote? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.status = status
        self.errorMessage = errorMessage
        self.approvals = approvals
        self.media = media
        self.quote = quote?.isEmpty == false ? quote : nil
    }
}

/// 按账号来源选择直连客户端：Muse 走加密通道，Hark 与 Cue 走各自的网页接口，
/// Dot 用钥匙串里的 OAuth 令牌走它的接口，小豆用账号自己网页存储里的 Cookie。
@MainActor
enum DirectChatClient {
    case muse(MuseChatClient)
    case hark(HarkChatClient)
    case cue(CueChatClient)
    case dot(DotChatClient)
    case doubao(DoubaoChatClient)

    init(
        profileID: UUID,
        provider: MuseChatProvider,
        cueAgent: CueAgentProfile?,
        dotRoomID: String?,
        doubaoConversationID: String?
    ) {
        switch provider {
        case .muse:
            self = .muse(MuseChatClient(profileID: profileID))
        case .hark:
            self = .hark(HarkChatClient(profileID: profileID))
        case .cue:
            self = .cue(CueChatClient(profileID: profileID, agent: cueAgent))
        case .dot:
            self = .dot(DotChatClient(profileID: profileID, roomID: dotRoomID))
        case .doubao:
            self = .doubao(
                DoubaoChatClient(profileID: profileID, conversationID: doubaoConversationID)
            )
        }
    }

    func cancel() {
        switch self {
        case .muse(let client):
            client.cancel()
        case .hark(let client):
            client.cancel()
        case .cue(let client):
            client.cancel()
        case .dot(let client):
            client.cancel()
        case .doubao(let client):
            client.cancel()
        }
    }

    func send(
        prompt: String,
        attachments: [MuseUploadAttachment],
        autoApprove: MuseAutoApprovePolicy?,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalOption, Int) -> Void)?,
        onAttachmentsUploaded: (@MainActor () -> Void)?,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)?
    ) async -> MuseChatOutcome {
        switch self {
        case .muse(let client):
            return await client.send(
                prompt: prompt,
                attachments: attachments,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: { request, decision, round in
                    onAutoApproved?(request, decision.option, round)
                },
                onAttachmentsUploaded: onAttachmentsUploaded,
                onMedia: onMedia
            )
        case .hark(let client):
            return await client.send(
                prompt: prompt,
                attachments: attachments,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onAttachmentsUploaded: onAttachmentsUploaded,
                onMedia: onMedia
            )
        case .cue(let client):
            return await client.send(
                prompt: prompt,
                attachments: attachments,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onAttachmentsUploaded: onAttachmentsUploaded,
                onMedia: onMedia
            )
        case .dot(let client):
            return await client.send(
                prompt: prompt,
                attachments: attachments,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onAttachmentsUploaded: onAttachmentsUploaded,
                onMedia: onMedia
            )
        case .doubao(let client):
            return await client.send(
                prompt: prompt,
                attachments: attachments,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onAttachmentsUploaded: onAttachmentsUploaded,
                onMedia: onMedia
            )
        }
    }

    func resolveApproval(
        approval: MuseApprovalRequest,
        decision: MuseApprovalOption,
        autoApprove: MuseAutoApprovePolicy?,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalOption, Int) -> Void)?,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)?
    ) async -> MuseChatOutcome {
        switch self {
        case .muse(let client):
            guard let museDecision = MuseApprovalDecision.fromWire(decision.decision) else {
                return .unavailable("Muse 审批类型不支持：\(decision.decision)")
            }
            return await client.resolveApproval(
                approval: approval,
                decision: museDecision,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: { request, autoDecision, round in
                    onAutoApproved?(request, autoDecision.option, round)
                },
                onMedia: onMedia
            )
        case .hark(let client):
            return await client.resolveApproval(
                approval: approval,
                decision: decision,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onMedia: onMedia
            )
        case .cue(let client):
            return await client.resolveApproval(
                approval: approval,
                decision: decision,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onMedia: onMedia
            )
        case .dot(let client):
            return await client.resolveApproval(
                approval: approval,
                decision: decision,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onMedia: onMedia
            )
        case .doubao(let client):
            return await client.resolveApproval(
                approval: approval,
                decision: decision,
                autoApprove: autoApprove,
                onPartial: onPartial,
                onAutoApproved: onAutoApproved,
                onMedia: onMedia
            )
        }
    }
}

/// 一个账号的直连会话：只发文字、收藏流式回复、停止和失败重试；
/// 协议用不上时自动退回这个账号原来的网页会话。
@MainActor
final class DirectChatSession: ObservableObject {
    let profileID: UUID
    private let store: ProfileStore

    @Published private(set) var messages: [DirectChatMessage] = [] {
        didSet {
            persistChangedMessages(from: oldValue, to: messages)
        }
    }
    @Published private(set) var hasOlderMessages = false
    @Published private(set) var isLoadingOlderMessages = false
    @Published private(set) var isSending = false
    @Published private(set) var isLoadingCueHistory = false
    @Published private(set) var isSyncingCueAgents = false
    @Published private(set) var isLoadingDotHistory = false
    @Published private(set) var isSyncingDot = false
    @Published private(set) var dotLoggedIn = false
    @Published private(set) var dotProfile: DotAccountProfile?
    @Published private(set) var dotRooms: [DotRoom] = []
    @Published private(set) var dotQuotaWindows: [DotQuotaWindow] = []
    @Published private(set) var activeDotRoomID: String?
    @Published private(set) var dotMessage: String?
    @Published private(set) var isLoadingDoubaoHistory = false
    @Published private(set) var isSyncingDoubao = false
    @Published private(set) var doubaoLoggedIn = false
    @Published private(set) var doubaoConversations: [DoubaoRecentConversation] = []
    @Published private(set) var doubaoQuotaWindows: [DoubaoQuotaWindow] = []
    @Published private(set) var activeDoubaoConversationID: String?
    @Published private(set) var doubaoMessage: String?

    private var sendTask: Task<Void, Never>?
    private var activeClient: DirectChatClient?
    private var fallbackHandler: (() -> Void)?
    private var fallbackFired = false
    private var didPrepareCue = false
    private var didPrepareDot = false
    private var didPrepareDoubao = false
    private var pendingApproval: MuseApprovalRequest?
    private var pendingApprovalMessageID: UUID?
    private var oldestLoadedSeq: Int?
    private var loadedThreadKey = "main"
    private var isRestoringHistory = false
    private var persistDebounceTask: Task<Void, Never>?
    private var pendingPersist: [UUID: DirectChatMessage] = [:]
    private var pendingPersistThreadKey = "main"

    init(profileID: UUID, store: ProfileStore) {
        self.profileID = profileID
        self.store = store
        self.dotLoggedIn = DotKeychain.hasTokens(for: profileID)
        restorePersistedHistoryIfNeeded()
    }

    func setFallbackHandler(_ handler: (() -> Void)?) {
        fallbackHandler = handler
        if handler != nil {
            fallbackFired = false
        }
    }

    // MARK: - 本地聊天记录（SQLite）

    /// 这个账号当前对话的本地记录分栏：Cue 按 Agent、Dot 按房间、小豆按会话分开，
    /// Muse 与 Hark 每个账号只有一条。
    private func currentThreadKey() -> String {
        guard let profile = store.profile(with: profileID) else { return "main" }
        if profile.isCueSite, let agent = profile.activeCueAgent {
            return "cue:\(agent.agentUID)"
        }
        if profile.isDotSite, let roomID = activeDotRoomID,
           !roomID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "dot:\(roomID)"
        }
        if profile.isDoubaoSite, let conversationID = activeDoubaoConversationID,
           !conversationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "doubao:\(conversationID)"
        }
        return "main"
    }

    /// 换到当前分栏的本地记录：只在分栏变了或者内存里还没有消息时读一次。
    private func restorePersistedHistoryIfNeeded() {
        let key = currentThreadKey()
        guard key != loadedThreadKey || messages.isEmpty else { return }
        let page = ChatHistoryDatabase.shared.recentDirectMessages(
            profileID: profileID,
            threadKey: key
        )
        loadedThreadKey = key
        oldestLoadedSeq = page.oldestSeq
        hasOlderMessages = page.hasOlder
        isLoadingOlderMessages = false
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        pendingPersist.removeAll()
        pendingPersistThreadKey = key
        isRestoringHistory = true
        messages = page.messages
        isRestoringHistory = false
    }

    /// 再往前读一页更早的消息，插到列表最上面。
    func loadOlderMessages() {
        guard !isLoadingOlderMessages,
              hasOlderMessages,
              let oldest = oldestLoadedSeq else {
            return
        }
        isLoadingOlderMessages = true
        let key = loadedThreadKey
        let page = ChatHistoryDatabase.shared.olderDirectMessages(
            profileID: profileID,
            threadKey: key,
            beforeSeq: oldest
        )
        isLoadingOlderMessages = false
        guard key == loadedThreadKey else { return }
        if !page.messages.isEmpty {
            isRestoringHistory = true
            messages.insert(contentsOf: page.messages, at: 0)
            isRestoringHistory = false
        }
        if let nextOldest = page.oldestSeq {
            oldestLoadedSeq = nextOldest
        }
        hasOlderMessages = page.hasOlder
    }

    /// 这个账号当前会话在本机保存的消息条数：既算已经载入内存的，也算更早没载入的。
    var localMessageCount: Int {
        let stored = ChatHistoryDatabase.shared.directMessageCount(
            profileID: profileID,
            threadKey: loadedThreadKey
        )
        return max(stored, messages.count)
    }

    /// 只清掉这个账号当前会话在本机的聊天记录，返回删掉的条数；
    /// 其他账号、已保存的附件文件、账号资料和 Muse 会话都不动。
    @discardableResult
    func clearLocalHistory() -> Int {
        let loaded = messages.count
        if isSending {
            // 还在回复时先停掉这一条，免得清空后还有回调往列表里写。
            stop()
        }
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        pendingPersist.removeAll()
        let key = loadedThreadKey
        let removed = ChatHistoryDatabase.shared.clearDirectMessages(
            profileID: profileID,
            threadKey: key
        )
        pendingPersistThreadKey = key
        oldestLoadedSeq = nil
        hasOlderMessages = false
        isLoadingOlderMessages = false
        isRestoringHistory = true
        messages = []
        isRestoringHistory = false
        return max(removed, loaded)
    }

    private func resetConversationState() {
        pendingApproval = nil
        pendingApprovalMessageID = nil
    }

    /// 只把变了的那几条写进 SQLite；流式回复先合并一会儿再写，
    /// 发送完成、停止、失败和审批变化都马上写。
    private func persistChangedMessages(
        from oldMessages: [DirectChatMessage],
        to newMessages: [DirectChatMessage]
    ) {
        guard !isRestoringHistory else { return }
        var oldByID: [UUID: DirectChatMessage] = [:]
        oldByID.reserveCapacity(oldMessages.count)
        for message in oldMessages {
            oldByID[message.id] = message
        }
        var changed: [DirectChatMessage] = []
        var hasFinalChange = false
        for message in newMessages {
            let transient = message.status == .sending || message.status == .streaming
            guard let previous = oldByID[message.id] else {
                changed.append(message)
                if !transient { hasFinalChange = true }
                continue
            }
            if previous != message {
                changed.append(message)
                if !transient { hasFinalChange = true }
            }
        }
        guard !changed.isEmpty else { return }
        let key = loadedThreadKey
        if pendingPersistThreadKey != key {
            flushPendingPersistence()
        }
        if hasFinalChange {
            var merged = pendingPersist
            for message in changed {
                merged[message.id] = message
            }
            pendingPersist.removeAll()
            persistDebounceTask?.cancel()
            persistDebounceTask = nil
            pendingPersistThreadKey = key
            var ordered: [DirectChatMessage] = []
            ordered.reserveCapacity(merged.count)
            for message in newMessages {
                if let value = merged.removeValue(forKey: message.id) {
                    ordered.append(value)
                }
            }
            if !merged.isEmpty {
                ordered.append(contentsOf: merged.values)
            }
            ChatHistoryDatabase.shared.upsertDirectMessages(
                ordered,
                profileID: profileID,
                threadKey: key
            )
        } else {
            for message in changed {
                pendingPersist[message.id] = message
            }
            pendingPersistThreadKey = key
            if persistDebounceTask == nil {
                persistDebounceTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    self?.flushPendingPersistence()
                }
            }
        }
    }

    /// 把攒着的流式更新写进 SQLite。
    private func flushPendingPersistence() {
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        guard !pendingPersist.isEmpty else { return }
        let key = pendingPersistThreadKey
        let pending = pendingPersist.values.sorted { $0.id.uuidString < $1.id.uuidString }
        pendingPersist.removeAll()
        ChatHistoryDatabase.shared.upsertDirectMessages(
            pending,
            profileID: profileID,
            threadKey: key
        )
    }

    /// 远端历史读进来并写进 SQLite 后，按最早一条重新算出还能不能往前翻。
    private func refreshHistoryPagination() {
        let state = ChatHistoryDatabase.shared.directHistoryState(
            profileID: profileID,
            threadKey: loadedThreadKey,
            firstMessageID: messages.first?.id
        )
        oldestLoadedSeq = state.oldestSeq
        hasOlderMessages = state.hasOlder
    }

    private func makeDirectChatClient() -> DirectChatClient {
        let profile = store.profile(with: profileID)
        let provider: MuseChatProvider
        if profile?.isDoubaoSite == true {
            provider = .doubao
        } else if profile?.isDotSite == true {
            provider = .dot
        } else if profile?.isCueSite == true {
            provider = .cue
        } else if profile?.isHarkSite == true {
            provider = .hark
        } else {
            provider = .muse
        }
        return DirectChatClient(
            profileID: profileID,
            provider: provider,
            cueAgent: profile?.activeCueAgent,
            dotRoomID: activeDotRoomID,
            doubaoConversationID: activeDoubaoConversationID
        )
    }

    func send(
        _ text: String,
        attachments: [MuseChatMediaItem] = [],
        quote: DirectChatQuote? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !attachments.isEmpty), !isSending else { return }

        var outgoing = attachments
        for index in outgoing.indices {
            outgoing[index].direction = .outgoing
            outgoing[index].state = .ready
            outgoing[index].serverPath = nil
        }
        let assistantID = UUID()
        messages.append(
            DirectChatMessage(
                role: .user,
                text: trimmed,
                status: .done,
                media: outgoing,
                quote: quote
            )
        )
        messages.append(DirectChatMessage(id: assistantID, role: .assistant, text: "", status: .sending))
        startSend(prompt: trimmed, attachments: outgoing, assistantID: assistantID)
    }

    func retry(_ messageID: UUID) {
        guard !isSending else { return }
        resendPreviousPrompt(forAssistantID: messageID)
    }

    /// 最后一条对方回复已经完成，并且前面有能重试的问题时才能重新生成。
    var canRegenerateLastReply: Bool {
        guard !isSending,
              let last = messages.last,
              last.role == .assistant,
              last.status == .done else {
            return false
        }
        return hasRetryablePrompt(before: last.id)
    }

    /// 重新生成最后一条已完成的对方回复：把同一问题再次发给这个账号，替换这条回复。
    func regenerateLastReply() {
        guard !isSending,
              let last = messages.last,
              last.role == .assistant,
              last.status == .done,
              hasRetryablePrompt(before: last.id) else {
            return
        }
        resendPreviousPrompt(forAssistantID: last.id)
    }

    private func hasRetryablePrompt(before messageID: UUID) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].role == .assistant,
              let userIndex = messages[..<index].lastIndex(where: { $0.role == .user }) else {
            return false
        }
        let prompt = messages[userIndex].text
        return !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !messages[userIndex].media.isEmpty
    }

    private func resendPreviousPrompt(forAssistantID messageID: UUID) {
        guard !isSending,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].role == .assistant,
              let userIndex = messages[..<index].lastIndex(where: { $0.role == .user }) else {
            return
        }
        let prompt = messages[userIndex].text
        var retryMedia = messages[userIndex].media
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !retryMedia.isEmpty else {
            return
        }
        for mediaIndex in retryMedia.indices {
            retryMedia[mediaIndex].state = .ready
        }
        messages[userIndex].media = retryMedia
        messages[index].text = ""
        messages[index].status = .sending
        messages[index].errorMessage = nil
        messages[index].approvals = []
        messages[index].media = []
        pendingApproval = nil
        pendingApprovalMessageID = nil
        startSend(prompt: prompt, attachments: retryMedia, assistantID: messageID)
    }

    func stop() {
        guard isSending else { return }
        if let messageID = pendingApprovalMessageID, let request = pendingApproval {
            setApprovalState(.cancelled, request: request, assistantID: messageID)
            pendingApproval = nil
            pendingApprovalMessageID = nil
            forceUpdateAssistant(messageID, status: .stopped)
            isSending = false
            sendTask?.cancel()
            activeClient?.cancel()
            return
        }
        if let assistantIndex = messages.lastIndex(where: {
            $0.role == .assistant && ($0.status == .sending || $0.status == .streaming)
        }) {
            failUploadingUserMediaIfNeeded(assistantID: messages[assistantIndex].id)
        }
        sendTask?.cancel()
        activeClient?.cancel()
    }

    /// 卡片上点了决定：把结果发回 Muse / Hark，然后接着读同一段回复。
    func respondToApproval(messageID: UUID, approvalID: String, decision: MuseApprovalOption) {
        guard isSending,
              let request = pendingApproval,
              request.approvalID == approvalID,
              pendingApprovalMessageID == messageID,
              let message = messages.first(where: { $0.id == messageID }),
              let approval = message.approvals.first(where: { $0.approvalID == approvalID }),
              approval.state == .waiting else {
            return
        }
        let baseText = message.text
        pendingApproval = nil
        pendingApprovalMessageID = nil
        setApprovalState(.submitting(decision), request: request, assistantID: messageID)

        let client = makeDirectChatClient()
        activeClient = client
        let policy = DirectAutoApproveSettings.shared.policy(for: profileID)

        sendTask = Task { @MainActor in
            let outcome = await client.resolveApproval(
                approval: request,
                decision: decision,
                autoApprove: policy,
                onPartial: { [weak self] partial in
                    let merged = Self.mergingContinuation(base: baseText, continuation: partial)
                    self?.updateAssistant(messageID, text: merged, status: .streaming)
                },
                onAutoApproved: { [weak self] autoRequest, autoDecision, round in
                    self?.setApprovalState(
                        .autoApproved(autoDecision, round: round),
                        request: autoRequest,
                        assistantID: messageID
                    )
                },
                onMedia: { [weak self] media in
                    self?.appendAssistantMedia(media, assistantID: messageID)
                }
            )
            self.activeClient = nil
            self.sendTask = nil
            switch outcome {
            case .awaitingApproval(let partial, let nextApproval):
                self.setApprovalState(.resolved(decision), request: request, assistantID: messageID)
                self.handleAwaitingApproval(
                    partial: partial,
                    approval: nextApproval,
                    assistantID: messageID,
                    baseText: baseText
                )
            default:
                if case .stopped = outcome {
                    self.setApprovalState(.cancelled, request: request, assistantID: messageID)
                } else {
                    self.setApprovalState(.resolved(decision), request: request, assistantID: messageID)
                }
                self.isSending = false
                self.finishApproval(outcome, assistantID: messageID, baseText: baseText)
            }
        }
    }

    private func startSend(
        prompt: String,
        attachments: [MuseChatMediaItem],
        assistantID: UUID
    ) {
        fallbackFired = false
        isSending = true
        pendingApproval = nil
        pendingApprovalMessageID = nil

        let uploads: [MuseUploadAttachment]
        if attachments.isEmpty {
            uploads = []
        } else {
            var built: [MuseUploadAttachment] = []
            var missing = false
            for media in attachments {
                guard let url = media.localURL,
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                    missing = true
                    break
                }
                let mime = media.mimeType
                    ?? MuseMediaCollector.detectMimeFromMagic(data)
                    ?? MuseMediaCollector.inferMimeFromExtension(media.filename)
                    ?? "application/octet-stream"
                built.append(
                    MuseUploadAttachment(
                        name: media.filename,
                        mimeType: mime,
                        data: data
                    )
                )
            }
            if missing {
                setUserMediaFailedIfUnsent(for: assistantID, message: "无法读取附件")
                forceUpdateAssistant(
                    assistantID,
                    status: .failed,
                    errorMessage: "有附件读不出来了，去掉后重新发送。"
                )
                isSending = false
                return
            }
            uploads = built
        }
        if !attachments.isEmpty {
            setUserMediaState(for: assistantID, state: .uploading)
        }

        let client = makeDirectChatClient()
        activeClient = client
        let policy = DirectAutoApproveSettings.shared.policy(for: profileID)
        let effectivePrompt = promptWithAttachmentText(prompt, attachments: attachments)

        sendTask = Task { @MainActor in
            let outcome = await client.send(
                prompt: effectivePrompt,
                attachments: uploads,
                autoApprove: policy,
                onPartial: { [weak self] partial in
                    self?.updateAssistant(assistantID, text: partial, status: .streaming)
                },
                onAutoApproved: { [weak self] request, decision, round in
                    self?.setApprovalState(
                        .autoApproved(decision, round: round),
                        request: request,
                        assistantID: assistantID
                    )
                },
                onAttachmentsUploaded: { [weak self] in
                    self?.setUserMediaState(for: assistantID, state: .uploaded)
                },
                onMedia: { [weak self] media in
                    self?.appendAssistantMedia(media, assistantID: assistantID)
                }
            )
            self.activeClient = nil
            self.sendTask = nil
            self.isSending = false
            self.finish(outcome: outcome, assistantID: assistantID)
        }
    }

    /// 把 PDF、docx、xlsx 附件里提取出的正文接在发给 AI 的文字后面；
    /// 没有可提取的正文时，原样发出原来的文字和附件。
    private func promptWithAttachmentText(_ prompt: String, attachments: [MuseChatMediaItem]) -> String {
        let blocks = attachments.compactMap { media -> String? in
            guard let url = media.localURL,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  case .extracted(let text) = AttachmentTextExtractor.extract(
                      data: data,
                      filename: media.filename,
                      mimeType: media.mimeType
                  ) else {
                return nil
            }
            return AttachmentTextExtractor.block(filename: media.filename, text: text)
        }
        return AttachmentTextExtractor.prompt(prompt, blocks: blocks)
    }

    // MARK: - Cue Agent 与历史

    /// 打开 Cue 直连对话时同步一次官方 Agent 列表，并读取当前官方 Agent 的历史。
    func prepareCueIfNeeded() {
        guard !didPrepareCue,
              let profile = store.profile(with: profileID),
              profile.isCueSite else {
            return
        }
        didPrepareCue = true
        Task { @MainActor in
            await self.syncCueAgentsInternal()
            if Task.isCancelled || self.fallbackFired || self.isSending { return }
            guard let current = self.store.profile(with: self.profileID)?.activeCueAgent else {
                return
            }
            self.restorePersistedHistoryIfNeeded()
            if self.messages.isEmpty,
               !current.isCustom,
               !current.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await self.loadCueHistory(for: current)
            }
        }
    }

    func syncCueAgents() {
        guard !isSyncingCueAgents,
              !isSending,
              let profile = store.profile(with: profileID),
              profile.isCueSite else {
            return
        }
        Task { @MainActor in
            await self.syncCueAgentsInternal()
        }
    }

    private func syncCueAgentsInternal() async {
        guard !isSyncingCueAgents else { return }
        isSyncingCueAgents = true
        defer { isSyncingCueAgents = false }
        switch await CueProtocol.listAgents(profileID: profileID) {
        case .success(let agents):
            let previousActiveUID = store.profile(with: profileID)?.activeCueAgent?.agentUID
            store.applyRemoteCueAgents(agents, for: profileID)
            if let current = store.profile(with: profileID)?.activeCueAgent,
               current.agentUID != previousActiveUID,
               !isSending {
                resetConversationState()
                restorePersistedHistoryIfNeeded()
                if messages.isEmpty,
                   !current.isCustom,
                   !current.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await loadCueHistory(for: current)
                }
            }
        case .needsAuth(let message):
            handleCueNeedsAuth(message)
        case .unavailable:
            handleCueUnavailable()
        }
    }

    func selectCueAgent(_ agentUID: String) {
        guard !isSending,
              let profile = store.profile(with: profileID),
              profile.isCueSite,
              let agent = profile.cueAgents.first(where: { $0.agentUID == agentUID }) else {
            return
        }
        store.selectCueAgent(profileID, agentUID: agent.agentUID)
        resetConversationState()
        restorePersistedHistoryIfNeeded()
        guard !agent.isCustom, messages.isEmpty else { return }
        Task { @MainActor in
            await self.loadCueHistory(for: agent)
        }
    }

    /// 保存或更新本地自定义角色；返回错误文字，成功时返回 nil。
    func saveCueCustomRole(
        roleID: String?,
        name: String,
        sessionUID: String?,
        rolePrompt: String?
    ) -> String? {
        guard let profile = store.profile(with: profileID), profile.isCueSite else {
            return "未找到对应的 Cue 账号"
        }
        let cleanName = String(
            name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)
        )
        guard !cleanName.isEmpty else { return "角色名称不能为空" }

        let trimmedPrompt = rolePrompt?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanPrompt = trimmedPrompt.isEmpty
            ? nil
            : String(trimmedPrompt.prefix(2000))

        let rawSession = sessionUID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedSession: String
        if !rawSession.isEmpty {
            guard let normalized = CueProtocol.normalizeSessionUID(rawSession)
                ?? (!rawSession.contains("/") && !rawSession.contains(":")
                    ? rawSession : nil) else {
                return "会话 UID 无效"
            }
            resolvedSession = normalized
        } else {
            let fallback = profile.activeCueAgent?.sessionUID
                .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? profile.cueAgents
                    .first(where: {
                        !$0.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    })?
                    .sessionUID
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""
            guard !fallback.isEmpty else {
                return "请先同步 Cue Agent 或发送一条消息以绑定基础会话 ID"
            }
            resolvedSession = fallback
        }

        let targetUID: String
        if let roleID, !roleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targetUID = roleID.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            targetUID = "custom-role-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        }
        store.saveCueCustomRole(
            for: profileID,
            agentUID: targetUID,
            name: cleanName,
            sessionUID: resolvedSession,
            rolePrompt: cleanPrompt
        )
        resetConversationState()
        restorePersistedHistoryIfNeeded()
        return nil
    }

    private func loadCueHistory(for agent: CueAgentProfile) async {
        guard !agent.isCustom else { return }
        let session = agent.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !session.isEmpty else { return }
        isLoadingCueHistory = true
        defer { isLoadingCueHistory = false }
        switch await CueProtocol.fetchHistory(profileID: profileID, sessionUID: session) {
        case .success(let remote):
            guard !Task.isCancelled, !fallbackFired, messages.isEmpty,
                  store.profile(with: profileID)?.activeCueAgent?.agentUID == agent.agentUID else {
                return
            }
            messages = remote.compactMap { item in
                let media = CueProtocol.mediaItems(from: item.attachments)
                let text = item.content
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !media.isEmpty else {
                    return nil
                }
                return DirectChatMessage(
                    id: ChatHistoryDatabase.stableID("cue:\(session):\(item.id)"),
                    role: item.role == "user" ? .user : .assistant,
                    text: text,
                    status: .done,
                    media: media
                )
            }
            refreshHistoryPagination()
        case .needsAuth(let message):
            handleCueNeedsAuth(message)
        case .unavailable:
            handleCueUnavailable()
        }
    }

    private func handleCueNeedsAuth(_ message: String) {
        _ = message
        let address = store.profile(with: profileID)?.loginPageAddress
        store.setNeedsReLogin(profileID, true, loginPageAddress: address)
        triggerFallback()
    }

    private func handleCueUnavailable() {
        triggerFallback()
    }

    // MARK: - Dot 登录、资料、房间与额度窗口

    /// 打开 Dot 直连对话时：已登录就读一次资料、房间与额度窗口，并载入当前房间的消息；
    /// 还没登录就留在页面上，由工具栏菜单用系统浏览器登录。
    func prepareDotIfNeeded() {
        guard !didPrepareDot,
              let profile = store.profile(with: profileID),
              profile.isDotSite else {
            return
        }
        didPrepareDot = true
        dotLoggedIn = DotKeychain.hasTokens(for: profileID)
        guard dotLoggedIn else { return }
        Task { @MainActor in
            await self.syncDotInternal(loadHistory: true)
        }
    }

    /// 用系统浏览器登录 Dot；成功后把资料、房间、额度窗口与当前房间的消息读进来。
    func loginDot() {
        guard !isSyncingDot else { return }
        dotMessage = nil
        isSyncingDot = true
        Task { @MainActor in
            let outcome = await DotOAuth.login(profileID: profileID)
            self.isSyncingDot = false
            switch outcome {
            case .success:
                self.dotLoggedIn = true
                self.store.setNeedsReLogin(self.profileID, false)
                await self.syncDotInternal(loadHistory: true)
            case .cancelled:
                break
            case .failed(let message):
                self.dotMessage = message
            }
        }
    }

    func logoutDot() {
        guard !isSending else { return }
        DotKeychain.deleteTokens(for: profileID)
        dotLoggedIn = false
        dotProfile = nil
        dotRooms = []
        dotQuotaWindows = []
        activeDotRoomID = nil
        dotMessage = nil
        resetConversationState()
        persistDebounceTask?.cancel()
        persistDebounceTask = nil
        pendingPersist.removeAll()
        oldestLoadedSeq = nil
        hasOlderMessages = false
        isLoadingOlderMessages = false
        isRestoringHistory = true
        messages = []
        isRestoringHistory = false
    }

    func refreshDot() {
        guard dotLoggedIn, !isSyncingDot, !isSending else { return }
        Task { @MainActor in
            await self.syncDotInternal(loadHistory: false)
        }
    }

    func selectDotRoom(_ roomID: String) {
        guard !isSending,
              dotRooms.contains(where: { $0.roomID == roomID }) else {
            return
        }
        activeDotRoomID = roomID
        resetConversationState()
        restorePersistedHistoryIfNeeded()
        guard messages.isEmpty else { return }
        Task { @MainActor in
            await self.loadDotHistory(for: roomID)
        }
    }

    private func syncDotInternal(loadHistory: Bool) async {
        guard !isSyncingDot else { return }
        isSyncingDot = true
        defer { isSyncingDot = false }
        dotMessage = nil

        switch await DotProtocol.fetchProfile(profileID: profileID) {
        case .success(let profile):
            dotProfile = profile
            if store.profile(with: profileID)?.needsReLogin == true {
                store.setNeedsReLogin(profileID, false)
            }
        case .needsAuth(let message):
            handleDotNeedsAuth(message)
            return
        case .forbidden(let message):
            handleDotForbidden(message)
            return
        case .riskControl(let message):
            handleDotRiskControl(message)
            return
        case .unavailable(let message):
            dotMessage = message
            return
        }
        if Task.isCancelled || fallbackFired || isSending { return }

        switch await DotProtocol.fetchRooms(profileID: profileID) {
        case .success(let rooms):
            dotRooms = rooms
            let previousRoomID = activeDotRoomID
            if let current = activeDotRoomID,
               !rooms.contains(where: { $0.roomID == current }) {
                activeDotRoomID = nil
            }
            if activeDotRoomID == nil {
                activeDotRoomID = rooms.first?.roomID
            }
            if activeDotRoomID != previousRoomID, !isSending {
                resetConversationState()
                restorePersistedHistoryIfNeeded()
            }
            if loadHistory, let roomID = activeDotRoomID, !isSending, messages.isEmpty {
                restorePersistedHistoryIfNeeded()
                if messages.isEmpty {
                    await loadDotHistory(for: roomID)
                }
            }
        case .needsAuth(let message):
            handleDotNeedsAuth(message)
            return
        case .forbidden(let message):
            handleDotForbidden(message)
            return
        case .riskControl(let message):
            handleDotRiskControl(message)
            return
        case .unavailable(let message):
            dotMessage = message
            return
        }
        if Task.isCancelled || fallbackFired || isSending { return }

        switch await DotProtocol.fetchQuota(profileID: profileID) {
        case .success(let info):
            dotQuotaWindows = info.windows
            if let text = DotProtocol.quotaText(from: info) {
                MuseQuotaRefresher.apply(
                    .success(MuseQuotaInfo(text: text)),
                    profileID: profileID,
                    store: store
                )
            }
        case .needsAuth:
            handleDotNeedsAuth("Dot 登录已过期")
        case .fallback:
            break
        }
    }

    /// 直连对话刚收到一条回复后马上补读一次额度：这一轮对话会消耗用量，
    /// 等两分钟一次的定时刷新，卡片上的百分比会落后。读不到就不动原来的用量。
    private func refreshQuotaAfterReply() {
        guard let profile = store.profile(with: profileID),
              DirectRefreshProtocol.isDirectSite(profile) else { return }
        Task { @MainActor in
            let outcome = await DirectRefreshProtocol.quota(for: profile)
            guard case .success = outcome else { return }
            MuseQuotaRefresher.apply(outcome, profileID: profileID, store: store)
        }
    }

    private func loadDotHistory(for roomID: String) async {
        guard !isLoadingDotHistory else { return }
        isLoadingDotHistory = true
        defer { isLoadingDotHistory = false }
        switch await DotProtocol.fetchRoomMessages(profileID: profileID, roomID: roomID) {
        case .success(let remote):
            guard !Task.isCancelled,
                  !fallbackFired,
                  messages.isEmpty,
                  activeDotRoomID == roomID else {
                return
            }
            messages = remote.compactMap { message in
                let text = message.content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return DirectChatMessage(
                    id: ChatHistoryDatabase.stableID("dot:\(roomID):\(message.id)"),
                    role: message.role == "user" ? .user : .assistant,
                    text: message.content,
                    status: .done
                )
            }
            refreshHistoryPagination()
        case .needsAuth(let message):
            handleDotNeedsAuth(message)
        case .forbidden(let message):
            handleDotForbidden(message)
        case .riskControl(let message):
            handleDotRiskControl(message)
        case .unavailable(let message):
            dotMessage = message
        }
    }

    private func handleDotNeedsAuth(_ message: String) {
        _ = message
        // 令牌已经换不到新的了，清掉钥匙串里的旧令牌，下次还能重新登录。
        DotKeychain.deleteTokens(for: profileID)
        dotLoggedIn = false
        let address = store.profile(with: profileID)?.loginPageAddress
        store.setNeedsReLogin(profileID, true, loginPageAddress: address)
        triggerFallback()
    }

    private func handleDotForbidden(_ message: String) {
        _ = message
        triggerFallback()
    }

    private func handleDotRiskControl(_ message: String) {
        _ = message
        triggerFallback()
    }

    // MARK: - 小豆登录、最近会话与额度窗口

    /// 打开小豆直连对话时：账号自己的网页存储里有 Cookie 就读一次最近会话与额度窗口，
    /// 并载入当前会话的消息；还没有 Cookie 就留在页面上，由工具栏菜单扫码或手机号登录。
    func prepareDoubaoIfNeeded() {
        guard let profile = store.profile(with: profileID), profile.isDoubaoSite else {
            return
        }
        if didPrepareDoubao && doubaoLoggedIn { return }
        didPrepareDoubao = true
        Task { @MainActor in
            guard !self.isSending, !self.isSyncingDoubao else { return }
            let cookieHeader = await DoubaoHTTP.cookieHeader(for: self.profileID)
            let loggedIn = !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            self.doubaoLoggedIn = loggedIn
            guard loggedIn, !self.fallbackFired else { return }
            await self.syncDoubaoInternal(loadHistory: true)
        }
    }

    /// 扫码或手机号登录成功后：Cookie 已经写进这个账号自己的网页存储，
    /// 接着读最近会话、额度窗口与当前会话的消息。
    func completeDoubaoLogin() {
        doubaoMessage = nil
        doubaoLoggedIn = true
        store.setNeedsReLogin(profileID, false)
        Task { @MainActor in
            await self.syncDoubaoInternal(loadHistory: true)
        }
    }

    func refreshDoubao() {
        guard doubaoLoggedIn, !isSyncingDoubao, !isSending else { return }
        Task { @MainActor in
            await self.syncDoubaoInternal(loadHistory: false)
        }
    }

    func selectDoubaoConversation(_ conversationID: String) {
        guard !isSending,
              doubaoConversations.contains(where: { $0.conversationID == conversationID }) else {
            return
        }
        activeDoubaoConversationID = conversationID
        resetConversationState()
        restorePersistedHistoryIfNeeded()
        guard messages.isEmpty else { return }
        Task { @MainActor in
            await self.loadDoubaoHistory(for: conversationID)
        }
    }

    private func syncDoubaoInternal(loadHistory: Bool) async {
        guard !isSyncingDoubao else { return }
        isSyncingDoubao = true
        defer { isSyncingDoubao = false }
        doubaoMessage = nil

        switch await DoubaoProtocol.fetchRecentConversations(profileID: profileID) {
        case .success(let conversations):
            doubaoConversations = conversations
            if store.profile(with: profileID)?.needsReLogin == true {
                store.setNeedsReLogin(profileID, false)
            }
            let previousConversationID = activeDoubaoConversationID
            if let current = activeDoubaoConversationID,
               !conversations.contains(where: { $0.conversationID == current }) {
                activeDoubaoConversationID = nil
            }
            if activeDoubaoConversationID == nil {
                activeDoubaoConversationID = conversations.first?.conversationID
            }
            if activeDoubaoConversationID != previousConversationID, !isSending {
                resetConversationState()
                restorePersistedHistoryIfNeeded()
            }
            if loadHistory, let conversationID = activeDoubaoConversationID,
               !isSending, messages.isEmpty {
                restorePersistedHistoryIfNeeded()
                if messages.isEmpty {
                    await loadDoubaoHistory(for: conversationID)
                }
            }
        case .needsAuth(let message):
            handleDoubaoNeedsAuth(message)
            return
        case .unavailable(let message):
            handleDoubaoUnavailable(message)
            return
        }
        if Task.isCancelled || fallbackFired || isSending { return }

        switch await DoubaoProtocol.fetchQuota(profileID: profileID) {
        case .success(let info):
            doubaoQuotaWindows = info.windows
            if let text = DoubaoProtocol.quotaText(from: info) {
                MuseQuotaRefresher.apply(
                    .success(MuseQuotaInfo(text: text)),
                    profileID: profileID,
                    store: store
                )
            }
        case .needsAuth:
            handleDoubaoNeedsAuth("小豆登录已过期")
        case .fallback:
            break
        }
    }

    private func loadDoubaoHistory(for conversationID: String) async {
        guard !isLoadingDoubaoHistory else { return }
        isLoadingDoubaoHistory = true
        defer { isLoadingDoubaoHistory = false }
        switch await DoubaoProtocol.fetchConversationMessages(
            profileID: profileID,
            conversationID: conversationID
        ) {
        case .success(let remote):
            guard !Task.isCancelled,
                  !fallbackFired,
                  messages.isEmpty,
                  activeDoubaoConversationID == conversationID else {
                return
            }
            messages = remote.compactMap { message in
                let text = message.content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return DirectChatMessage(
                    id: ChatHistoryDatabase.stableID("doubao:\(conversationID):\(message.id)"),
                    role: message.role == "user" ? .user : .assistant,
                    text: message.content,
                    status: .done
                )
            }
            refreshHistoryPagination()
        case .needsAuth(let message):
            handleDoubaoNeedsAuth(message)
        case .unavailable(let message):
            handleDoubaoUnavailable(message)
        }
    }

    private func handleDoubaoNeedsAuth(_ message: String) {
        _ = message
        doubaoLoggedIn = false
        let address = store.profile(with: profileID)?.loginPageAddress
        store.setNeedsReLogin(profileID, true, loginPageAddress: address)
        triggerFallback()
    }

    private func handleDoubaoUnavailable(_ message: String) {
        doubaoMessage = message
        triggerFallback()
    }

    private func setUserMediaState(for assistantID: UUID, state: MuseChatMediaState) {
        guard let assistantIndex = messages.firstIndex(where: { $0.id == assistantID }),
              let userIndex = messages[..<assistantIndex].lastIndex(where: { $0.role == .user }) else {
            return
        }
        guard !messages[userIndex].media.isEmpty else { return }
        for index in messages[userIndex].media.indices {
            messages[userIndex].media[index].state = state
        }
    }

    private func setUserMediaFailedIfUnsent(for assistantID: UUID, message: String) {
        guard let assistantIndex = messages.firstIndex(where: { $0.id == assistantID }),
              let userIndex = messages[..<assistantIndex].lastIndex(where: { $0.role == .user }) else {
            return
        }
        for index in messages[userIndex].media.indices {
            switch messages[userIndex].media[index].state {
            case .uploaded, .received:
                continue
            default:
                messages[userIndex].media[index].state = .failed(message)
            }
        }
    }

    private func failUploadingUserMediaIfNeeded(assistantID: UUID) {
        guard let assistantIndex = messages.firstIndex(where: { $0.id == assistantID }),
              let userIndex = messages[..<assistantIndex].lastIndex(where: { $0.role == .user }) else {
            return
        }
        for index in messages[userIndex].media.indices {
            if case .uploading = messages[userIndex].media[index].state {
                messages[userIndex].media[index].state = .failed("已停止")
            }
        }
    }

    private func appendAssistantMedia(_ media: [MuseChatMediaItem], assistantID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
        var updated = messages[index]
        for item in media {
            guard !updated.media.contains(where: { $0.id == item.id }) else { continue }
            var copy = item
            copy.direction = .incoming
            copy.state = .received
            updated.media.append(copy)
        }
        messages[index] = updated
    }

    private func updateAssistant(
        _ id: UUID,
        text: String? = nil,
        status: DirectChatStatus? = nil,
        errorMessage: String? = nil
    ) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        let currentStatus = messages[index].status
        guard currentStatus == .sending
            || currentStatus == .streaming
            || currentStatus == .waitingApproval else {
            return
        }
        var updated = messages[index]
        if let text { updated.text = text }
        if let status { updated.status = status }
        if let errorMessage { updated.errorMessage = errorMessage }
        messages[index] = updated
    }

    private func setApprovalState(
        _ state: DirectChatApprovalState,
        request: MuseApprovalRequest,
        assistantID: UUID
    ) {
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
        var updated = messages[index]
        if let approvalIndex = updated.approvals.firstIndex(where: {
            $0.approvalID == request.approvalID
        }) {
            updated.approvals[approvalIndex].state = state
        } else {
            updated.approvals.append(DirectChatApproval(request: request, state: state))
        }
        messages[index] = updated
    }

    private func handleAwaitingApproval(
        partial: String,
        approval: MuseApprovalRequest,
        assistantID: UUID,
        baseText: String = ""
    ) {
        pendingApproval = approval
        pendingApprovalMessageID = assistantID
        isSending = true
        let merged = Self.mergingContinuation(base: baseText, continuation: partial)
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
        var updated = messages[index]
        if !merged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.text = merged
        }
        updated.status = .waitingApproval
        updated.errorMessage = nil
        if let approvalIndex = updated.approvals.firstIndex(where: {
            $0.approvalID == approval.approvalID
        }) {
            if updated.approvals[approvalIndex].state != .waiting {
                updated.approvals[approvalIndex].state = .waiting
            }
        } else {
            updated.approvals.append(DirectChatApproval(request: approval, state: .waiting))
        }
        messages[index] = updated
    }

    private func finish(outcome: MuseChatOutcome, assistantID: UUID) {
        switch outcome {
        case .success(let text):
            forceUpdateAssistant(assistantID, text: text, status: .done)
            refreshQuotaAfterReply()
        case .awaitingApproval(let partial, let approval):
            handleAwaitingApproval(
                partial: partial,
                approval: approval,
                assistantID: assistantID
            )
        case .stopped:
            failUploadingUserMediaIfNeeded(assistantID: assistantID)
            forceUpdateAssistant(assistantID, status: .stopped)
        case .failed(let message):
            setUserMediaFailedIfUnsent(for: assistantID, message: message)
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
        case .needsAuth(let message):
            markNeedsAuthAndFallback(assistantID, message: message)
        case .unavailable(let message):
            setUserMediaFailedIfUnsent(for: assistantID, message: message)
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        }
    }

    private func finishApproval(
        _ outcome: MuseChatOutcome,
        assistantID: UUID,
        baseText: String
    ) {
        switch outcome {
        case .success(let continuation):
            let merged = Self.mergingContinuation(base: baseText, continuation: continuation)
            forceUpdateAssistant(assistantID, text: merged, status: .done)
            refreshQuotaAfterReply()
        case .stopped:
            forceUpdateAssistant(assistantID, status: .stopped)
        case .failed(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        case .needsAuth(let message):
            markNeedsAuthAndFallback(assistantID, message: message)
        case .unavailable(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        case .awaitingApproval:
            break
        }
    }

    private func markNeedsAuthAndFallback(_ assistantID: UUID, message: String) {
        let address = store.profile(with: profileID)?.loginPageAddress
        store.setNeedsReLogin(profileID, true, loginPageAddress: address)
        setUserMediaFailedIfUnsent(for: assistantID, message: message)
        forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
        triggerFallback()
    }

    /// 让失败的消息也能直接回到这个账号的网页会话。
    func fallbackToWeb() {
        triggerFallback()
    }

    private func forceUpdateAssistant(
        _ id: UUID,
        text: String? = nil,
        status: DirectChatStatus,
        errorMessage: String? = nil
    ) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        var updated = messages[index]
        if let text { updated.text = text }
        updated.status = status
        if let errorMessage { updated.errorMessage = errorMessage }
        messages[index] = updated
    }

    private static func mergingContinuation(base: String, continuation: String) -> String {
        guard !continuation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return base
        }
        guard !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return continuation
        }
        if base.hasSuffix("\n") || continuation.hasPrefix("\n") {
            return base + continuation
        }
        return base + "\n\n" + continuation
    }

    private func triggerFallback() {
        guard !fallbackFired else { return }
        fallbackFired = true
        fallbackHandler?()
    }
}

@MainActor
final class MuseDirectChatStore {
    static let shared = MuseDirectChatStore()
    private var sessions: [UUID: DirectChatSession] = [:]

    func session(for profileID: UUID, store: ProfileStore) -> DirectChatSession {
        if let existing = sessions[profileID] {
            return existing
        }
        let session = DirectChatSession(profileID: profileID, store: store)
        sessions[profileID] = session
        return session
    }
}

/// 搜索结果里按发送方筛选：全部、我，或者对方。
private enum DirectChatSearchSender: String, CaseIterable, Identifiable {
    case all
    case mine
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "全部"
        case .mine:
            return "我"
        case .other:
            return "对方"
        }
    }
}

/// 直连对话页：不打开账号网页，直接通过各账号自己的协议接口收发文字。
struct DirectChatView: View {
    let profileID: UUID
    @ObservedObject var store: ProfileStore
    @ObservedObject var session: DirectChatSession
    let onFallbackToWeb: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var autoApprove = DirectAutoApproveSettings.shared
    @State private var draft = ""
    @State private var quotedMessage: DirectChatQuote?
    @State private var pendingAttachments: [MuseChatMediaItem] = []
    @State private var pendingAttachmentExtractions: [String: AttachmentTextExtractor.Outcome] = [:]
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var isShowingPhotosPicker = false
    @State private var isShowingFileImporter = false
    @State private var isShowingAttachmentLimitAlert = false
    @State private var isShowingExtractionAlert = false
    @State private var extractionAlertFilename = ""
    @State private var mediaSheet: DirectMediaSheet?
    @State private var cueRoleEditor: CueRoleEditor?
    @State private var doubaoLoginSheet: DoubaoLoginSheet?
    @State private var translationText = ""
    @State private var isShowingTranslation = false
    @State private var copyNotice: String?
    @State private var copyNoticeTask: Task<Void, Never>?
    @State private var markdownExportDocument = DirectChatMarkdownDocument()
    @State private var isExportingMarkdown = false
    @State private var shareText = ""
    @State private var isShowingShareSheet = false
    @State private var isShowingClearHistoryConfirmation = false
    @State private var clearHistoryCount = 0
    @State private var searchText = ""
    @State private var searchSender: DirectChatSearchSender = .all
    /// 朗读对方回复的开关，以及已经读过的那条回复，避免重复朗读。
    @State private var readsReplies = false
    @State private var spokenReplyID: UUID?
    @State private var spokenReplyText: String?
    @StateObject private var speechReader = DirectChatSpeechReader()
    @FocusState private var isComposerFocused: Bool
    @FocusState private var isSearchFocused: Bool

    private var profile: MuseProfile? {
        store.profile(with: profileID)
    }

    private var canSend: Bool {
        session.isSending
            || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingAttachments.isEmpty
    }

    private var activeQuote: DirectChatQuote? {
        guard let quotedMessage, !quotedMessage.isEmpty else { return nil }
        return quotedMessage
    }

    /// 聊天页顶部的账号头像与名称，方便随时确认正在和哪个账号对话。
    @ViewBuilder
    private var accountHeader: some View {
        if let profile {
            HStack(spacing: 10) {
                ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(profile.siteHost) · 直连对话")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if session.isSending {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Color.white.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                accountHeader
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        chatSearchBar(proxy: proxy)
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                if isSearchingMessages {
                                    searchResultsContent(proxy: proxy)
                                } else {
                                    if session.hasOlderMessages || session.isLoadingOlderMessages {
                                        Button {
                                            Haptics.buttonTap()
                                            session.loadOlderMessages()
                                        } label: {
                                            HStack(spacing: 6) {
                                                if session.isLoadingOlderMessages {
                                                    ProgressView()
                                                        .controlSize(.small)
                                                }
                                                Text(session.isLoadingOlderMessages
                                                    ? "正在读取更早的消息…"
                                                    : "加载更早的消息")
                                                    .font(.footnote.weight(.semibold))
                                            }
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(session.isLoadingOlderMessages)
                                    }
                                    if (session.isLoadingCueHistory || session.isLoadingDotHistory
                                        || session.isLoadingDoubaoHistory)
                                        && session.messages.isEmpty {
                                        VStack(spacing: 8) {
                                            ProgressView()
                                            Text(historyLoadingText)
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.top, 56)
                                    } else if session.messages.isEmpty {
                                        emptyState
                                    }
                                    ForEach(session.messages) { message in
                                        messageRow(message)
                                            .id(message.id)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .overlay(alignment: .bottom) {
                            if let copyNotice {
                                Text(copyNotice)
                                    .font(.footnote.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(.regularMaterial, in: Capsule())
                                    .padding(.bottom, 12)
                                    .transition(.opacity)
                            }
                        }
                        .onChange(of: session.messages) { oldMessages, newMessages in
                            guard !isSearchingMessages else { return }
                            guard let last = newMessages.last,
                                  last.id != oldMessages.last?.id else { return }
                            withAnimation(.easeOut(duration: 0.18)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                        .onAppear {
                            guard let last = session.messages.last else { return }
                            Task { @MainActor in
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
                composer
            }
            .background(AppPageBackdrop())
            .navigationTitle(profile?.name ?? "直连对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exportMarkdown()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(exportableMessages.isEmpty)
                    .accessibilityLabel("导出会话为 Markdown")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        shareConversation()
                    } label: {
                        Image(systemName: "square.and.arrow.up.on.square")
                    }
                    .disabled(exportableMessages.isEmpty)
                    .accessibilityLabel("分享会话为纯文本")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        copyConversation()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .disabled(exportableMessages.isEmpty)
                    .accessibilityLabel("复制整段会话")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        requestClearLocalHistory()
                    } label: {
                        Image(systemName: "eraser")
                    }
                    .disabled(localHistoryCount == 0)
                    .accessibilityLabel("清空本地聊天记录")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        toggleReadingReplies()
                    } label: {
                        Image(systemName: readsReplies ? "speaker.wave.2.fill" : "speaker.wave.2")
                    }
                    .foregroundStyle(readsReplies ? AppTint.activeColor : Color.primary)
                    .accessibilityLabel(readsReplies ? "停止朗读对方回复" : "朗读对方最新回复")
                    if profile?.isCueSite == true {
                        cueAgentMenu
                    } else if profile?.isDoubaoSite == true {
                        doubaoMenu
                    } else if profile?.isDotSite == true {
                        dotAccountMenu
                    } else {
                        autoApproveMenu
                    }
                }
            }
            .onAppear {
                session.setFallbackHandler { onFallbackToWeb() }
                session.prepareCueIfNeeded()
                session.prepareDotIfNeeded()
                session.prepareDoubaoIfNeeded()
            }
            .onDisappear {
                session.setFallbackHandler(nil)
                // 离开页面就停下朗读，并把开关收起来。
                readsReplies = false
                spokenReplyID = nil
                spokenReplyText = nil
                speechReader.stop()
            }
            .onChange(of: session.messages) { _, _ in
                readLatestReplyIfNeeded()
            }
            .onChange(of: searchText) { _, newValue in
                // 搜索文字清空后筛选跟着收起，下次搜索从「全部」开始。
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchSender = .all
                }
            }
            .onChange(of: session.messages.isEmpty) { _, isEmpty in
                if isEmpty {
                    quotedMessage = nil
                }
            }
            .photosPicker(
                isPresented: $isShowingPhotosPicker,
                selection: $pickedPhotos,
                maxSelectionCount: max(1, MuseMediaLimits.maxCount - pendingAttachments.count),
                matching: .images
            )
            .onChange(of: pickedPhotos) { _, items in
                guard !items.isEmpty else { return }
                loadPickedPhotos(items)
            }
            .fileImporter(
                isPresented: $isShowingFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true,
                onCompletion: handleFileImport
            )
            .alert("最多 12 个附件", isPresented: $isShowingAttachmentLimitAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("一条消息最多带 12 个图片或文件，多出来的没有加入。")
            }
            .alert("未能提取附件正文", isPresented: $isShowingExtractionAlert) {
                Button("改发原文件", role: .cancel) {}
            } message: {
                Text("「\(extractionAlertFilename)」可能是扫描件或加密文件，没能提取出文字；发送时会改发原文件。")
            }
            .sheet(item: $mediaSheet) { sheet in
                switch sheet {
                case .preview(let url):
                    DirectMediaQuickLook(url: url)
                        .ignoresSafeArea()
                case .share(let url):
                    ActivityShareSheet(items: [url])
                }
            }
            .sheet(item: $cueRoleEditor) { editor in
                CueCustomRoleSheet(
                    session: session,
                    existing: editor.agent
                )
            }
            .sheet(item: $doubaoLoginSheet) { sheet in
                switch sheet {
                case .qr:
                    DoubaoQRCodeSheet(profileID: profileID) {
                        session.completeDoubaoLogin()
                    }
                case .phone:
                    DoubaoPhoneLoginSheet(profileID: profileID) {
                        session.completeDoubaoLogin()
                    }
                }
            }
            .appTranslationPresentation(
                isPresented: $isShowingTranslation,
                text: translationText
            )
            .fileExporter(
                isPresented: $isExportingMarkdown,
                document: markdownExportDocument,
                contentType: DirectChatMarkdownDocument.markdownType,
                defaultFilename: markdownExportFilename
            ) { _ in }
            .confirmationDialog(
                "清空这 \(clearHistoryCount) 条本地聊天记录？",
                isPresented: $isShowingClearHistoryConfirmation,
                titleVisibility: .visible
            ) {
                Button("清空记录", role: .destructive) {
                    clearLocalHistory()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除这个账号当前会话在这台手机上保存的聊天记录；其他账号、已保存的附件文件、账号资料和 Muse 会话都会保留。")
            }
            .sheet(isPresented: $isShowingShareSheet) {
                ActivityShareSheet(items: [shareText])
            }
        }
    }

    private func translateMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        translationText = trimmed
        isShowingTranslation = true
    }

    private func translationButton(for text: String) -> some View {
        Button {
            Haptics.buttonTap()
            translateMessage(text)
        } label: {
            Label("翻译", systemImage: "character.bubble")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel("翻译这条消息")
    }

    private func copyButton(for message: DirectChatMessage) -> some View {
        let text = message.text
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            copyReply(text)
        } label: {
            Label("复制", systemImage: "doc.on.doc")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(!hasText)
        .accessibilityLabel("复制这条回复")
    }

    private var regenerateButton: some View {
        let canRegenerate = session.canRegenerateLastReply
        return Button {
            guard session.canRegenerateLastReply else { return }
            Haptics.buttonTap()
            session.regenerateLastReply()
        } label: {
            Label("重新生成", systemImage: "arrow.clockwise")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(!canRegenerate)
        .accessibilityLabel("重新生成这条回复")
    }

    private func copyReply(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        UIPasteboard.general.string = text
        Haptics.buttonTap()
        showNotice("已复制回复")
    }

    private func showNotice(_ message: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            copyNotice = message
        }
        copyNoticeTask?.cancel()
        copyNoticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if copyNotice == message {
                    copyNotice = nil
                }
            }
        }
    }

    private func saveNoteButton(for message: DirectChatMessage) -> some View {
        let hasText = !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            saveReplyAsNote(message)
        } label: {
            Label("保存到笔记", systemImage: "book.closed")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(!hasText)
        .accessibilityLabel("把这条回复保存为笔记")
    }

    private func saveReplyAsNote(_ message: DirectChatMessage) {
        let text = message.text
        guard message.role == .assistant,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let question: String
        if let index = session.messages.firstIndex(where: { $0.id == message.id }),
           let userIndex = session.messages[..<index].lastIndex(where: { $0.role == .user }) {
            question = session.messages[userIndex].text
        } else {
            question = ""
        }
        let cleanQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleanQuestion.isEmpty
            ? "直连对话回复"
            : String(cleanQuestion.prefix(40))
        let note = NotebookNote(
            title: title,
            body: text,
            tags: ["直连对话"]
        )
        NotebookStore.shared.insert(note)
        Haptics.buttonTap()
        showNotice("已保存到笔记")
    }

    /// 朗读开关：打开就朗读对方最新回复，再点一次就停下。
    private func toggleReadingReplies() {
        Haptics.selectionChanged()
        if readsReplies {
            readsReplies = false
            spokenReplyID = nil
            spokenReplyText = nil
            speechReader.stop()
            return
        }
        readsReplies = true
        readLatestReplyIfNeeded()
    }

    /// 对方最新的一条回复；还没完成、空回复或只有附件时先跳过，开关保持打开。
    private func readLatestReplyIfNeeded() {
        guard readsReplies else { return }
        guard let latest = session.messages.last(where: { $0.role == .assistant }),
              latest.status == .done else {
            return
        }
        let text = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 空回复和只有附件的消息跳过，开关保持打开。
        guard !text.isEmpty else { return }
        if spokenReplyID == latest.id, spokenReplyText == text { return }
        spokenReplyID = latest.id
        spokenReplyText = text
        speechReader.speak(text: text)
    }

    /// 有文字、能写进导出文件的消息；空回复和只有附件的不算。
    private var exportableMessages: [DirectChatMessage] {
        session.messages.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var markdownExportFilename: String {
        let cleaned = (profile?.name ?? "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cleaned.isEmpty ? "直连对话" : cleaned)-直连对话.md"
    }

    private func exportMarkdown() {
        let messages = exportableMessages
        guard !messages.isEmpty else { return }
        Haptics.buttonTap()
        markdownExportDocument = DirectChatMarkdownDocument(
            text: directChatMarkdown(messages)
        )
        isExportingMarkdown = true
    }

    /// 这个账号当前会话保存在本机的消息条数；没有记录时清空操作禁用。
    private var localHistoryCount: Int {
        session.localMessageCount
    }

    private func requestClearLocalHistory() {
        let count = session.localMessageCount
        guard count > 0 else { return }
        Haptics.buttonTap()
        clearHistoryCount = count
        isShowingClearHistoryConfirmation = true
    }

    private func clearLocalHistory() {
        let removed = session.clearLocalHistory()
        Haptics.buttonTap()
        showNotice(removed > 0 ? "已清空 \(removed) 条本地记录" : "已清空本地记录")
    }

    private func directChatMarkdown(_ messages: [DirectChatMessage]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var lines: [String] = []
        let name = (profile?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("# 直连对话\(name.isEmpty ? "" : "：\(name)")")
        lines.append("")
        lines.append("_导出时间：\(formatter.string(from: Date())) · \(messages.count) 条消息_")
        lines.append("")
        for message in messages {
            guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            lines.append("### \(message.role == .user ? "我" : "对方")")
            lines.append("")
            lines.append(message.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// 这段会话的纯文本：每条消息先标出发送方，再写文字，跳过空消息。
    private var conversationPlainText: String {
        exportableMessages
            .map { "\($0.role == .user ? "我" : "对方")：\($0.text)" }
            .joined(separator: "\n")
    }

    private func shareConversation() {
        let messages = exportableMessages
        guard !messages.isEmpty else { return }
        Haptics.buttonTap()
        shareText = conversationPlainText
        isShowingShareSheet = true
    }

    /// 把这段会话的纯文本复制到剪贴板并给一句简短确认，只读已保存的记录。
    private func copyConversation() {
        let text = conversationPlainText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        UIPasteboard.general.string = text
        Haptics.buttonTap()
        showNotice("已复制整段会话")
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchingMessages: Bool {
        !trimmedSearchText.isEmpty
    }

    private var matchingMessages: [DirectChatMessage] {
        let query = trimmedSearchText
        guard !query.isEmpty else { return [] }
        return session.messages.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    /// 搜索结果里只留下所选发送方的消息；这个筛选只影响显示。
    private func senderFilteredResults(_ matches: [DirectChatMessage]) -> [DirectChatMessage] {
        switch searchSender {
        case .all:
            return matches
        case .mine:
            return matches.filter { $0.role == .user }
        case .other:
            return matches.filter { $0.role == .assistant }
        }
    }

    /// 只筛到某一位发送方、没有匹配结果时的说明。
    private var searchSenderEmptyText: String {
        switch searchSender {
        case .all:
            return "当前账号的本地对话里没有包含「\(trimmedSearchText)」的消息。"
        case .mine:
            return "当前账号的本地对话里没有我发的包含「\(trimmedSearchText)」的消息，换到「全部」或「对方」看看。"
        case .other:
            return "当前账号的本地对话里没有对方发的包含「\(trimmedSearchText)」的消息，换到「全部」或「我」看看。"
        }
    }

    private func chatSearchBar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索历史消息", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isSearchFocused)
            if !searchText.isEmpty {
                Button {
                    clearSearch(proxy: proxy)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Color.white.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func searchResultsContent(proxy: ScrollViewProxy) -> some View {
        let matches = matchingMessages
        if matches.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                Text("没有匹配的消息")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("当前账号的本地对话里没有包含「\(trimmedSearchText)」的消息。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
            .accessibilityElement(children: .combine)
        } else {
            Picker("按发送方筛选", selection: $searchSender) {
                ForEach(DirectChatSearchSender.allCases) { sender in
                    Text(sender.title).tag(sender)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("按发送方筛选搜索结果")
            let results = senderFilteredResults(matches)
            Text("\(results.count) 条匹配")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
                .accessibilityLabel("找到 \(results.count) 条匹配消息")
            if results.isEmpty {
                Text(searchSenderEmptyText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
                    .padding(.horizontal, 8)
                    .accessibilityElement(children: .combine)
            } else {
                ForEach(results) { message in
                    Button {
                        jumpToSearchResult(message.id, proxy: proxy)
                    } label: {
                        searchResultRow(message)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func searchResultRow(_ message: DirectChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(message.role == .user ? "我" : (profile?.name ?? "对方"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(
                        message.role == .user ? AppTint.activeColor : Color.secondary
                    )
                Spacer(minLength: 0)
                Image(systemName: "arrow.down.forward.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flatCardBackground(cornerRadius: 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(message.role == .user ? "我" : (profile?.name ?? "对方"))：\(message.text)")
        .accessibilityHint("跳到这条消息")
    }

    private func jumpToSearchResult(_ messageID: UUID, proxy: ScrollViewProxy) {
        Haptics.buttonTap()
        isSearchFocused = false
        searchText = ""
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(messageID, anchor: .center)
            }
        }
    }

    private func clearSearch(proxy: ScrollViewProxy) {
        Haptics.buttonTap()
        isSearchFocused = false
        searchText = ""
        guard let last = session.messages.last else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private var historyLoadingText: String {
        if session.isLoadingDoubaoHistory { return "正在读取小豆最近会话…" }
        if session.isLoadingDotHistory { return "正在读取 Dot 房间消息…" }
        return "正在读取 Cue 历史…"
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(emptyStateText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    private var emptyStateText: String {
        if profile?.isDoubaoSite == true {
            return session.doubaoLoggedIn
                ? "不用打开网页，直接给这个小豆账号发消息。"
                : "不用打开网页，先从工具栏用二维码或手机号登录小豆。"
        }
        if profile?.isDotSite == true {
            return session.dotLoggedIn
                ? "不用打开网页，直接给这个 Dot 账号发消息。"
                : "不用打开网页，先从工具栏用系统浏览器登录 Dot。"
        }
        if profile?.isCueSite == true {
            return "不用打开网页，直接给这个 Cue 账号发消息。"
        }
        if profile?.isHarkSite == true {
            return "不用打开网页，直接给这个 Hark 账号发消息。"
        }
        return "不用打开网页，直接给这个 Muse 账号发消息。"
    }

    /// 对方回复顶部的账号头像与名称。
    private var senderHeader: some View {
        HStack(spacing: 6) {
            if let profile {
                ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 24)
            }
            Text(profile?.name ?? "账号")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func messageRow(_ message: DirectChatMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 8) {
                    if let quote = message.quote, !quote.isEmpty {
                        quotedMessageBlock(quote, outgoing: true)
                    }
                    if !message.media.isEmpty {
                        mediaGallery(message.media, outgoing: true)
                    }
                    if !message.text.isEmpty {
                        Text(message.text)
                            .textSelection(.enabled)
                        if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            translationButton(for: message.text)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    AppTint.activeColor.opacity(0.28),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contextMenu {
                    messageQuoteMenu(message)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                senderHeader
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if message.status == .sending || message.status == .streaming {
                    Text("正在回复…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if message.status == .waitingApproval && message.approvals.isEmpty && message.media.isEmpty {
                    Text("等待批准后继续…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        translationButton(for: message.text)
                    }
                    copyButton(for: message)
                    saveNoteButton(for: message)
                    if session.messages.last?.id == message.id {
                        regenerateButton
                    }
                }
                if !message.media.isEmpty {
                    mediaGallery(message.media, outgoing: false)
                }
                if !message.approvals.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(message.approvals) { approval in
                            approvalCard(approval, messageID: message.id)
                        }
                    }
                }
                if message.status == .stopped {
                    Text("已停止")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if message.status == .unconfirmed {
                    Text("未确认：上次发送被中断，内容可能不完整。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    HStack(spacing: 8) {
                        Button {
                            Haptics.buttonTap()
                            session.retry(message.id)
                        } label: {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(session.isSending)
                        Button {
                            Haptics.buttonTap()
                            session.fallbackToWeb()
                        } label: {
                            Label("回到网页", systemImage: "safari")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if message.status == .failed {
                    if let errorMessage = message.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Button {
                            Haptics.buttonTap()
                            session.retry(message.id)
                        } label: {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(session.isSending)
                        Button {
                            Haptics.buttonTap()
                            session.fallbackToWeb()
                        } label: {
                            Label("回到网页", systemImage: "safari")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flatCardBackground(cornerRadius: 18)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contextMenu {
                messageQuoteMenu(message)
            }
        }
    }

    @ViewBuilder
    private func messageQuoteMenu(_ message: DirectChatMessage) -> some View {
        let quote = DirectChatQuote(role: message.role, text: message.text)
        Button {
            Haptics.buttonTap()
            quotedMessage = quote
            isComposerFocused = true
        } label: {
            Label("引用", systemImage: "arrowshape.turn.up.left")
        }
        .disabled(quote.isEmpty)
    }

    private func quotedMessageBlock(_ quote: DirectChatQuote, outgoing: Bool) -> some View {
        VStack(alignment: outgoing ? .trailing : .leading, spacing: 2) {
            Text("引用 \(quote.senderTitle)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(quote.text)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(outgoing ? .trailing : .leading)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            Color.white.opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("引用 \(quote.senderTitle)：\(quote.text)")
    }

    private var cueAgentMenu: some View {
        let agents = profile?.cueAgents ?? []
        let active = profile?.activeCueAgent
        let official = agents.filter { !$0.isCustom }
        let custom = agents.filter { $0.isCustom }
        return Menu {
            if session.isSyncingCueAgents {
                Text("正在同步 Agent 列表…")
            }
            if !official.isEmpty {
                Section("官方 Agent") {
                    ForEach(official) { agent in
                        Button {
                            Haptics.buttonTap()
                            session.selectCueAgent(agent.agentUID)
                        } label: {
                            if active?.agentUID == agent.agentUID {
                                Label(agent.name, systemImage: "checkmark")
                            } else {
                                Text(agent.name)
                            }
                        }
                        .disabled(session.isSending)
                    }
                }
            }
            if !custom.isEmpty {
                Section("自定义角色") {
                    ForEach(custom) { agent in
                        Button {
                            Haptics.buttonTap()
                            session.selectCueAgent(agent.agentUID)
                        } label: {
                            if active?.agentUID == agent.agentUID {
                                Label(agent.name, systemImage: "checkmark")
                            } else {
                                Text(agent.name)
                            }
                        }
                        .disabled(session.isSending)
                    }
                }
            }
            Divider()
            Button {
                Haptics.buttonTap()
                session.syncCueAgents()
            } label: {
                Label("同步 Agent 列表", systemImage: "arrow.clockwise")
            }
            .disabled(session.isSyncingCueAgents || session.isSending)
            Button {
                Haptics.buttonTap()
                cueRoleEditor = CueRoleEditor(agent: nil)
            } label: {
                Label("保存自定义角色…", systemImage: "person.badge.plus")
            }
            .disabled(session.isSending)
            if let active, active.isCustom {
                Button {
                    Haptics.buttonTap()
                    cueRoleEditor = CueRoleEditor(agent: active)
                } label: {
                    Label("编辑当前角色…", systemImage: "pencil")
                }
                .disabled(session.isSending)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "person.crop.circle")
                Text(active?.name ?? (session.isSyncingCueAgents ? "同步 Agent…" : "选择 Agent"))
                    .lineLimit(1)
            }
        }
        .accessibilityLabel("选择 Cue Agent")
    }

    private var doubaoMenu: some View {
        let conversations = session.doubaoConversations
        let windows = session.doubaoQuotaWindows
        return Menu {
            if session.isSyncingDoubao {
                Text(session.doubaoLoggedIn ? "正在同步小豆…" : "正在检查小豆登录…")
            }
            if !session.doubaoLoggedIn {
                Button {
                    Haptics.buttonTap()
                    doubaoLoginSheet = .qr
                } label: {
                    Label("App 扫码登录", systemImage: "qrcode")
                }
                .disabled(session.isSyncingDoubao)
                Button {
                    Haptics.buttonTap()
                    doubaoLoginSheet = .phone
                } label: {
                    Label("手机号验证码登录", systemImage: "phone")
                }
                .disabled(session.isSyncingDoubao)
                if let message = session.doubaoMessage, !message.isEmpty {
                    Text(message)
                }
            } else {
                Section("最近会话") {
                    if conversations.isEmpty {
                        Text("还没有最近会话")
                    } else {
                        ForEach(conversations) { conversation in
                            Button {
                                Haptics.buttonTap()
                                session.selectDoubaoConversation(conversation.conversationID)
                            } label: {
                                if session.activeDoubaoConversationID == conversation.conversationID {
                                    Label(conversation.displayTitle, systemImage: "checkmark")
                                } else {
                                    Text(conversation.displayTitle)
                                }
                            }
                            .disabled(session.isSending)
                        }
                    }
                }
                Section("额度窗口") {
                    if windows.isEmpty {
                        Text("尚未读取额度窗口")
                    } else {
                        ForEach(windows) { window in
                            Text(doubaoQuotaWindowLine(window))
                        }
                    }
                }
                Divider()
                Button {
                    Haptics.buttonTap()
                    session.refreshDoubao()
                } label: {
                    Label("刷新最近会话与额度", systemImage: "arrow.clockwise")
                }
                .disabled(session.isSyncingDoubao || session.isSending)
                Button {
                    Haptics.buttonTap()
                    doubaoLoginSheet = .qr
                } label: {
                    Label("扫码重新登录", systemImage: "qrcode")
                }
                .disabled(session.isSending)
                Button {
                    Haptics.buttonTap()
                    doubaoLoginSheet = .phone
                } label: {
                    Label("手机号重新登录", systemImage: "phone")
                }
                .disabled(session.isSending)
                if let message = session.doubaoMessage, !message.isEmpty {
                    Text(message)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: session.doubaoLoggedIn
                    ? "checkmark.seal"
                    : "person.crop.circle.badge.questionmark")
                Text(doubaoMenuLabel)
                    .lineLimit(1)
            }
        }
        .accessibilityLabel("小豆登录与最近会话")
    }

    private var doubaoMenuLabel: String {
        if session.isSyncingDoubao {
            return session.doubaoLoggedIn ? "同步小豆…" : "小豆…"
        }
        if !session.doubaoLoggedIn { return "登录小豆" }
        if let active = session.doubaoConversations.first(where: {
            $0.conversationID == session.activeDoubaoConversationID
        }) {
            return active.displayTitle
        }
        return "小豆"
    }

    private func doubaoQuotaWindowLine(_ window: DoubaoQuotaWindow) -> String {
        let status: String
        if window.hasExpired {
            status = "额度窗口已到期，等待刷新"
        } else if window.isExhausted {
            status = "已用尽（已使用 100%）"
        } else {
            status = "已使用 \(Int(window.clampedUsedPercent.rounded()))%"
        }
        if let reset = DoubaoProtocol.resetText(for: window) {
            return "\(window.label) · \(status) · \(reset)"
        }
        return "\(window.label) · \(status)"
    }

    private var dotAccountMenu: some View {
        let profileInfo = session.dotProfile
        let rooms = session.dotRooms
        let windows = session.dotQuotaWindows
        return Menu {
            if session.isSyncingDot {
                Text(session.dotLoggedIn ? "正在同步 Dot…" : "正在等待 Dot 登录…")
            }
            if !session.dotLoggedIn {
                Button {
                    Haptics.buttonTap()
                    session.loginDot()
                } label: {
                    Label("用系统浏览器登录", systemImage: "safari")
                }
                .disabled(session.isSyncingDot)
                if let message = session.dotMessage, !message.isEmpty {
                    Text(message)
                }
            } else {
                Section("Dot 资料") {
                    if let profileInfo {
                        if let name = profileInfo.name, !name.isEmpty {
                            Text(name)
                        }
                        if let email = profileInfo.email, !email.isEmpty {
                            Text(email)
                        }
                        if let plan = profileInfo.plan, !plan.isEmpty {
                            Text("套餐：\(plan)")
                        }
                        if profileInfo.name == nil
                            && profileInfo.email == nil
                            && profileInfo.plan == nil {
                            Text("已登录")
                        }
                    } else {
                        Text("尚未读取资料")
                    }
                }
                Section("额度窗口") {
                    if windows.isEmpty {
                        Text("尚未读取额度窗口")
                    } else {
                        ForEach(windows) { window in
                            Text(dotQuotaWindowLine(window))
                        }
                    }
                }
                Section("房间") {
                    if rooms.isEmpty {
                        Text("还没有房间")
                    } else {
                        ForEach(rooms) { room in
                            Button {
                                Haptics.buttonTap()
                                session.selectDotRoom(room.roomID)
                            } label: {
                                if session.activeDotRoomID == room.roomID {
                                    Label(room.displayTitle, systemImage: "checkmark")
                                } else {
                                    Text(room.displayTitle)
                                }
                            }
                            .disabled(session.isSending)
                        }
                    }
                }
                Divider()
                Button {
                    Haptics.buttonTap()
                    session.refreshDot()
                } label: {
                    Label("刷新资料与房间", systemImage: "arrow.clockwise")
                }
                .disabled(session.isSyncingDot || session.isSending)
                Button(role: .destructive) {
                    Haptics.buttonTap()
                    session.logoutDot()
                } label: {
                    Label("退出 Dot 登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .disabled(session.isSending)
                if let message = session.dotMessage, !message.isEmpty {
                    Text(message)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: session.dotLoggedIn
                    ? "checkmark.seal"
                    : "person.crop.circle.badge.questionmark")
                Text(dotMenuLabel)
                    .lineLimit(1)
            }
        }
        .accessibilityLabel("Dot 账号与房间")
    }

    private var dotMenuLabel: String {
        if session.isSyncingDot {
            return session.dotLoggedIn ? "同步 Dot…" : "登录 Dot…"
        }
        if !session.dotLoggedIn { return "登录 Dot" }
        if let active = session.dotRooms.first(where: {
            $0.roomID == session.activeDotRoomID
        }) {
            return active.displayTitle
        }
        if let name = session.dotProfile?.displayName, !name.isEmpty {
            return name
        }
        return "Dot"
    }

    private func dotQuotaWindowLine(_ window: DotQuotaWindow) -> String {
        let status: String
        if window.hasExpired {
            status = "额度窗口已到期，等待刷新"
        } else if window.isExhausted {
            status = "已用尽（已使用 100%）"
        } else {
            status = "已使用 \(Int(window.clampedUsedPercent.rounded()))%"
        }
        if let reset = DotProtocol.resetText(for: window) {
            return "\(window.label) · \(status) · \(reset)"
        }
        return "\(window.label) · \(status)"
    }

    private var autoApproveMenu: some View {
        Menu {
            Toggle("自动批准", isOn: Binding(
                get: { autoApprove.isEnabled(for: profileID) },
                set: { autoApprove.setEnabled($0, for: profileID) }
            ))
            Picker("最多自动批准", selection: Binding(
                get: { autoApprove.maxRounds(for: profileID) },
                set: { autoApprove.setMaxRounds($0, for: profileID) }
            )) {
                ForEach(DirectAutoApproveSettings.roundOptions, id: \.self) { rounds in
                    Text("\(rounds) 次").tag(rounds)
                }
            }
            .disabled(!autoApprove.isEnabled(for: profileID))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: autoApprove.isEnabled(for: profileID)
                    ? "checkmark.shield.fill"
                    : "checkmark.shield")
                Text("自动批准")
            }
        }
        .accessibilityLabel("自动批准设置")
    }

    @ViewBuilder
    private func approvalCard(_ approval: DirectChatApproval, messageID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: approvalIcon(approval.state))
                    .font(.caption.weight(.semibold))
                Text(approvalTitle(approval.state))
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(approvalTint(approval.state))

            Text(approval.summary)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let hint = approval.displayHint, !hint.isEmpty {
                Text("工具：\(hint)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let scope = approval.scopeText {
                Text("始终允许范围：\(scope)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            switch approval.state {
            case .waiting:
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8)
                    ],
                    spacing: 8
                ) {
                    ForEach(approval.options) { decision in
                        Button {
                            Haptics.buttonTap()
                            session.respondToApproval(
                                messageID: messageID,
                                approvalID: approval.approvalID,
                                decision: decision
                            )
                        } label: {
                            Text(decision.label)
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(decision.isDestructive ? .red : AppTint.activeColor)
                    }
                }
                Text("等待批准后继续；处理不了时会回到网页会话。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .submitting:
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.7)
                    Text("正在把决定发回…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            case .autoApproved, .resolved, .cancelled:
                EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(approvalTint(approval.state).opacity(0.22), lineWidth: 1)
        )
    }

    private func approvalTitle(_ state: DirectChatApprovalState) -> String {
        switch state {
        case .waiting:
            return "需要批准"
        case .submitting:
            return "正在提交选择"
        case .autoApproved(let decision, let round):
            return "已自动允许 · \(decision.label)（第 \(round) 次）"
        case .resolved(let decision):
            return decision.resolvedLabel
        case .cancelled:
            return "已停止等待"
        }
    }

    private func approvalIcon(_ state: DirectChatApprovalState) -> String {
        switch state {
        case .waiting, .submitting:
            return "checkmark.shield"
        case .autoApproved:
            return "checkmark.shield.fill"
        case .resolved(let decision):
            return decision.isDestructive ? "xmark.shield.fill" : "checkmark.shield.fill"
        case .cancelled:
            return "shield.slash"
        }
    }

    private func approvalTint(_ state: DirectChatApprovalState) -> Color {
        switch state {
        case .waiting, .submitting:
            return .orange
        case .autoApproved:
            return AppTint.activeColor
        case .resolved(let decision):
            return decision.isDestructive ? .red : AppTint.activeColor
        case .cancelled:
            return Color.secondary
        }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if !pendingAttachments.isEmpty {
                pendingAttachmentsBar
            }
            if let quote = activeQuote {
                quoteBar(quote)
            }
            HStack(alignment: .bottom, spacing: 8) {
                attachmentMenu
                TextField("发消息…", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                    .focused($isComposerFocused)
                    .disabled(session.isSending)
                Button {
                    Haptics.buttonTap()
                    if session.isSending {
                        session.stop()
                    } else {
                        let text = draft
                        let attachments = pendingAttachments
                        let quote = activeQuote
                        draft = ""
                        pendingAttachments = []
                        pendingAttachmentExtractions = [:]
                        quotedMessage = nil
                        session.send(text, attachments: attachments, quote: quote)
                    }
                } label: {
                    Image(systemName: session.isSending ? "stop.circle.fill" : "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(canSend ? AppTint.activeColor : Color.secondary)
                }
                .accessibilityLabel(session.isSending ? "停止" : "发送")
                .disabled(
                    !session.isSending
                        && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && pendingAttachments.isEmpty
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.ultraThinMaterial)
    }

    private func quoteBar(_ quote: DirectChatQuote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "quote.opening")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("引用 \(quote.senderTitle)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(quote.text)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Button {
                Haptics.buttonTap()
                quotedMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消引用")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Color.white.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var attachmentMenu: some View {
        Menu {
            Button {
                Haptics.buttonTap()
                isShowingPhotosPicker = true
            } label: {
                Label("选择图片", systemImage: "photo.on.rectangle")
            }
            Button {
                Haptics.buttonTap()
                isShowingFileImporter = true
            } label: {
                Label("选择文件", systemImage: "folder")
            }
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 27))
                .foregroundStyle(
                    session.isSending
                        || pendingAttachments.count >= MuseMediaLimits.maxCount
                        || profile?.isCueSite == true
                        || profile?.isDotSite == true
                        || profile?.isDoubaoSite == true
                        ? Color.secondary
                        : AppTint.activeColor
                )
        }
        .disabled(
            session.isSending
                || pendingAttachments.count >= MuseMediaLimits.maxCount
                || profile?.isCueSite == true
                || profile?.isDotSite == true
                || profile?.isDoubaoSite == true
        )
        .accessibilityLabel("添加图片或文件")
    }

    private var pendingAttachmentsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingAttachments) { media in
                    pendingAttachmentChip(media)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 2)
        }
    }

    private func pendingAttachmentChip(_ media: MuseChatMediaItem) -> some View {
        HStack(spacing: 6) {
            if media.kind == .image,
               let url = media.localURL,
               let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                Image(systemName: media.kind == .image ? "photo" : "doc.fill")
                    .font(.body)
                    .foregroundStyle(AppTint.activeColor)
                    .frame(width: 34, height: 34)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(media.filename)
                    .font(.caption)
                    .lineLimit(1)
                    .frame(maxWidth: 110, alignment: .leading)
                if case .extracted(let text)? = pendingAttachmentExtractions[media.id] {
                    Text("已提取 \(text.count) 字")
                        .font(.caption2)
                        .foregroundStyle(.green)
                } else if case .noText? = pendingAttachmentExtractions[media.id] {
                    Text("未能提取文字 · 改发原文件")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                } else if let size = media.sizeBytes {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if media.kind == .image {
                Button {
                    saveImageToAlbum(media)
                } label: {
                    Image(systemName: "photo.badge.plus")
                        .foregroundStyle(AppTint.activeColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("存到相册")
            }
            Button {
                Haptics.buttonTap()
                pendingAttachments.removeAll { $0.id == media.id }
                pendingAttachmentExtractions.removeValue(forKey: media.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("去掉附件")
        }
        .padding(6)
        .background(
            Color.white.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) {
        let remaining = max(0, MuseMediaLimits.maxCount - pendingAttachments.count)
        pickedPhotos = []
        guard remaining > 0 else {
            isShowingAttachmentLimitAlert = true
            return
        }
        let chosen = Array(items.prefix(remaining))
        let dropped = items.count > chosen.count
        Task { @MainActor in
            for item in chosen {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      !data.isEmpty else { continue }
                let type = item.supportedContentTypes.first
                let mime = type?.preferredMIMEType
                    ?? MuseMediaCollector.detectMimeFromMagic(data)
                    ?? "image/jpeg"
                let ext = type?.preferredFilenameExtension
                    ?? MuseMediaCollector.preferredExtension(forMime: mime)
                    ?? "jpg"
                let filename = "photo-\(UUID().uuidString.prefix(6).lowercased()).\(ext)"
                guard let local = MuseMediaFileStore.writeTemporary(
                    data: data,
                    filename: filename,
                    mimeType: mime
                ) else { continue }
                guard pendingAttachments.count < MuseMediaLimits.maxCount else { break }
                pendingAttachments.append(
                    MuseChatMediaItem(
                        kind: .image,
                        filename: filename,
                        mimeType: mime,
                        sizeBytes: data.count,
                        localURL: local,
                        direction: .outgoing,
                        state: .ready
                    )
                )
            }
            if dropped {
                isShowingAttachmentLimitAlert = true
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let remaining = max(0, MuseMediaLimits.maxCount - pendingAttachments.count)
        guard remaining > 0 else {
            isShowingAttachmentLimitAlert = true
            return
        }
        let chosen = Array(urls.prefix(remaining))
        let dropped = urls.count > chosen.count
        for url in chosen {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                continue
            }
            let filename = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
            let mime = MuseMediaCollector.inferMimeFromExtension(filename)
                ?? "application/octet-stream"
            let originalSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            guard let local = MuseMediaFileStore.copyTemporary(
                from: url,
                filename: filename,
                mimeType: mime
            ) else { continue }
            guard pendingAttachments.count < MuseMediaLimits.maxCount else { break }
            let kind = MuseMediaCollector.classifyKind(path: filename, mime: mime, name: filename)
            let item = MuseChatMediaItem(
                kind: kind,
                filename: filename,
                mimeType: mime,
                sizeBytes: MuseMediaFileStore.size(of: local) ?? originalSize,
                localURL: local,
                direction: .outgoing,
                state: .ready
            )
            pendingAttachments.append(item)
            if let data = try? Data(contentsOf: local, options: .mappedIfSafe) {
                let outcome = AttachmentTextExtractor.extract(
                    data: data,
                    filename: filename,
                    mimeType: mime
                )
                if outcome != .notSupported {
                    pendingAttachmentExtractions[item.id] = outcome
                    if case .noText = outcome {
                        extractionAlertFilename = filename
                        isShowingExtractionAlert = true
                    }
                }
            }
        }
        if dropped {
            isShowingAttachmentLimitAlert = true
        }
    }

    @ViewBuilder
    private func mediaGallery(_ media: [MuseChatMediaItem], outgoing: Bool) -> some View {
        let images = media.filter { $0.kind == .image }
        let files = media.filter { $0.kind != .image }
        VStack(alignment: outgoing ? .trailing : .leading, spacing: 8) {
            if !images.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 100), spacing: 6)],
                    spacing: 6
                ) {
                    ForEach(images) { item in
                        mediaImageTile(item)
                    }
                }
                .frame(maxWidth: 212, alignment: outgoing ? .trailing : .leading)
            }
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(files) { item in
                        mediaFileRow(item, outgoing: outgoing)
                    }
                }
                .frame(maxWidth: 260, alignment: outgoing ? .trailing : .leading)
            }
        }
    }

    private func mediaImageTile(_ media: MuseChatMediaItem) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                Haptics.buttonTap()
                openMedia(media)
            } label: {
                ChatMediaThumbnail(media: media)
            }
            .buttonStyle(.plain)

            VStack(spacing: 4) {
                Button {
                    saveImageToAlbum(media)
                } label: {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(5)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("存到相册")
                .padding(4)

                if let saveURL = media.localURL ?? media.remoteURL {
                    Button {
                        Haptics.buttonTap()
                        mediaSheet = .share(saveURL)
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(5)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("保存到文件")
                    .padding(4)
                }
            }
            .padding(.top, 0)

            if case .uploading = media.state {
                ProgressView()
                    .scaleEffect(0.7)
                    .frame(width: 100, height: 100)
                    .background(Color.black.opacity(0.28))
            }
        }
        .frame(width: 100, height: 100)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if case .failed(let message) = media.state {
                Text(message)
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.red.opacity(0.88), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(4)
            }
        }
    }

    private func mediaFileRow(_ media: MuseChatMediaItem, outgoing: Bool) -> some View {
        ZStack(alignment: .trailing) {
            Button {
                Haptics.buttonTap()
                openMedia(media)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: media.kind == .image ? "photo" : "doc.fill")
                        .font(.title3)
                        .foregroundStyle(outgoing ? Color.white.opacity(0.9) : AppTint.activeColor)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(media.filename)
                            .font(.caption.weight(.semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        fileSubtitle(media)
                    }
                    Spacer(minLength: 26)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    outgoing ? Color.white.opacity(0.16) : Color.white.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            if let saveURL = media.localURL ?? media.remoteURL {
                Button {
                    Haptics.buttonTap()
                    mediaSheet = .share(saveURL)
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.footnote.weight(.semibold))
                        .padding(8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("保存到文件")
            }
        }
        .frame(maxWidth: 260, alignment: outgoing ? .trailing : .leading)
    }

    @ViewBuilder
    private func fileSubtitle(_ media: MuseChatMediaItem) -> some View {
        HStack(spacing: 6) {
            if let size = media.sizeBytes {
                Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            switch media.state {
            case .uploading:
                Text("上传中…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text("未上传：\(message)")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            default:
                EmptyView()
            }
        }
    }

    private func openMedia(_ media: MuseChatMediaItem) {
        if let localURL = media.localURL {
            mediaSheet = .preview(localURL)
        } else if let remoteURL = media.remoteURL {
            mediaSheet = .share(remoteURL)
        }
    }

    /// 把一张图片附件存到系统相册，只写照片 App，不改附件、消息或账号资料。
    private func saveImageToAlbum(_ media: MuseChatMediaItem) {
        Haptics.buttonTap()
        guard media.kind == .image,
              let url = media.localURL ?? media.remoteURL else {
            showNotice("没有可保存的图片")
            return
        }
        Task { @MainActor in
            let data = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: url)
            }.value
            guard let data else {
                showNotice("图片读取失败")
                return
            }
            let saved = await AttachmentImageSaver.saveToPhotos(data: data)
            showNotice(saved ? "已存到相册" : "保存到相册失败，请检查相册权限")
        }
    }
}

private struct CueRoleEditor: Identifiable {
    let id = UUID()
    let agent: CueAgentProfile?
}

private struct CueCustomRoleSheet: View {
    let session: DirectChatSession
    let existing: CueAgentProfile?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var sessionUID: String
    @State private var rolePrompt: String
    @State private var errorMessage: String?

    init(session: DirectChatSession, existing: CueAgentProfile?) {
        self.session = session
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _sessionUID = State(initialValue: existing?.sessionUID ?? "")
        _rolePrompt = State(initialValue: existing?.rolePrompt ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("角色") {
                    TextField("名称", text: $name)
                    TextField("会话 UID（可留空）", text: $sessionUID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("角色设定") {
                    TextEditor(text: $rolePrompt)
                        .frame(minHeight: 140)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(existing == nil ? "保存自定义角色" : "编辑自定义角色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let message = session.saveCueCustomRole(
                            roleID: existing?.agentUID,
                            name: name,
                            sessionUID: sessionUID,
                            rolePrompt: rolePrompt
                        ) {
                            errorMessage = message
                        } else {
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

private struct DirectChatMarkdownDocument: FileDocument {
    static let markdownType: UTType = UTType(filenameExtension: "md") ?? .plainText
    static var readableContentTypes: [UTType] { [markdownType] }

    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        let data = configuration.file.regularFileContents ?? Data()
        text = String(data: data, encoding: .utf8) ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private enum DirectMediaSheet: Identifiable {
    case preview(URL)
    case share(URL)

    var id: String {
        switch self {
        case .preview(let url):
            return "preview-\(url.absoluteString)"
        case .share(let url):
            return "share-\(url.absoluteString)"
        }
    }
}

private struct DirectMediaQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(
            _ controller: QLPreviewController,
            previewItemAt index: Int
        ) -> QLPreviewItem {
            url as NSURL
        }
    }
}

private struct ChatMediaThumbnail: View {
    let media: MuseChatMediaItem
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let remoteURL = media.remoteURL {
                AsyncImage(url: remoteURL) { phase in
                    switch phase {
                    case .success(let loaded):
                        loaded
                            .resizable()
                            .scaledToFill()
                    case .failure:
                        placeholder
                    default:
                        ProgressView()
                            .scaleEffect(0.7)
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: 100, height: 100)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: media.localURL) {
            guard let url = media.localURL else { return }
            if let loaded = UIImage(contentsOfFile: url.path) {
                image = loaded
            }
        }
    }

    private var placeholder: some View {
        Image(systemName: "photo")
            .font(.title3)
            .foregroundStyle(.secondary)
    }
}
