import Foundation

/// Cue / Manus 的一个官方 Agent 或本地保存的自定义角色。
struct CueAgentProfile: Codable, Equatable, Identifiable, Sendable {
    let agentUID: String
    var sessionUID: String
    var name: String
    var description: String?
    var avatarURL: String?
    var isManus: Bool
    var isCustom: Bool
    var rolePrompt: String?

    var id: String { agentUID }

    init(
        agentUID: String,
        sessionUID: String,
        name: String,
        description: String? = nil,
        avatarURL: String? = nil,
        isManus: Bool = false,
        isCustom: Bool = false,
        rolePrompt: String? = nil
    ) {
        self.agentUID = agentUID
        self.sessionUID = sessionUID
        self.name = name
        self.description = description
        self.avatarURL = avatarURL
        self.isManus = isManus
        self.isCustom = isCustom
        self.rolePrompt = rolePrompt
    }

    private enum CodingKeys: String, CodingKey {
        case agentUID = "agentUid"
        case sessionUID = "sessionUid"
        case name
        case description
        case avatarURL = "avatarUrl"
        case isManus
        case isCustom
        case rolePrompt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentUID = try container.decodeIfPresent(String.self, forKey: .agentUID) ?? ""
        sessionUID = try container.decodeIfPresent(String.self, forKey: .sessionUID) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Cue Agent"
        description = try container.decodeIfPresent(String.self, forKey: .description)
        avatarURL = try container.decodeIfPresent(String.self, forKey: .avatarURL)
        isManus = try container.decodeIfPresent(Bool.self, forKey: .isManus) ?? false
        isCustom = try container.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
        rolePrompt = try container.decodeIfPresent(String.self, forKey: .rolePrompt)
    }
}

struct CueRemoteAttachment: Equatable {
    let url: String
    let mimeType: String?
    let filename: String?
}

struct CueRemoteMessage: Equatable, Identifiable {
    let id: String
    let role: String
    let content: String
    let createdAtMs: UInt64
    let attachments: [CueRemoteAttachment]
}
