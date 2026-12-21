import Foundation
import Security

/// Keeps a copy of the account list and app settings in the keychain, which iOS
/// keeps after the app is deleted, so a self-signed install still gets its data back.
enum KeychainBackup {
    private static let service = "com.organizationName.Muse-Accounts-iOS.list-backup"
    private static let account = "backup"

    /// True when the most recent save did not reach the keychain, so the status
    /// can be shown in Settings.
    private(set) static var lastSaveFailed = false

    private static func makeQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func save(
        profiles: [MuseProfile],
        settings: AppSettingsBackup?,
        visitedPages: [String: [VisitedPage]] = [:]
    ) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let contents = ICloudBackup.Contents(
            profiles: profiles,
            settings: settings,
            visitedPages: visitedPages.isEmpty ? nil : visitedPages,
            savedAt: Date()
        )
        guard let json = try? encoder.encode(contents) else {
            lastSaveFailed = true
            return false
        }
        let compressed = (try? (json as NSData).compressed(using: .zlib) as Data) ?? json

        let query = makeQuery()
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = compressed
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let succeeded = SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        lastSaveFailed = !succeeded
        return succeeded
    }

    static func load() -> ICloudBackup.Contents? {
        var query = makeQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let stored = result as? Data else {
            return nil
        }
        let json = (try? (stored as NSData).decompressed(using: .zlib) as Data) ?? stored
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ICloudBackup.Contents.self, from: json)
    }
}
