import Foundation

/// 一键群发：把同一条提示词同时发给选中的账号，各走自己那条直连通道，
/// 一个账号一条记录，互不影响。失败只记在这一个账号上，不影响其他账号，
/// 也不改动任何账号资料或它原来的会话。
@MainActor
final class BroadcastCenter: ObservableObject {
    static let shared = BroadcastCenter()

    /// 同时进行的账号数；号多时压住并发，免得一起被平台限流。
    static let maxConcurrent = 3

    /// 一段可以反复用的提示词，保存在本机。
    struct Preset: Codable, Identifiable, Equatable {
        var id: UUID
        var text: String
    }

    enum Status: Equatable {
        case waiting
        case sending(String)
        case done(String)
        case failed(String)
    }

    struct Entry: Identifiable, Equatable {
        let id: UUID
        let name: String
        var status: Status
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var isRunning = false
    @Published private(set) var finishedCount = 0
    @Published private(set) var failureCount = 0
    @Published private(set) var presets: [Preset] = []

    private let presetsKey = "muse-accounts:ios:broadcast-presets:v1"
    private var runTask: Task<Void, Never>?

    private init() {
        loadPresets()
    }

    // MARK: - 常用提示词

    func addPreset(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !presets.contains(where: { $0.text == trimmed }) else { return }
        presets.append(Preset(id: UUID(), text: trimmed))
        savePresets()
    }

    func removePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }
        savePresets()
    }

    private func loadPresets() {
        guard let data = UserDefaults.standard.data(forKey: presetsKey),
              let decoded = try? JSONDecoder().decode([Preset].self, from: data) else {
            return
        }
        presets = decoded
    }

    private func savePresets() {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        UserDefaults.standard.set(data, forKey: presetsKey)
    }

    // MARK: - 群发

    /// 只挑真正的直连账号；没登录或从未打开过的先不打扰，交给界面提示。
    static func eligible(_ profiles: [MuseProfile]) -> [MuseProfile] {
        profiles.filter { !$0.isArchived && DirectRefreshProtocol.isDirectSite($0) }
    }

    func start(prompt: String, profiles: [MuseProfile], store: ProfileStore) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !profiles.isEmpty, !isRunning else { return false }

        entries = profiles.map { Entry(id: $0.id, name: $0.name, status: .waiting) }
        finishedCount = 0
        failureCount = 0
        isRunning = true

        runTask = Task { @MainActor in
            await self.run(prompt: trimmed, profiles: profiles, store: store)
        }
        return true
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
        for index in entries.indices {
            if case .waiting = entries[index].status {
                entries[index].status = .failed("已停止")
            } else if case .sending = entries[index].status {
                entries[index].status = .failed("已停止")
            }
        }
    }

    private func run(prompt: String, profiles: [MuseProfile], store: ProfileStore) async {
        let limit = Self.maxConcurrent
        var queue = profiles
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            while !queue.isEmpty || running > 0 {
                while running < limit, !queue.isEmpty {
                    if Task.isCancelled { break }
                    let profile = queue.removeFirst()
                    running += 1
                    group.addTask { @MainActor in
                        await self.send(to: profile, prompt: prompt, store: store)
                    }
                }
                if Task.isCancelled { break }
                if running > 0 {
                    await group.next()
                    running -= 1
                }
            }
            group.cancelAll()
        }
        isRunning = false
        runTask = nil
    }

    private func send(to profile: MuseProfile, prompt: String, store: ProfileStore) async {
        guard !Task.isCancelled else { return }
        update(profile.id) { .sending("") }
        let client = DirectChatClient(
            profileID: profile.id,
            provider: Self.provider(for: profile),
            cueAgent: profile.activeCueAgent,
            dotRoomID: nil,
            doubaoConversationID: nil
        )
        let policy = DirectAutoApproveSettings.shared.policy(for: profile.id)
        let outcome = await client.send(
            prompt: prompt,
            attachments: [],
            autoApprove: policy,
            onPartial: { [weak self] partial in
                self?.update(profile.id) { .sending(partial) }
            },
            onAutoApproved: nil,
            onAttachmentsUploaded: nil,
            onMedia: nil
        )
        guard !Task.isCancelled else { return }
        switch outcome {
        case .success(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            update(profile.id) { .done(trimmed) }
            if store.profile(with: profile.id)?.needsReLogin == true {
                store.setNeedsReLogin(profile.id, false)
            }
        case .needsAuth(let message):
            update(profile.id) { .failed(message.isEmpty ? "登录已过期" : message) }
            store.setNeedsReLogin(profile.id, true, loginPageAddress: profile.loginPageAddress)
        case .unavailable(let message):
            update(profile.id) { .failed(message.isEmpty ? "这一轮没发出去" : message) }
        case .failed(let message):
            update(profile.id) { .failed(message.isEmpty ? "发送失败" : message) }
        case .stopped:
            update(profile.id) { .failed("已停止") }
        case .awaitingApproval:
            // 群发不处理审批：需要点确认的这一步就停在这个账号，回到直连页可以接着处理。
            update(profile.id) { .failed("需要先在直连聊天里确认") }
        }
    }

    private func update(_ id: UUID, _ status: Status) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let previous = entries[index].status
        entries[index].status = status
        guard !Self.isFinished(previous) else { return }
        switch status {
        case .done:
            finishedCount += 1
        case .failed:
            finishedCount += 1
            failureCount += 1
        default:
            break
        }
    }

    private static func isFinished(_ status: Status) -> Bool {
        switch status {
        case .done, .failed: return true
        default: return false
        }
    }

    static func provider(for profile: MuseProfile) -> MuseChatProvider {
        if profile.isDoubaoSite { return .doubao }
        if profile.isDotSite { return .dot }
        if profile.isCueSite { return .cue }
        if profile.isHarkSite { return .hark }
        return .muse
    }
}
