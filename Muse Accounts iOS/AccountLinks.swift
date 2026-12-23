import Foundation
import SwiftUI

/// 关联里的两个账号：A 是建立关联时选的第一个，B 是第二个。
enum AccountLinkSide: String, Codable, CaseIterable, Identifiable {
    case a
    case b

    var id: String { rawValue }

    var opposite: AccountLinkSide {
        self == .a ? .b : .a
    }
}

/// 一条关联自己的分享规则：决定两个账号之间可以共享哪些资料，
/// 以及把回复交给对方前是否先问过用户。
struct AccountShareRules: Codable, Equatable {
    var sharesNote = false
    var sharesPreview = false
    var sharesVisitedPages = false
    var sharesQuota = false
    /// 默认先问：开启时把回复发给对方前会先弹出审批卡。
    var asksBeforeSharing = true

    /// 已开启的资料分享项数。
    var enabledCount: Int {
        var count = 0
        if sharesNote { count += 1 }
        if sharesPreview { count += 1 }
        if sharesVisitedPages { count += 1 }
        if sharesQuota { count += 1 }
        return count
    }
}

/// 关联对话里保存的一条回复。
struct AccountLinkMessage: Codable, Identifiable, Equatable {
    let id: UUID
    let from: AccountLinkSide
    let text: String
    let at: Date

    init(id: UUID = UUID(), from: AccountLinkSide, text: String, at: Date = Date()) {
        self.id = id
        self.from = from
        self.text = text
        self.at = at
    }
}

/// 共享空间里的一条条目：由哪个账号添加、是否已完成。
struct AccountLinkSpaceItem: Codable, Identifiable, Equatable {
    let id: UUID
    var text: String
    var isDone: Bool
    let addedBy: AccountLinkSide
    let createdAt: Date

    init(
        id: UUID = UUID(),
        text: String,
        isDone: Bool = false,
        addedBy: AccountLinkSide,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.isDone = isDone
        self.addedBy = addedBy
        self.createdAt = createdAt
    }
}

/// 一条关联里的共享空间，例如购物清单、行程或待办。
struct AccountLinkSpace: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var items: [AccountLinkSpaceItem]
    let createdAt: Date
    var updatedAt: Date

    var doneCount: Int {
        items.reduce(0) { $0 + ($1.isDone ? 1 : 0) }
    }
}

/// 两个账号之间的一条本地关联：分享规则、共享空间与关联对话都只属于它。
struct AccountLink: Codable, Identifiable, Equatable {
    let id: UUID
    let accountA: UUID
    let accountB: UUID
    var rules: AccountShareRules
    var isPaused: Bool
    var spaces: [AccountLinkSpace]
    var messages: [AccountLinkMessage]
    let createdAt: Date
    var updatedAt: Date
    var lastActiveAt: Date?

    func side(of profileID: UUID) -> AccountLinkSide? {
        if profileID == accountA { return .a }
        if profileID == accountB { return .b }
        return nil
    }

    func otherID(for side: AccountLinkSide) -> UUID {
        side == .a ? accountB : accountA
    }
}

/// 每条关联的本地存储：只保存在这台手机上，收进 Application Support 并受文件保护。
@MainActor
final class AccountLinkStore: ObservableObject {
    static let shared = AccountLinkStore()
    /// 每条关联最多保留的对话记录条数。
    static let maximumMessagesPerLink = 60
    /// 每条回复写入关联对话时的最长字符数，避免保存文件无限变大。
    private static let maximumStoredTextLength = 6000

    @Published private(set) var links: [AccountLink] = []

