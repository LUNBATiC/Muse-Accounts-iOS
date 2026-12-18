import Foundation

/// Keeps a copy of the account list and app settings in the app's iCloud Drive
/// folder, so they survive deleting and reinstalling the app.
enum ICloudBackup {
    private static let fileName = "Muse-Accounts-iCloud-Backup.json"

    struct Contents: Codable {
        let profiles: [MuseProfile]
        let settings: AppSettingsBackup?
    }

    static var isAvailable: Bool {
        backupURL != nil
    }

    private static var backupURL: URL? {
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else {
            return nil
        }
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        return documents.appendingPathComponent(fileName)
    }

    static func save(profiles: [MuseProfile], settings: AppSettingsBackup?) -> Bool {
        guard let url = backupURL else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Contents(profiles: profiles, settings: settings)) else {
            return false
        }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func load() -> Contents? {
        guard let url = backupURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Contents.self, from: data)
    }
}
