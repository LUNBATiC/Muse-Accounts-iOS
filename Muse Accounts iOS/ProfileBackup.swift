import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The app's list settings carried by a backup. Every field is optional so older
/// backups without settings still decode and leave the current settings as they are.
struct AppSettingsBackup: Codable, Sendable {
    let isGroupingByWorkspace: Bool?
    let listLayout: String?
    let previewLength: Int?
    let areMessagePreviewsRevealed: Bool?
    let isPrivacyLockEnabled: Bool?
    let autoLockDelay: Int?
    let selectedWorkspace: String?
    let favoriteFilter: String?
    let sortOrder: String?
    let isReverseSortEnabled: Bool?
    let archivedFilter: String?
    let collapsedWorkspaceGroups: [String]?
    let visitedPagesFilter: String?
    let lastVisitedFilter: String?
    /// The reusable private note templates saved on this device, if any.
    let noteTemplates: [String]?
    /// The text of the template new accounts use by default, if one was chosen.
    let defaultNoteTemplate: String?
    /// The 备注模板 sheet's filter, if one was saved.
    let noteTemplateFilter: String?
    /// The 备注模板 sheet's sort order, if one was saved.
    let noteTemplateSort: String?
    /// The 模板使用情况 sheet's filter, if one was saved.
    let noteTemplateUsageScope: String?
    /// The 模板使用情况 sheet's sort order, if one was saved.
    let noteTemplateUsageSort: String?
    /// The 模板详情 sheet's sort order, if one was saved.
    let noteTemplateDetailSort: String?
    /// The 全部最近访问 sheet's search text, if one was saved.
    let allVisitedSearch: String?
    /// The 全部最近访问 sheet's site filter, if one was saved.
    let allVisitedHost: String?
    /// The 全部最近访问 sheet's time filter, if one was saved.
    let allVisitedTimeRange: String?
    /// The name of the account the 全部最近访问 sheet filters to, if any.
    let allVisitedAccount: String?
    /// The 全部最近访问 sheet's grouping choice, if one was saved.
    let allVisitedGrouping: String?
    /// The direct chat history retention chosen in 设置 (50, 100, 200 or 全部), if one was saved.
    let directChatRetention: Int?
    /// The WebDAV folder address, if one was configured.
    let webdavFolderURL: String?
    /// The WebDAV username, if one was configured.
    let webdavUsername: String?
    /// The WebDAV backup file name, if one was configured.
    let webdavFilename: String?
    /// Whether the configured WebDAV host's self-signed certificate is trusted.
    let webdavAllowSelfSigned: Bool?
    /// When the last WebDAV upload or download succeeded, if one ever has.
    let webdavLastSyncAt: Date?
}

struct ProfileBackupContents {
    let profiles: [MuseProfile]
    let settings: AppSettingsBackup?
    /// Saved visited pages of the backup's accounts, keyed by each imported account's ID.
    let visitedPages: [UUID: [VisitedPage]]
}

struct ProfileBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(
        profiles: [MuseProfile],
        settings: AppSettingsBackup? = nil,
        visitedPages: [String: [VisitedPage]] = [:]
    ) throws {
        let payload = ProfileBackupPayload(
            version: 1,
            profiles: profiles.map(ProfileBackupEntry.init(profile:)),
            settings: settings,
            visitedPages: visitedPages.isEmpty
                ? nil
                : visitedPages.mapValues { $0.map(VisitedPageBackupEntry.init(page:)) }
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
        let profiles = payload.profiles.map { $0.makeProfile() }
        var restoredPages: [UUID: [VisitedPage]] = [:]
        for (entry, profile) in zip(payload.profiles, profiles) {
            let pages = payload.visitedPages?[entry.id?.uuidString ?? ""]
                ?? payload.visitedPages?[entry.name]
            guard let pages, !pages.isEmpty else { continue }
            restoredPages[profile.id] = pages.map { $0.makePage() }
        }
        return ProfileBackupContents(
            profiles: profiles,
            settings: payload.settings,
            visitedPages: restoredPages
        )
    }
}

private struct ProfileBackupPayload: Codable {
    let version: Int
    let profiles: [ProfileBackupEntry]
    let settings: AppSettingsBackup?
    let visitedPages: [String: [VisitedPageBackupEntry]]?
}

private struct VisitedPageBackupEntry: Codable {
    let address: String
    let title: String?
    let visitedAt: Date

    init(page: VisitedPage) {
        address = page.address
        title = page.title
        visitedAt = page.visitedAt
    }

    func makePage() -> VisitedPage {
        VisitedPage(id: UUID(), address: address, title: title, visitedAt: visitedAt)
    }
}

private struct ProfileBackupEntry: Codable {
    let id: UUID?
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
    let isArchived: Bool?

    init(profile: MuseProfile) {
        id = profile.id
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
        isArchived = profile.isArchived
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
            pinnedAt: pinnedAt,
            isArchived: isArchived ?? false
        )
    }
}

private enum ProfileBackupError: LocalizedError {
    case unsupportedVersion

    var errorDescription: String? {
        "此备份版本不受支持。"
    }
}
