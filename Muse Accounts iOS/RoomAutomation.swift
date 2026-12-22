import Foundation
import UserNotifications

/// 群聊的自动化：卡住的任务提醒、免打扰时段、每日汇报。
///
/// 汇报在 App 里生成，提醒也只在本机发；App 被系统关掉后不会有任何提醒。
/// 想请内置大脑来写汇报时，用它已填好的地址、模型与 key 调一次，失败就用本机整理的版本。
@MainActor
final class RoomAutomation: ObservableObject {
    static let shared = RoomAutomation()

    private static let settingsKey = "muse.room.automation.v1"
    private static let noticeKey = "muse.room.automation-notices.v1"
    /// 同一张卡住的任务至少隔这么久再提醒一次。
    private static let stuckRepeatInterval: TimeInterval = 3 * 60 * 60

    @Published private(set) var settings: RoomAutomationSettings
    @Published private(set) var lastReport: String = ""
    @Published private(set) var lastReportAt: Date?
    @Published private(set) var isGeneratingReport = false
    @Published private(set) var lastError: String?

    private var timer: Timer?
    private var didStart = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(RoomAutomationSettings.self, from: data) {
            settings = decoded
        } else {
            settings = RoomAutomationSettings()
        }
        lastReportAt = settings.lastReportAt
    }

    func update(_ newSettings: RoomAutomationSettings) {
        var merged = newSettings
        // 定时汇报刚跑过时，设置页手里的还是旧副本；别把时间写回去，否则同一天会再报一次。
        if let current = settings.lastReportAt,
           (merged.lastReportAt ?? .distantPast) < current {
            merged.lastReportAt = current
        }
        settings = merged
        persistSettings()
    }

    /// 改一项设置并保存。
    func mutate(_ body: (inout RoomAutomationSettings) -> Void) {
        var updated = settings
        body(&updated)
        settings = updated
        persistSettings()
    }

    private func persistSettings() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }

    // MARK: - 定时检查

    /// App 启动时调一次；之后每分钟看一遍有没有要提醒或要生成汇报的。
    func start() {
        guard !didStart else { return }
        didStart = true
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        tick()
    }

    /// 回到前台时先补一次检查。
    func checkNow() {
        tick()
    }

    private func tick(now: Date = Date()) {
        guard settings.stuckReminderEnabled || settings.dailyReportEnabled else { return }
        guard !settings.isQuiet(at: now) else { return }
        if settings.stuckReminderEnabled {
            notifyStuckTasks(now: now)
        }
        if settings.dailyReportEnabled, shouldGenerateDailyReport(now: now) {
            Task { await generateReportAndNotify(scheduled: true, now: now) }
        }
    }

    private func shouldGenerateDailyReport(now: Date) -> Bool {
        let calendar = Calendar.current
        let minute = calendar.component(.hour, from: now) * 60
            + calendar.component(.minute, from: now)
        guard minute >= settings.dailyReportMinute else { return false }
        guard let last = settings.lastReportAt else { return true }
        return !calendar.isDate(last, inSameDayAs: now)
    }

    /// 卡住的任务提醒：同一条任务三小时内只提醒一次。
    private func notifyStuckTasks(now: Date) {
        let stuck = RoomTaskStore.shared.stuckTasks(after: settings.stuckAfterMinutes, now: now)
        guard !stuck.isEmpty else { return }
        var table = noticeTable()
        let changed = stuck.filter { task in
            guard let last = table[task.id.uuidString] else { return true }
            return now.timeIntervalSince(last) > Self.stuckRepeatInterval
        }
        guard !changed.isEmpty else { return }
        for task in changed {
            table[task.id.uuidString] = now
        }
        // 顺手丢掉一周前的旧的提醒记录，别让它一直变长。
        table = table.filter { now.timeIntervalSince($0.value) < 7 * 24 * 60 * 60 }
        let stored = table.mapValues { $0.timeIntervalSince1970 }
        UserDefaults.standard.set(stored, forKey: Self.noticeKey)

        let first = changed[0]
        let who = first.ownerName.isEmpty ? "" : "（\(first.ownerName)）"
        let body = changed.count == 1
            ? "「\(first.title)」\(who) 卡住了，去看一眼。"
            : "\(changed.count) 张任务卡卡住了，先看「\(first.title)」。"
        post(title: "群聊里有任务卡住了", body: body, identifier: "room-stuck")
    }

    private func noticeTable() -> [String: Date] {
        guard let raw = UserDefaults.standard.dictionary(forKey: Self.noticeKey) else { return [:] }
        var table: [String: Date] = [:]
        for (key, value) in raw {
            if let timestamp = value as? Double {
                table[key] = Date(timeIntervalSince1970: timestamp)
            }
        }
        return table
    }

    // MARK: - 每日汇报

    /// 生成一份汇报；`scheduled` 为真时表示是定时那一份，只在成功后才记下时间。
    @discardableResult
    func generateReport(markAsSent: Bool = false) async -> String {
        isGeneratingReport = true
        defer { isGeneratingReport = false }
        let summary = localReport()
        var text = summary
        if settings.useBrain {
            if let brainText = await brainReport(basedOn: summary) {
                text = brainText
            } else {
                lastError = "内置大脑没写成这份汇报，改用本机整理的版本。"
            }
        }
        lastReport = text
        if markAsSent {
            let now = Date()
            lastReportAt = now
            mutate { $0.lastReportAt = now }
        }
        return text
    }

    private func generateReportAndNotify(scheduled: Bool, now: Date) async {
        let text = await generateReport(markAsSent: scheduled)
        guard scheduled else { return }
        post(
            title: "AI 群聊日报",
            body: String(text.replacingOccurrences(of: "\n", with: " ").prefix(180)),
            identifier: "room-daily-report"
        )
        _ = now
    }

    /// 本机整理的汇报：任务卡状态 + 最近几条群聊。
    func localReport(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "M月d日"

        let tasks = RoomTaskStore.shared.tasks
        let todo = tasks.filter { $0.status == .todo }
        let doing = tasks.filter { $0.status == .doing }
        let done = tasks.filter { $0.status == .done }
        let stuck = tasks.filter { $0.isStuck(now: now, after: settings.stuckAfterMinutes) }
        let doneToday = done.filter { Calendar.current.isDateInToday($0.updatedAt) }

        var lines: [String] = []
        lines.append("# AI 群聊日报 · \(dayFormatter.string(from: now))")
        lines.append("_\(formatter.string(from: now)) 在 App 内生成_")
        lines.append("")
        lines.append("## 任务卡")
        if tasks.isEmpty {
            lines.append("还没有任务卡。")
        } else {
            lines.append("共 \(tasks.count) 张：待办 \(todo.count) · 进行中 \(doing.count) · 已完成 \(done.count) · 卡住 \(stuck.count)")
            if !stuck.isEmpty {
                lines.append("")
                lines.append("卡住的：")
                for task in stuck {
                    lines.append("- \(task.title)\(ownerSuffix(task))（\(stuckDuration(task, now: now))）")
                }
            }
            if !doing.isEmpty {
                lines.append("")
                lines.append("进行中：")
                for task in doing where !stuck.contains(where: { $0.id == task.id }) {
                    lines.append("- \(task.title)\(ownerSuffix(task))")
                }
            }
            if !doneToday.isEmpty {
                lines.append("")
                lines.append("今天完成的：")
                for task in doneToday.sorted(by: { $0.updatedAt > $1.updatedAt }) {
                    lines.append("- \(task.title)\(ownerSuffix(task))（\(timeString(task.updatedAt))）")
                }
            }
            if !todo.isEmpty {
                lines.append("")
                lines.append("待办：")
                for task in todo {
                    lines.append("- \(task.title)\(ownerSuffix(task))")
                }
            }
        }

        let summaries = ChatHistoryDatabase.shared.roomThreadSummaries(limit: 5)
        lines.append("")
        lines.append("## 最近的群聊")
        if summaries.isEmpty {
            lines.append("还没有保存过的群聊。")
        } else {
            for summary in summaries {
                let updated = AppTimeFormat.relativeFullChinese.localizedString(
                    for: summary.updatedAt,
                    relativeTo: now
                )
                lines.append("- \(summary.displayTitle)：\(summary.turnCount) 条发言 · \(updated)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func ownerSuffix(_ task: RoomTask) -> String {
        task.ownerName.isEmpty ? "" : "（\(task.ownerName)）"
    }

    private func stuckDuration(_ task: RoomTask, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(task.updatedAt))
        if seconds >= 3600 {
            return "卡了 \(Int(seconds / 3600)) 小时"
        }
        return "卡了 \(max(1, Int(seconds / 60))) 分钟"
    }

    private func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// 请内置大脑按本机整理的要点重写一段汇报；没有 key 或调用失败时返回 nil。
    private func brainReport(basedOn summary: String) async -> String? {
        guard let key = BrainClient.apiKey, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let brain = RoomExternalAI(
            name: "内置大脑",
            baseURL: BrainClient.baseURL,
            model: BrainClient.model,
            supportsVision: false
        )
        let prompt = """
        下面是我今天在 AI 群聊里整理出来的原始记录。请把它写成一份简短的中文日报：
        先一句话说进展，再分别列出「卡住的」「进行中」「今天完成的」，没有的就跳过。
        只根据这些记录写，不要编造新的事实，不要用 Markdown 标题，控制在 200 字以内。

        \(summary)
        """
        do {
            let reply = try await RoomAIClient.reply(
                member: brain,
                prompt: prompt,
                images: [],
                key: key
            )
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            return nil
        }
    }

    // MARK: - 本地通知

    private func post(title: String, body: String, identifier: String) {
        Task {
            _ = await LocalNotices.shared.requestAuthorization()
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = "room-automation"
            let request = UNNotificationRequest(
                identifier: "\(identifier)-\(Int(Date().timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
}
