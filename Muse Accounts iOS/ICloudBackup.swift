import Foundation

/// Keeps a copy of the account list and app settings in the app's iCloud Drive
/// folder, so they survive deleting and reinstalling the app.
enum ICloudBackup {
    private static let fileName = "Muse-Accounts-iCloud-Backup.json"

    struct Contents: Codable {
        let profiles: [MuseProfile]
        let settings: AppSettingsBackup?
        /// Saved visited pages of the backup's accounts, keyed by each account's ID.
        let visitedPages: [String: [VisitedPage]]?
        /// When this copy was written, so the newer of iCloud and the keychain wins.
        let savedAt: Date?

        init(
            profiles: [MuseProfile],
            settings: AppSettingsBackup?,
            visitedPages: [String: [VisitedPage]]? = nil,
            savedAt: Date? = nil
        ) {
            self.profiles = profiles
            self.settings = settings
            self.visitedPages = visitedPages
            self.savedAt = savedAt
        }
    }

    private static let availabilityLock = NSLock()
    private static var cachedAvailability: Bool?

    /// The last known answer to whether iCloud Drive is usable, so UI reads do
    /// not wait on the network. `refreshAvailability()` updates it off the main thread.
    static var isAvailable: Bool {
        if let cached = cachedAvailability {
            return cached
        }
        let value = checkAvailability()
        cachedAvailability = value
        return value
    }

    /// Computes the iCloud availability off the main thread and caches it.
    static func refreshAvailability() {
        DispatchQueue.global(qos: .utility).async {
            let value = checkAvailability()
            availabilityLock.lock()
            cachedAvailability = value
            availabilityLock.unlock()
        }
    }

    private static func checkAvailability() -> Bool {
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

    static func save(
        profiles: [MuseProfile],
        settings: AppSettingsBackup?,
        visitedPages: [String: [VisitedPage]] = [:]
    ) -> Bool {
        guard let url = backupURL else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let contents = Contents(
            profiles: profiles,
            settings: settings,
            visitedPages: visitedPages.isEmpty ? nil : visitedPages,
            savedAt: Date()
        )
        guard let data = try? encoder.encode(contents) else {
            return false
        }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    enum LoadOutcome {
        case none
        case decoded(Contents)
        /// A backup file exists but could not be decoded.
        case corrupt
    }

    static func load() -> Contents? {
        guard let url = backupURL, let data = readData(at: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Contents.self, from: data)
    }

    /// True when a backup file is there, whether or not it can be read.
    static var hasBackupFile: Bool {
        guard let url = backupURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Reads the backup from iCloud Drive. iCloud may have moved the file off the
    /// device, and a plain read of a file that is not downloaded looks exactly
    /// like "there is no backup", so ask for it and read it coordinated.
    private static func readData(at url: URL) -> Data? {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: nil) { readableURL in
            data = try? Data(contentsOf: readableURL)
        }
        return data
    }

    /// The newest backup kept anywhere, so an older iCloud copy never hides a
    /// fresher keychain copy or the other way around.
    static func latest() -> Contents? {
        let cloud = load()
        let keychain = KeychainBackup.load()
        switch (cloud, keychain) {
        case let (cloud?, keychain?):
            let cloudDate = cloud.savedAt ?? .distantPast
            let keychainDate = keychain.savedAt ?? .distantPast
            return keychainDate > cloudDate ? keychain : cloud
        case let (cloud?, nil):
            return cloud
        case let (nil, keychain?):
            return keychain
        case (nil, nil):
            return nil
        }
    }

    /// Tells "there is no backup" apart from "the backup file could not be read".
    static func loadOutcome() -> LoadOutcome {
        guard let url = backupURL, FileManager.default.fileExists(atPath: url.path) else {
            return .none
        }
        guard let data = readData(at: url) else {
            return .corrupt
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let contents = try? decoder.decode(Contents.self, from: data) else {
            return .corrupt
        }
        return .decoded(contents)
    }
}
