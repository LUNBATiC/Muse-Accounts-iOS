import Foundation
import SwiftUI
import WebKit

@MainActor
final class ProfileStore: ObservableObject {
    @Published private(set) var profiles: [MuseProfile] = []

    private let storageKey = "muse-accounts:profiles:v1"

    init() {
        loadProfiles()
    }

    func profile(with id: UUID) -> MuseProfile? {
        profiles.first { $0.id == id }
    }

    func add(name: String, note: String, group: String, avatarData: Data? = nil) {
        let profile = MuseProfile(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            group: group.trimmingCharacters(in: .whitespacesAndNewlines),
            avatarData: avatarData
        )
        profiles.append(profile)
        saveProfiles()
    }

    func update(_ id: UUID, name: String, note: String, group: String, avatarData: Data?) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles[index].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles[index].group = group.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles[index].avatarData = avatarData
        saveProfiles()
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].isFavorite.toggle()
        saveProfiles()
    }

    func markOpened(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].hasBeenOpened = true
        saveProfiles()
    }

    func clearSession(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }), #available(iOS 17.0, *) else { return }
        WKWebsiteDataStore(forIdentifier: id)
            .removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast,
                completionHandler: {}
            )
    }

    func delete(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        saveProfiles()

        if #available(iOS 17.0, *) {
            WKWebsiteDataStore(forIdentifier: id)
                .removeData(
                    ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                    modifiedSince: .distantPast,
                    completionHandler: {}
                )
        }
    }

    private func loadProfiles() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let storedProfiles = try? JSONDecoder().decode([MuseProfile].self, from: data) else {
            return
        }
        profiles = storedProfiles
    }

    private func saveProfiles() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
