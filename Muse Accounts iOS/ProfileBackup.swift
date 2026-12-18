import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ProfileBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(profiles: [MuseProfile]) throws {
        let payload = ProfileBackupPayload(
            version: 1,
            profiles: profiles.map(ProfileBackupEntry.init(profile:))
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

    static func decodeProfiles(from data: Data) throws -> [MuseProfile] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(ProfileBackupPayload.self, from: data)
        guard payload.version == 1 else {
            throw ProfileBackupError.unsupportedVersion
        }
        return payload.profiles.map { $0.makeProfile() }
    }
}

private struct ProfileBackupPayload: Codable {
    let version: Int
    let profiles: [ProfileBackupEntry]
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

    init(profile: MuseProfile) {
        name = profile.name
        note = profile.note
        group = profile.group
        isFavorite = profile.isFavorite
        hasBeenOpened = profile.hasBeenOpened
        lastOpenedAt = profile.lastOpenedAt
        avatarData = profile.avatarData
        siteAddress = profile.siteAddress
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
            siteAddress: siteAddress ?? MuseSite.defaultAddress
        )
    }
}

private enum ProfileBackupError: LocalizedError {
    case unsupportedVersion

    var errorDescription: String? {
        "此备份版本不受支持。"
    }
}
