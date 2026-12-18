import Foundation

struct MuseProfile: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var note: String
    var group: String
    var isFavorite: Bool
    var hasBeenOpened: Bool
    var lastOpenedAt: Date?
    var avatarData: Data?
    var latestMessagePreview: String?
    var latestMessagePreviewUpdatedAt: Date?
    var isMessagePreviewHidden: Bool

    init(
        id: UUID = UUID(),
        name: String,
        note: String = "",
        group: String = "",
        isFavorite: Bool = false,
        hasBeenOpened: Bool = false,
        lastOpenedAt: Date? = nil,
        avatarData: Data? = nil,
        latestMessagePreview: String? = nil,
        latestMessagePreviewUpdatedAt: Date? = nil,
        isMessagePreviewHidden: Bool = false
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.group = group
        self.isFavorite = isFavorite
        self.hasBeenOpened = hasBeenOpened
        self.lastOpenedAt = lastOpenedAt
        self.avatarData = avatarData
        self.latestMessagePreview = latestMessagePreview
        self.latestMessagePreviewUpdatedAt = latestMessagePreviewUpdatedAt
        self.isMessagePreviewHidden = isMessagePreviewHidden
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case note
        case group
        case isFavorite
        case hasBeenOpened
        case lastOpenedAt
        case avatarData
        case latestMessagePreview
        case latestMessagePreviewUpdatedAt
        case isMessagePreviewHidden
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        note = try container.decode(String.self, forKey: .note)
        group = try container.decode(String.self, forKey: .group)
        isFavorite = try container.decode(Bool.self, forKey: .isFavorite)
        hasBeenOpened = try container.decode(Bool.self, forKey: .hasBeenOpened)
        lastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        avatarData = try container.decodeIfPresent(Data.self, forKey: .avatarData)
        latestMessagePreview = try container.decodeIfPresent(String.self, forKey: .latestMessagePreview)
        latestMessagePreviewUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .latestMessagePreviewUpdatedAt)
        isMessagePreviewHidden = try container.decodeIfPresent(Bool.self, forKey: .isMessagePreviewHidden) ?? false
    }
}

extension MuseProfile {
    /// Matches the same fields the desktop launcher searches: the profile name and its note.
    func matchesSearch(_ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return name.range(of: query, options: options) != nil
            || note.range(of: query, options: options) != nil
    }
}
