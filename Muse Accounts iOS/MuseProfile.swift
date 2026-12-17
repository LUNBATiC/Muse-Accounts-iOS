import Foundation

struct MuseProfile: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var note: String
    var group: String
    var isFavorite: Bool
    var hasBeenOpened: Bool

    init(
        id: UUID = UUID(),
        name: String,
        note: String = "",
        group: String = "",
        isFavorite: Bool = false,
        hasBeenOpened: Bool = false
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.group = group
        self.isFavorite = isFavorite
        self.hasBeenOpened = hasBeenOpened
    }
}
