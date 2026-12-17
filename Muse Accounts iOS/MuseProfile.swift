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
        latestMessagePreviewUpdatedAt: Date? = nil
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
    }
}
