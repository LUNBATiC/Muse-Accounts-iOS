import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The app's list settings carried by a backup. Every field is optional so older
/// backups without settings still decode and leave the current settings as they are.
struct AppSettingsBackup: Codable {
    let isGroupingByWorkspace: Bool?
    let listLayout: String?
    let previewLength: Int?
    let areMessagePreviewsRevealed: Bool?
    let isPrivacyLockEnabled: Bool?
    let autoLockDelay: Int?
    let selectedWorkspace: String?
    let favoriteFilter: String?
    let sortOrder: String?
}

struct ProfileBackupContents {
    let profiles: [MuseProfile]
    let settings: AppSettingsBackup?
}

struct ProfileBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(profiles: [MuseProfile], settings: AppSettingsBackup? = nil) throws {
        let payload = ProfileBackupPayload(
            version: 1,
            profiles: profiles.map(ProfileBackupEntry.init(profile:)),
            settings: settings
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        data = try encoder.encode(payload)
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    static func decode(from data: Data) throws -> ProfileBackupContents {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(ProfileBackupPayload.self, from: data)
        guard payload.version == 1 else {
            throw ProfileBackupError.unsupportedVersion
        }
        return ProfileBackupContents(
            profiles: payload.profiles.map { $0.makeProfile() },
            settings: payload.settings
        )
    }
}

private struct ProfileBackupPayload: Codable {
    let version: Int
    let profiles: [ProfileBackupEntry]
    let settings: AppSettingsBackup?
}

private struct ProfileBackupEntry: Codable {
    let name: String
    let note: String
    let group: String
    let isFavorite: Bool
    let hasBeenOpened: Bool
    let lastOpenedAt: Date?
    let avatarData: Data?
    let siteAddress: String?
    let latestMessagePreview: String?
    let latestMessagePreviewUpdatedAt: Date?
    let isMessagePreviewHidden: Bool?
    let pinnedAt: Date?

    init(profile: MuseProfile) {
        name = profile.name
        note = profile.note
        group = profile.group
        isFavorite = profile.isFavorite
        hasBeenOpened = profile.hasBeenOpened
        lastOpenedAt = profile.lastOpenedAt
        avatarData = profile.avatarData
        siteAddress = profile.siteAddress
        latestMessagePreview = profile.latestMessagePreview
        latestMessagePreviewUpdatedAt = profile.latestMessagePreviewUpdatedAt
        isMessagePreviewHidden = profile.isMessagePreviewHidden
        pinnedAt = profile.pinnedAt
    }

    func makeProfile() -> MuseProfile {
        MuseProfile(
            id: UUID(),
            name: name,
            note: note,
            group: group,
            isFavorite: isFavorite,
            hasBeenOpened: hasBeenOpened,
            lastOpenedAt: lastOpenedAt,
            avatarData: avatarData,
            latestMessagePreview: latestMessagePreview,
            latestMessagePreviewUpdatedAt: latestMessagePreviewUpdatedAt,
            isMessagePreviewHidden: isMessagePreviewHidden ?? false,
            siteAddress: siteAddress ?? MuseSite.defaultAddress,
            pinnedAt: pinnedAt
        )
    }
}

private enum ProfileBackupError: LocalizedError {
    case unsupportedVersion

    var errorDescription: String? {
        "此备份版本不受支持。"
    }
}
