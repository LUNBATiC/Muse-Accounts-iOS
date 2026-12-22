import Foundation

/// 群聊里可以复用的一条角色说明：存在本机，换一场群聊也能继续套用。
struct RoomSkill: Identifiable, Equatable, Codable {
    let id: String
    var name: String
    var guidance: String

    init(id: String = UUID().uuidString, name: String, guidance: String) {
        self.id = id
        self.name = name
        self.guidance = guidance
    }

    /// 第一次打开时就在技能库里的几条。
    static let defaults: [RoomSkill] = [
        RoomSkill(
            id: "critic",
            name: "批判者",
            guidance: "你的角色是批判者：先指出前面说法里最薄弱的地方，再给出你的判断。不要客套。"
        ),
        RoomSkill(
            id: "builder",
            name: "补充者",
            guidance: "你的角色是补充者：只补充别人还没提到的角度和细节，不要重复已经说过的结论。"
        ),
        RoomSkill(
            id: "summarizer",
            name: "总结者",
            guidance: "你的角色是总结者：把到目前为止的发言压缩成几条结论，并指出还缺什么。"
        ),
        RoomSkill(
            id: "questioner",
            name: "提问者",
            guidance: "你的角色是提问者：只提出关键问题，逼大家把没想清楚的地方说清楚。"
        ),
        RoomSkill(
            id: "practical",
            name: "执行者",
            guidance: "你的角色是执行者：直接给出可执行的步骤或代码，不写空话。"
        )
    ]

    static func skill(with id: String?) -> RoomSkill? {
        guard let id else { return nil }
        return defaults.first { $0.id == id }
    }
}

/// 本机保存的共享技能库：群聊里可以随时把其中一条指派给某个成员。
@MainActor
final class RoomSkillStore: ObservableObject {
    static let shared = RoomSkillStore()
    private static let storageKey = "muse.room.skills.v1"

    @Published private(set) var skills: [RoomSkill]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([RoomSkill].self, from: data) {
            skills = decoded
        } else {
            skills = RoomSkill.defaults
        }
    }

    func skill(id: String?) -> RoomSkill? {
        guard let id else { return nil }
        return skills.first { $0.id == id }
    }

    /// 新建一条技能；名字为空时什么也不做。
    @discardableResult
    func add(name: String, guidance: String) -> RoomSkill? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let skill = RoomSkill(
            name: trimmedName,
            guidance: guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        skills.append(skill)
        persist()
        return skill
    }

    func update(_ skill: RoomSkill) {
        guard let index = skills.firstIndex(where: { $0.id == skill.id }) else { return }
        var updated = skill
        updated.name = skill.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.guidance = skill.guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.name.isEmpty else { return }
        skills[index] = updated
        persist()
    }

    func delete(id: String) {
        skills.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(skills) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

/// 群聊里一位成员的角色：可以来自技能库，也可以手写；Cue 账号还能绑定一个 Cue 角色。
///
/// 这些文字只拼进发给这位成员的提示里，不写回账号资料，也不改它的会话。
struct RoomMemberRole: Codable, Equatable {
    var title: String = ""
    var prompt: String = ""
    var skillID: String?
    var cueAgentUID: String?
    var cueAgentName: String?
    var cueAgentPrompt: String?

    var isEmpty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (cueAgentUID ?? "").isEmpty
    }

    /// 列表里显示的一行小字。
    var summary: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        if let agent = cueAgentName, !agent.isEmpty { return "Cue · \(agent)" }
        return "普通发言"
    }
}

/// 一场群聊共享的东西：谁看得到谁、续聊带在前的结论、每位成员的角色、被整理掉的发言。
struct RoomSharedContext: Codable, Equatable {
    /// 跨成员上下文：关掉后每位成员只看得到自己之前的发言。
    var sharesContext = true
    /// 续聊时一直带在提示最前面的结论。
    var conclusions = ""
    /// 每位成员的角色，key 是成员的账号 ID。
    var roles: [String: RoomMemberRole] = [:]
    /// 不参与上下文的发言，key 是发言 ID。
    var hiddenTurnIDs: [String] = []
    /// 走协议直连的成员 ID：发言时先试直连，协议用不上再回到网页会话。
    var directMemberIDs: [String] = []

    init() {}

    private enum CodingKeys: String, CodingKey {
        case sharesContext
        case conclusions
        case roles
        case hiddenTurnIDs
        case directMemberIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sharesContext = try container.decodeIfPresent(Bool.self, forKey: .sharesContext) ?? true
        conclusions = try container.decodeIfPresent(String.self, forKey: .conclusions) ?? ""
        roles = try container.decodeIfPresent([String: RoomMemberRole].self, forKey: .roles) ?? [:]
        hiddenTurnIDs = try container.decodeIfPresent([String].self, forKey: .hiddenTurnIDs) ?? []
        directMemberIDs = try container.decodeIfPresent([String].self, forKey: .directMemberIDs) ?? []
    }

    func usesDirect(_ memberID: UUID) -> Bool {
        directMemberIDs.contains(memberID.uuidString)
    }

    mutating func setDirect(_ enabled: Bool, for memberID: UUID) {
        let key = memberID.uuidString
        if enabled {
            if !directMemberIDs.contains(key) { directMemberIDs.append(key) }
        } else {
            directMemberIDs.removeAll { $0 == key }
        }
    }

    func role(for profileID: UUID) -> RoomMemberRole? {
        roles[profileID.uuidString]
    }

    mutating func setRole(_ role: RoomMemberRole?, for profileID: UUID) {
        if let role, !role.isEmpty {
            roles[profileID.uuidString] = role
        } else {
            roles[profileID.uuidString] = nil
        }
    }

    func isHidden(_ turnID: UUID) -> Bool {
        hiddenTurnIDs.contains(turnID.uuidString)
    }

    mutating func setHidden(_ hidden: Bool, for turnID: UUID) {
        let key = turnID.uuidString
        if hidden {
            if !hiddenTurnIDs.contains(key) {
                hiddenTurnIDs.append(key)
            }
        } else {
            hiddenTurnIDs.removeAll { $0 == key }
        }
    }
}

/// 共享上下文存在哪：正在用的草稿一份，每条群聊线程各一份。
enum RoomContextStorage {
    private static let draftKey = "muse.room.context.draft"

    static func loadDraft() -> RoomSharedContext {
        load(key: draftKey)
    }

    static func saveDraft(_ context: RoomSharedContext) {
        save(context, key: draftKey)
    }

    static func load(threadID: UUID) -> RoomSharedContext {
        load(key: threadKey(threadID))
    }

    static func save(_ context: RoomSharedContext, threadID: UUID) {
        save(context, key: threadKey(threadID))
    }

    private static func threadKey(_ id: UUID) -> String {
        "muse.room.context.\(id.uuidString)"
    }

    private static func load(key: String) -> RoomSharedContext {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(RoomSharedContext.self, from: data) else {
            return RoomSharedContext()
        }
        return decoded
    }

    private static func save(_ context: RoomSharedContext, key: String) {
        guard let data = try? JSONEncoder().encode(context) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