    private let storageURL: URL

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MuseAccounts", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        storageURL = support.appendingPathComponent("account-links.json")
        load()
    }

    func link(with id: UUID) -> AccountLink? {
        links.first { $0.id == id }
    }

    /// 两个账号之间现有的关联，不区分 A 与 B 的先后。
    func link(between firstID: UUID, and secondID: UUID) -> AccountLink? {
        links.first { link in
            (link.accountA == firstID && link.accountB == secondID)
                || (link.accountA == secondID && link.accountB == firstID)
        }
    }

    func links(for profileID: UUID) -> [AccountLink] {
        links.filter { $0.accountA == profileID || $0.accountB == profileID }
    }

    /// 建立一条新关联；两个账号相同或已经有关联时返回 nil。
    @discardableResult
    func createLink(
        between firstID: UUID,
        and secondID: UUID,
        rules: AccountShareRules = AccountShareRules()
    ) -> AccountLink? {
        guard firstID != secondID, link(between: firstID, and: secondID) == nil else { return nil }
        let now = Date()
        let link = AccountLink(
            id: UUID(),
            accountA: firstID,
            accountB: secondID,
            rules: rules,
            isPaused: false,
            spaces: [],
            messages: [],
            createdAt: now,
            updatedAt: now,
            lastActiveAt: nil
        )
        links.append(link)
        save()
        return link
    }

    func updateRules(_ rules: AccountShareRules, for id: UUID) {
        guard let index = index(of: id), links[index].rules != rules else { return }
        links[index].rules = rules
        links[index].updatedAt = Date()
        save()
    }

    func setPaused(_ paused: Bool, for id: UUID) {
        guard let index = index(of: id), links[index].isPaused != paused else { return }
        links[index].isPaused = paused
        links[index].updatedAt = Date()
        save()
    }

    /// 断开关联：只删除这条关联本身（连同分享规则、共享空间与对话记录）。
    func removeLink(_ id: UUID) {
        guard let index = index(of: id) else { return }
        links.remove(at: index)
        save()
    }

    func appendMessage(_ text: String, from side: AccountLinkSide, to id: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = index(of: id) else { return }
        let stored = trimmed.count > Self.maximumStoredTextLength
            ? String(trimmed.prefix(Self.maximumStoredTextLength)) + "…"
            : trimmed
        let now = Date()
        links[index].messages.append(AccountLinkMessage(from: side, text: stored, at: now))
        if links[index].messages.count > Self.maximumMessagesPerLink {
            links[index].messages.removeFirst(links[index].messages.count - Self.maximumMessagesPerLink)
        }
        links[index].updatedAt = now
        links[index].lastActiveAt = now
        save()
    }

    func clearMessages(for id: UUID) {
        guard let index = index(of: id), !links[index].messages.isEmpty else { return }
        links[index].messages.removeAll()
        links[index].updatedAt = Date()
        save()
    }

    // MARK: - 共享空间

    @discardableResult
    func addSpace(named rawTitle: String, for linkID: UUID) -> AccountLinkSpace? {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = index(of: linkID) else { return nil }
        let now = Date()
        let space = AccountLinkSpace(
            id: UUID(),
            title: title,
            items: [],
            createdAt: now,
            updatedAt: now
        )
        links[index].spaces.append(space)
        links[index].updatedAt = now
        save()
        return space
    }

    func removeSpace(_ spaceID: UUID, from linkID: UUID) {
        guard let index = index(of: linkID),
              let spaceIndex = links[index].spaces.firstIndex(where: { $0.id == spaceID }) else {
            return
        }
        links[index].spaces.remove(at: spaceIndex)
        links[index].updatedAt = Date()
        save()
    }

    @discardableResult
    func addSpaceItem(
        _ rawText: String,
        addedBy side: AccountLinkSide,
        to spaceID: UUID,
        in linkID: UUID
    ) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let linkIndex = index(of: linkID),
              let spaceIndex = links[linkIndex].spaces.firstIndex(where: { $0.id == spaceID }) else {
            return false
        }
        let now = Date()
        let item = AccountLinkSpaceItem(text: text, addedBy: side, createdAt: now)
        links[linkIndex].spaces[spaceIndex].items.append(item)
        links[linkIndex].spaces[spaceIndex].updatedAt = now
        links[linkIndex].updatedAt = now
        save()
        return true
    }

    func toggleSpaceItem(_ itemID: UUID, spaceID: UUID, linkID: UUID) {
        guard let linkIndex = index(of: linkID),
              let spaceIndex = links[linkIndex].spaces.firstIndex(where: { $0.id == spaceID }),
              let itemIndex = links[linkIndex].spaces[spaceIndex].items.firstIndex(where: { $0.id == itemID }) else {
            return
        }
        let now = Date()
        links[linkIndex].spaces[spaceIndex].items[itemIndex].isDone.toggle()
        links[linkIndex].spaces[spaceIndex].updatedAt = now
        links[linkIndex].updatedAt = now
        save()
    }

    func removeSpaceItem(_ itemID: UUID, spaceID: UUID, linkID: UUID) {
        guard let linkIndex = index(of: linkID),
              let spaceIndex = links[linkIndex].spaces.firstIndex(where: { $0.id == spaceID }) else {
            return
        }
        let before = links[linkIndex].spaces[spaceIndex].items.count
        links[linkIndex].spaces[spaceIndex].items.removeAll { $0.id == itemID }
        guard links[linkIndex].spaces[spaceIndex].items.count != before else { return }
        let now = Date()
        links[linkIndex].spaces[spaceIndex].updatedAt = now
        links[linkIndex].updatedAt = now
        save()
    }

    // MARK: - 文件

    private func index(of id: UUID) -> Int? {
        links.firstIndex { $0.id == id }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        links = (try? decoder.decode([AccountLink].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(links) else { return }
        try? data.write(
            to: storageURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }
}

/// 等待用户确认是否把一条回复发给对方时显示的审批卡。
struct AccountLinkPendingForward: Identifiable, Equatable {
    let id: UUID
    let from: AccountLinkSide
    let to: AccountLinkSide
    let text: String
}

enum AccountLinkApprovalChoice: Equatable {
    case allowOnce
    case allowAll
    case stop
}

/// 关联对话：用两个账号各自的直连通道来回传话。
/// 先让账号 A 回复话题，再把它的回复（按规则先经用户同意）交给账号 B 回答；
/// 回复都保存在这条关联的对话记录里，不改账号资料与已有会话。
@MainActor
final class AccountLinkRunner: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var speakingSide: AccountLinkSide?
    @Published private(set) var streamingText = ""
    @Published private(set) var pendingForward: AccountLinkPendingForward?
    @Published private(set) var errorMessage: String?

    private var isAutoApprovingThisRun = false
    private var activeClient: DirectChatClient?
    private var runTask: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<AccountLinkApprovalChoice, Never>?

    /// 开始一次关联对话；两个账号都必须是直连账号，且关联没有暂停。
    @discardableResult
    func start(topic: String, linkID: UUID, store: ProfileStore, links: AccountLinkStore) -> Bool {
        guard !isRunning, pendingForward == nil else { return false }
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "先写一个想聊的话题。"
            return false
        }
        guard let link = links.link(with: linkID), !link.isPaused else {
            errorMessage = "这条关联已暂停，继续后才能互相聊。"
            return false
        }
        guard let first = store.profile(with: link.accountA),
              let second = store.profile(with: link.accountB) else {
            errorMessage = "关联的一个账号已被删除。"
            return false
        }
        guard DirectRefreshProtocol.isDirectSite(first), DirectRefreshProtocol.isDirectSite(second) else {
            errorMessage = "关联对话只支持 Muse、Hark、Cue、Dot 与小豆账号。"
            return false
        }
        errorMessage = nil
        isAutoApprovingThisRun = false
        isRunning = true
        speakingSide = nil
        streamingText = ""
        pendingForward = nil
        runTask = Task { @MainActor [weak self] in
            await self?.run(topic: trimmed, linkID: linkID, store: store, links: links)
        }
        return true
    }

    /// 允许这一条回复发给对方。
    func approvePending() {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingForward = nil
        continuation.resume(returning: .allowOnce)
    }

    /// 允许这一条，并让这一场剩下的回复都直接发给对方。
    func approveAllThisRun() {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingForward = nil
        isAutoApprovingThisRun = true
        continuation.resume(returning: .allowAll)
    }

    func clearError() {
        errorMessage = nil
    }

    /// 停止这一场关联对话，同时结束正在等待的审批。
    func stop() {
        runTask?.cancel()
        runTask = nil
        activeClient?.cancel()
        activeClient = nil
        if let continuation = approvalContinuation {
            approvalContinuation = nil
            pendingForward = nil
            continuation.resume(returning: .stop)
        }
        finishRun()
    }

    private func run(topic: String, linkID: UUID, store: ProfileStore, links: AccountLinkStore) async {
        guard let link = links.link(with: linkID),
              let first = store.profile(with: link.accountA),
              let second = store.profile(with: link.accountB) else {
            errorMessage = "关联的账号已被删除。"
            finishRun()
            return
        }
        let firstPrompt = initialPrompt(topic: topic, partner: second, link: link)
        guard let firstReply = await speak(to: .a, prompt: firstPrompt, linkID: linkID, store: store) else {
            finishRun()
            return
        }
        guard !Task.isCancelled else {
            finishRun()
            return
        }
        links.appendMessage(firstReply, from: .a, to: linkID)
        let asksBeforeSharing = links.link(with: linkID)?.rules.asksBeforeSharing ?? true
        guard await approveForward(
            from: .a,
            to: .b,
            text: firstReply,
            asksBeforeSharing: asksBeforeSharing
        ) else {
            finishRun()
            return
        }
        guard !Task.isCancelled, let latestLink = links.link(with: linkID) else {
            finishRun()
            return
        }
        let secondPrompt = replyPrompt(
            topic: topic,
            partner: first,
            replyText: firstReply,
            link: latestLink
        )
        guard let secondReply = await speak(to: .b, prompt: secondPrompt, linkID: linkID, store: store) else {
            finishRun()
            return
        }
        guard !Task.isCancelled else {
            finishRun()
            return
        }
        links.appendMessage(secondReply, from: .b, to: linkID)
        finishRun()
    }

    /// 关闭「先问我」或已经选了「本场都允许」时直接放行；否则等用户点审批卡。
    private func approveForward(
        from: AccountLinkSide,
        to: AccountLinkSide,
        text: String,
        asksBeforeSharing: Bool
    ) async -> Bool {
        guard asksBeforeSharing, !isAutoApprovingThisRun, !Task.isCancelled else { return true }
        pendingForward = AccountLinkPendingForward(id: UUID(), from: from, to: to, text: text)
        let choice: AccountLinkApprovalChoice = await withCheckedContinuation { continuation in
            approvalContinuation = continuation
        }
        pendingForward = nil
        switch choice {
        case .stop:
            return false
        case .allowAll:
            isAutoApprovingThisRun = true
            return true
        case .allowOnce:
            return true
        }
    }

    private func speak(
        to side: AccountLinkSide,
        prompt: String,
        linkID: UUID,
        store: ProfileStore
    ) async -> String? {
        guard let link = AccountLinkStore.shared.link(with: linkID) else {
            errorMessage = "这条关联已经断开。"
            return nil
        }
        let profileID = side == .a ? link.accountA : link.accountB
        guard let profile = store.profile(with: profileID) else {
            errorMessage = "关联的一个账号已被删除。"
            return nil
        }
        speakingSide = side
        streamingText = ""
        let client = DirectChatClient(
            profileID: profile.id,
            provider: BroadcastCenter.provider(for: profile),
            cueAgent: profile.activeCueAgent,
            dotRoomID: nil,
            doubaoConversationID: nil
        )
        activeClient = client
        let policy = DirectAutoApproveSettings.shared.policy(for: profile.id)
        let outcome = await client.send(
            prompt: prompt,
            attachments: [],
            autoApprove: policy,
            onPartial: { [weak self] partial in
                guard let self, self.speakingSide == side else { return }
                self.streamingText = partial
            },
            onAutoApproved: nil,
            onAttachmentsUploaded: nil,
            onMedia: nil
        )
        activeClient = nil
        streamingText = ""
        guard !Task.isCancelled else { return nil }
        switch outcome {
        case .success(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                errorMessage = "「\(profile.name)」没有返回文字。"
                return nil
            }
            if store.profile(with: profile.id)?.needsReLogin == true {
                store.setNeedsReLogin(profile.id, false)
            }
            return trimmed
        case .needsAuth(let message):
            errorMessage = "「\(profile.name)」的登录已过期：\(message.isEmpty ? "需要重新登录" : message)"
            store.setNeedsReLogin(profile.id, true, loginPageAddress: profile.loginPageAddress)
            return nil
        case .unavailable(let message):
            errorMessage = "「\(profile.name)」这一轮没发出去：\(message.isEmpty ? "直连通道不可用" : message)"
            return nil
        case .failed(let message):
            errorMessage = "「\(profile.name)」回复失败：\(message.isEmpty ? "发送失败" : message)"
            return nil
        case .stopped:
            return nil
        case .awaitingApproval:
            errorMessage = "「\(profile.name)」需要先在直连对话里确认一个操作。"
            return nil
        }
    }

    private func finishRun() {
        isRunning = false
        speakingSide = nil
        streamingText = ""
        activeClient = nil
        pendingForward = nil
        runTask = nil
    }

    // MARK: - 提示词

    private func initialPrompt(topic: String, partner: MuseProfile, link: AccountLink) -> String {
        var lines: [String] = [
            "你正在通过「账号关联」和另一个账号的 AI 助手协作。",
            "对方账号：\(partner.name)（\(partner.siteHost)）",
            "用户发起的话题：\(topic)",
        ]
        let shared = sharedInfoLines(for: partner, rules: link.rules)
        if !shared.isEmpty {
            lines.append("对方账号允许共享给你的资料：")
            lines.append(contentsOf: shared)
        }
        lines.append("请你先就这个话题给出自己的看法或要转达给对方的内容，尽量具体、简洁，不要提到这条系统说明。")
        return lines.joined(separator: "\n")
    }

    private func replyPrompt(
        topic: String,
        partner: MuseProfile,
        replyText: String,
        link: AccountLink
    ) -> String {
        var lines: [String] = [
            "「\(partner.name)」通过「账号关联」想请你接着处理同一件事。",
            "最初的话题：\(topic)",
            "「\(partner.name)」的回复：\(replyText)",
        ]
        let shared = sharedInfoLines(for: partner, rules: link.rules)
        if !shared.isEmpty {
            lines.append("对方账号允许共享给你的资料：")
            lines.append(contentsOf: shared)
        }
        lines.append("请你给出自己的看法、补充或下一步，直接回答，不要复述整段。")
        return lines.joined(separator: "\n")
    }

    /// 只把这条关联允许共享的资料带进提示词；没勾选的内容不会出现。
    private func sharedInfoLines(for profile: MuseProfile, rules: AccountShareRules) -> [String] {
        var lines: [String] = []
        if rules.sharesNote {
            let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { lines.append("备注：\(note)") }
        }
        if rules.sharesQuota,
           let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !quota.isEmpty {
            lines.append("用量：\(quota)")
        }
        if rules.sharesPreview,
           !profile.isMessagePreviewHidden,
           let preview = profile.latestMessagePreview?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preview.isEmpty {
            lines.append("最近消息：\(String(preview.prefix(240)))")
        }
        if rules.sharesVisitedPages {
            let pages = VisitedPageStore.shared.pages(for: profile.id)
            if let newest = pages.first {
                lines.append("最近访问：\(pages.count) 个页面（最新：\(newest.displayTitle)）")
            }
        }
        return lines
    }
}
