import BackgroundTasks
import Foundation
import UIKit

/// 后台刷新任务的标识，需要和 Info.plist 里的 BGTaskSchedulerPermittedIdentifiers 保持一致。
let directRefreshTaskIdentifier = "com.lunbatic.MuseTurbo.refresh"

/// 一次直连账号刷新读到的内容：最新回复（空表示还没有回复）、未登录或失败。
enum DirectReplyOutcome {
    case success(String)
    case needsAuth(String)
    case unavailable(String)
}

/// 每个直连账号最近一次刷新的结果，只保存在本机，不写进账号资料或备份。
struct DirectRefreshRecord: Codable, Equatable {
    var lastAttemptAt: Date?
    var lastSuccessAt: Date?
    var lastFailureAt: Date?
    var lastFailureMessage: String?
    var needsAuth: Bool

    var hasFailure: Bool {
        guard let failedAt = lastFailureAt else { return false }
        guard let succeededAt = lastSuccessAt else { return true }
        return failedAt > succeededAt
    }
}

/// 直连账号刷新时只读一次最新回复与额度；不用账号自己的登录状态之外的东西，
/// 不发消息，也不改动账号资料。
@MainActor
enum DirectRefreshProtocol {
    static func isDirectSite(_ profile: MuseProfile) -> Bool {
        profile.isMuseSite || profile.isHarkSite || profile.isCueSite
            || profile.isDotSite || profile.isDoubaoSite
    }

    static func latestReply(for profile: MuseProfile) async -> DirectReplyOutcome {
        if profile.isHarkSite {
            return await HarkChatClient(profileID: profile.id).fetchLatestAssistantReply()
        }
        if profile.isCueSite {
            return await cueLatestReply(for: profile)
        }
        if profile.isDotSite {
            return await dotLatestReply(for: profile)
        }
        if profile.isDoubaoSite {
            return await doubaoLatestReply(for: profile)
        }
        if profile.isMuseSite {
            return await MuseChatClient(profileID: profile.id).fetchLatestAssistantReply()
        }
        return .unavailable("不是直连账号")
    }

    static func quota(for profile: MuseProfile) async -> MuseQuotaOutcome {
        if profile.isDoubaoSite {
            return await DoubaoQuotaProtocol.fetch(profileID: profile.id)
        }
        if profile.isDotSite {
            return await DotQuotaProtocol.fetch(profileID: profile.id)
        }
        if profile.isCueSite {
            return await CueQuotaProtocol.fetch(profileID: profile.id)
        }
        if profile.isHarkSite {
            return await HarkQuotaProtocol.fetch(profileID: profile.id)
        }
        if profile.isMuseSite {
            return await MuseQuotaProtocol.fetch(profileID: profile.id)
        }
        return .fallback
    }

    // MARK: - 各家的最新回复

