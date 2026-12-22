import Foundation

/// 一张任务卡的状态。
enum RoomTaskStatus: String, Codable, CaseIterable, Identifiable {
    case todo
    case doing
    case done
    case stuck

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todo: return "待办"
        case .doing: return "进行中"
        case .done: return "已完成"
        case .stuck: return "卡住"
        }
    }

    var glyph: String {
        switch self {
        case .todo: return "circle"
        case .doing: return "circle.dotted"
        case .done: return "checkmark.circle.fill"
        case .stuck: return "exclamationmark.triangle.fill"
        }
    }
}

/// 群聊里的一张任务卡：谁在做、做到哪一步。
struct RoomTask: Identifiable, Codable, Equatable {
    let id: UUID
    /// 属于哪一条群聊；手动加的可以不属于任何群聊。
    var threadID: UUID?
    var title: String
    var ownerID: UUID?
    var ownerName: String
    var status: RoomTaskStatus
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        threadID: UUID? = nil,
        title: String,
        ownerID: UUID? = nil,
        ownerName: String = "",
        status: RoomTaskStatus = .todo,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.threadID = threadID
        self.title = title
        self.ownerID = ownerID
        self.ownerName = ownerName
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 在「进行中」停留太久也算卡住。
    func isStuck(now: Date = Date(), after minutes: Int) -> Bool {
        guard status == .doing else { return status == .stuck }
        return now.timeIntervalSince(updatedAt) > TimeInterval(max(1, minutes) * 60)
    }
}

/// 本机保存的任务卡，全部存在这台手机上。
@MainActor
final class RoomTaskStore: ObservableObject {
    static let shared = RoomTaskStore()
    private static let storageKey = "muse.room.tasks.v1"

    @Published private(set) var tasks: [RoomTask]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([RoomTask].self, from: data) {
            tasks = decoded
        } else {
            tasks = []
        }
    }

    @discardableResult
    func add(
        title: String,
        threadID: UUID?,
        ownerID: UUID?,
        ownerName: String
    ) -> RoomTask? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let task = RoomTask(
            threadID: threadID,
            title: trimmed,
            ownerID: ownerID,
            ownerName: ownerName
        )
        tasks.append(task)
        persist()
        return task
    }

    func setStatus(_ status: RoomTaskStatus, for id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        guard tasks[index].status != status else { return }
        tasks[index].status = status
        tasks[index].updatedAt = Date()
        persist()
    }

    func update(_ task: RoomTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        var updated = task
        updated.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.title.isEmpty else { return }
        updated.updatedAt = Date()
        guard updated != tasks[index] else { return }
        tasks[index] = updated
        persist()
    }

    func delete(id: UUID) {
        tasks.removeAll { $0.id == id }
        persist()
    }

    func tasks(threadID: UUID?) -> [RoomTask] {
        guard let threadID else { return tasks }
        // 不属于任何群聊的任务卡在哪条群聊里都能看到，免得加了以后藏起来。
        return tasks.filter { $0.threadID == threadID || $0.threadID == nil }
    }

    func count(_ status: RoomTaskStatus, threadID: UUID?) -> Int {
        tasks(threadID: threadID).filter { $0.status == status }.count
    }

    /// 卡住的任务：手动标成卡住的，以及在「进行中」停留太久的。
    func stuckTasks(after minutes: Int, now: Date = Date()) -> [RoomTask] {
        tasks.filter { $0.isStuck(now: now, after: minutes) }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(tasks) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

/// 可以反复套用的接力模板：开场指令、最多走几跳。
struct RoomRelayTemplate: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var prompt: String
    var hops: Int

    init(id: UUID = UUID(), name: String, prompt: String, hops: Int = 3) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.hops = max(1, min(hops, 8))
    }
}

/// 本机保存的接力模板。
@MainActor
final class RoomRelayTemplateStore: ObservableObject {
    static let shared = RoomRelayTemplateStore()
    private static let storageKey = "muse.room.relay-templates.v1"

    @Published private(set) var templates: [RoomRelayTemplate]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([RoomRelayTemplate].self, from: data) {
            templates = decoded
        } else {
            templates = []
        }
    }

    @discardableResult
    func add(name: String, prompt: String, hops: Int) -> RoomRelayTemplate? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let template = RoomRelayTemplate(
            name: trimmedName,
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            hops: hops
        )
        templates.append(template)
        persist()
        return template
    }

    func update(_ template: RoomRelayTemplate) {
        guard let index = templates.firstIndex(where: { $0.id == template.id }) else { return }
        var updated = template
        updated.name = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.prompt = template.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.hops = max(1, min(template.hops, 8))
        guard !updated.name.isEmpty else { return }
        templates[index] = updated
        persist()
    }

    func delete(id: UUID) {
        templates.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(templates) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

/// 群聊自动化的开关：卡住提醒、免打扰时段、定时汇报与是否用内置大脑。
struct RoomAutomationSettings: Codable, Equatable {
    var stuckReminderEnabled = false
    /// 任务在「进行中」停留多少分钟算卡住。
    var stuckAfterMinutes = 30
    var quietEnabled = false
    /// 免打扰从几点到几点，按一天里的第几分钟算，可以跨过午夜。
    var quietStartMinute = 22 * 60
    var quietEndMinute = 8 * 60
    var dailyReportEnabled = false
    /// 每天几点生成汇报。
    var dailyReportMinute = 9 * 60
    /// 汇报请内置大脑来写；没有填 key 或调用失败时用本机整理的版本。
    var useBrain = false
    var lastReportAt: Date?

    init() {}

    private enum CodingKeys: String, CodingKey {
        case stuckReminderEnabled
        case stuckAfterMinutes
        case quietEnabled
        case quietStartMinute
        case quietEndMinute
        case dailyReportEnabled
        case dailyReportMinute
        case useBrain
        case lastReportAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stuckReminderEnabled = try container.decodeIfPresent(
            Bool.self, forKey: .stuckReminderEnabled
        ) ?? false
        stuckAfterMinutes = try container.decodeIfPresent(
            Int.self, forKey: .stuckAfterMinutes
        ) ?? 30
        quietEnabled = try container.decodeIfPresent(Bool.self, forKey: .quietEnabled) ?? false
        quietStartMinute = try container.decodeIfPresent(
            Int.self, forKey: .quietStartMinute
        ) ?? 22 * 60
        quietEndMinute = try container.decodeIfPresent(
            Int.self, forKey: .quietEndMinute
        ) ?? 8 * 60
        dailyReportEnabled = try container.decodeIfPresent(
            Bool.self, forKey: .dailyReportEnabled
        ) ?? false
        dailyReportMinute = try container.decodeIfPresent(
            Int.self, forKey: .dailyReportMinute
        ) ?? 9 * 60
        useBrain = try container.decodeIfPresent(Bool.self, forKey: .useBrain) ?? false
        lastReportAt = try container.decodeIfPresent(Date.self, forKey: .lastReportAt)
    }

    /// 现在是不是在免打扰时段里。
    func isQuiet(at date: Date = Date()) -> Bool {
        guard quietEnabled else { return false }
        let calendar = Calendar.current
        let minute = calendar.component(.hour, from: date) * 60
            + calendar.component(.minute, from: date)
        if quietStartMinute == quietEndMinute { return false }
        if quietStartMinute < quietEndMinute {
            return minute >= quietStartMinute && minute < quietEndMinute
        }
        return minute >= quietStartMinute || minute < quietEndMinute
    }
}