    private static func cueLatestReply(for profile: MuseProfile) async -> DirectReplyOutcome {
        guard let agent = profile.activeCueAgent, !agent.isCustom else {
            // 自定义角色没有远端历史，不当成刷新失败。
            return .success("")
        }
        let session = agent.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !session.isEmpty else {
            return .success("")
        }
        switch await CueProtocol.fetchHistory(profileID: profile.id, sessionUID: session) {
        case .success(let messages):
            if let last = messages.last(where: { message in
                message.role == "assistant"
                    && !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                return .success(last.content)
            }
            return .success("")
        case .needsAuth(let message):
            return .needsAuth(message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    private static func dotLatestReply(for profile: MuseProfile) async -> DirectReplyOutcome {
        switch await DotProtocol.fetchRooms(profileID: profile.id) {
        case .success(let rooms):
            guard let room = rooms.first else { return .success("") }
            switch await DotProtocol.fetchRoomMessages(
                profileID: profile.id,
                roomID: room.roomID,
                limit: 20
            ) {
            case .success(let messages):
                if let last = messages.last(where: { message in
                    message.role == "assistant"
                        && !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) {
                    return .success(last.content)
                }
                return .success("")
            case .needsAuth(let message):
                return .needsAuth(message)
            case .forbidden(let message), .riskControl(let message), .unavailable(let message):
                return .unavailable(message)
            }
        case .needsAuth(let message):
            return .needsAuth(message)
        case .forbidden(let message), .riskControl(let message), .unavailable(let message):
            return .unavailable(message)
        }
    }

    private static func doubaoLatestReply(for profile: MuseProfile) async -> DirectReplyOutcome {
        switch await DoubaoProtocol.fetchRecentConversations(profileID: profile.id) {
        case .success(let conversations):
            guard let conversation = conversations.first else { return .success("") }
            switch await DoubaoProtocol.fetchConversationMessages(
                profileID: profile.id,
                conversationID: conversation.conversationID,
                limit: 20
            ) {
            case .success(let messages):
                if let last = messages.last(where: { message in
                    message.role == "assistant"
                        && !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) {
                    return .success(last.content)
                }
                return .success("")
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable(message)
            }
        case .needsAuth(let message):
            return .needsAuth(message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }
}

/// 直连账号的定时刷新：
/// App 在前台时按间隔刷新最新回复与额度，用现有通知设置提醒新回复；
/// 进入后台后只请系统在允许的后台刷新时间运行，回到 App 时补上错过的刷新；
/// 刷新失败或未登录时保留已有内容并记下账号的刷新状态。
@MainActor
final class DirectRefreshCenter: ObservableObject {
    static let shared = DirectRefreshCenter()

    /// App 在前台时两次刷新之间的间隔。
    static let foregroundInterval: TimeInterval = 120
    /// 额度最多隔这么久再问一次；比刷新一轮的两分钟短，所以每轮都会顺带读一次用量，
    /// 加上对话刚结束时补读的一次，卡片上的百分比不会落在后面。
    static let quotaInterval: TimeInterval = 60
    /// 请系统安排后台刷新时最早的时间。
    static let backgroundEarliestInterval: TimeInterval = 15 * 60
    private static let recordsKey = "muse-accounts:ios:direct-refresh:v1"
    private static let lastCycleKey = "muse-accounts:ios:direct-refresh-last:v1"

    @Published private(set) var records: [UUID: DirectRefreshRecord] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastCycleAt: Date?

    private weak var store: ProfileStore?
    private var foregroundTask: Task<Void, Never>?
    private var catchUpTask: Task<Void, Never>?
    private var lastCycle: Date?

    private init() {
        loadRecords()
        if let stored = UserDefaults.standard.object(forKey: Self.lastCycleKey) as? Date {
            lastCycle = stored
            lastCycleAt = stored
        }
    }

    func record(for profileID: UUID) -> DirectRefreshRecord? {
        records[profileID]
    }

    func hasFailure(_ profileID: UUID) -> Bool {
        records[profileID]?.hasFailure == true
    }

    /// 账号卡片上的「刷新失败」标记；未登录由「需重新登录」表示，不重复标。
    func showsFailureMark(_ profileID: UUID) -> Bool {
        guard let record = records[profileID] else { return false }
        return record.hasFailure && !record.needsAuth
    }

    func failureMessage(for profileID: UUID) -> String? {
        guard let record = records[profileID], record.hasFailure, !record.needsAuth else {
            return nil
        }
        return record.lastFailureMessage ?? "刷新失败"
    }

    // MARK: - 前台与后台的切换

    /// App 回到前台时启动定时刷新；如果已经超过间隔，马上补一次错过的刷新。
    func activate(store: ProfileStore) {
        self.store = store
        startForegroundLoop()
        let last = lastCycle ?? .distantPast
        guard Date().timeIntervalSince(last) >= Self.foregroundInterval else { return }
        catchUpTask?.cancel()
        catchUpTask = Task { @MainActor [weak self] in
            await self?.runCycle(fromBackground: false)
            self?.catchUpTask = nil
        }
    }

    /// App 离开前台时停掉定时刷新，并请系统在允许的后台刷新时间再跑。
    func deactivate() {
        foregroundTask?.cancel()
        foregroundTask = nil
        catchUpTask?.cancel()
        catchUpTask = nil
        scheduleBackgroundRefresh()
    }

    private func startForegroundLoop() {
        guard foregroundTask == nil else { return }
        foregroundTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(
                        nanoseconds: UInt64(Self.foregroundInterval * 1_000_000_000)
                    )
                } catch {
                    break
                }
                if Task.isCancelled { break }
                await self?.runCycle(fromBackground: false)
            }
        }
    }

    // MARK: - 后台刷新

    /// 系统给了一段后台刷新时间时运行：只在这里刷新，完成后请系统再安排下一次。
    func handleBackgroundTask(_ task: BGAppRefreshTask) {
        scheduleBackgroundRefresh()
        let work = Task { @MainActor [weak self] in
            let success = await self?.runCycle(fromBackground: true) ?? false
            task.setTaskCompleted(success: success)
        }
        task.expirationHandler = {
            work.cancel()
        }
    }

    func scheduleBackgroundRefresh() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: directRefreshTaskIdentifier)
        let request = BGAppRefreshTaskRequest(identifier: directRefreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.backgroundEarliestInterval)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - 一次刷新

    /// 刷新所有已经用过的直连账号；返回是否完整跑完这一轮（系统到期取消时返回 false）。
    @discardableResult
    func runCycle(fromBackground: Bool) async -> Bool {
        guard !isRefreshing else { return !Task.isCancelled }
        let activeStore = store ?? ProfileStore()
        let profiles = activeStore.profiles.filter { profile in
            DirectRefreshProtocol.isDirectSite(profile)
                && (profile.hasBeenOpened || profile.quotaText != nil
                    || profile.latestMessagePreview != nil)
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let now = Date()
        for profile in profiles {
            if Task.isCancelled { break }
            guard let current = activeStore.profile(with: profile.id) else { continue }
            await refresh(current, store: activeStore, fromBackground: fromBackground, now: now)
        }
        let finishedAt = Date()
        activeStore.flushPendingPreviewSave()
        pruneRecords(keeping: Set(activeStore.profiles.map(\.id)))
        if Task.isCancelled { return false }
        lastCycle = finishedAt
        lastCycleAt = finishedAt
        UserDefaults.standard.set(finishedAt, forKey: Self.lastCycleKey)
        return true
    }

    /// 刷新一个账号的最新回复与额度；失败或未登录时保留已有内容，只记下账号状态。
    private func refresh(
        _ profile: MuseProfile,
        store: ProfileStore,
        fromBackground: Bool,
        now: Date
    ) async {
        var record = records[profile.id] ?? DirectRefreshRecord(needsAuth: false)
        record.lastAttemptAt = now
        var failureMessage: String?
        var needsAuth = false

        switch await DirectRefreshProtocol.latestReply(for: profile) {
        case .success(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let latest = store.profile(with: profile.id) {
                let previous = latest.latestMessagePreview
                store.updateLatestMessagePreview(profile.id, text: trimmed)
                if let updated = store.profile(with: profile.id)?.latestMessagePreview,
                   updated != previous {
                    LocalNotices.shared.notify(
                        profileID: profile.id,
                        name: latest.name,
                        preview: trimmed,
                        fromBackground: fromBackground
                    )
                }
            }
        case .needsAuth(let message):
            needsAuth = true
            failureMessage = message
        case .unavailable(let message):
            failureMessage = message
        }

        if !needsAuth, quotaDue(profile, now: now) {
            switch await DirectRefreshProtocol.quota(for: profile) {
            case .success(let info):
                MuseQuotaRefresher.apply(.success(info), profileID: profile.id, store: store)
            case .needsAuth:
                needsAuth = true
                failureMessage = failureMessage ?? "登录已过期"
            case .fallback:
                break
            }
        }
        if Task.isCancelled { return }

        record.needsAuth = needsAuth
        if let failureMessage {
            record.lastFailureAt = Date()
            record.lastFailureMessage = failureMessage
            if needsAuth, let current = store.profile(with: profile.id) {
                store.setNeedsReLogin(
                    profile.id,
                    true,
                    loginPageAddress: current.loginPageAddress
                )
            }
        } else {
            record.lastSuccessAt = Date()
            record.lastFailureAt = nil
            record.lastFailureMessage = nil
            if store.profile(with: profile.id)?.needsReLogin == true {
                store.setNeedsReLogin(profile.id, false)
            }
        }
        records[profile.id] = record
        persistRecords()
    }

    private func quotaDue(_ profile: MuseProfile, now: Date) -> Bool {
        guard let updated = profile.quotaUpdatedAt else { return true }
        return now.timeIntervalSince(updated) >= Self.quotaInterval
    }

    // MARK: - 本机保存的刷新状态

    private func loadRecords() {
        guard let data = UserDefaults.standard.data(forKey: Self.recordsKey),
              let decoded = try? JSONDecoder().decode(
                [String: DirectRefreshRecord].self,
                from: data
              ) else {
            return
        }
        var loaded: [UUID: DirectRefreshRecord] = [:]
        for (key, value) in decoded {
            if let id = UUID(uuidString: key) {
                loaded[id] = value
            }
        }
        records = loaded
    }

    private func persistRecords() {
        var encoded: [String: DirectRefreshRecord] = [:]
        for (id, record) in records {
            encoded[id.uuidString] = record
        }
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        UserDefaults.standard.set(data, forKey: Self.recordsKey)
    }

    private func pruneRecords(keeping ids: Set<UUID>) {
        let removed = records.keys.filter { !ids.contains($0) }
        guard !removed.isEmpty else { return }
        for id in removed {
            records[id] = nil
        }
        persistRecords()
    }
}

/// 在 App 启动完成前向系统登记后台刷新任务。
enum DirectRefreshBackground {
    private static var didRegister = false

    static func register() {
        guard !didRegister else { return }
        didRegister = true
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: directRefreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                DirectRefreshCenter.shared.handleBackgroundTask(refreshTask)
            }
        }
    }
}
