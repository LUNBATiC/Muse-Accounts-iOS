import Foundation
import Testing
@testable import Muse_Accounts_iOS

struct Muse_Accounts_iOSTests {
    @Test func profileJSONRoundTripAndOlderBackups() throws {
        var profile = MuseProfile(name: "工作号", note: "备用账号", group: "工作")
        profile.isFavorite = true

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(MuseProfile.self, from: data)
        #expect(decoded.id == profile.id)
        #expect(decoded.name == "工作号")
        #expect(decoded.note == "备用账号")
        #expect(decoded.group == "工作")
        #expect(decoded.isFavorite)
        #expect(decoded.siteAddress == MuseSite.defaultAddress)

        // Backups saved before the newer fields existed still decode, with the
        // newer settings falling back to their defaults.
        let old: [String: Any] = [
            "id": profile.id.uuidString,
            "name": "旧账号",
            "note": "",
            "group": "",
            "isFavorite": true,
            "hasBeenOpened": false
        ]
        let oldData = try JSONSerialization.data(withJSONObject: old)
        let oldProfile = try JSONDecoder().decode(MuseProfile.self, from: oldData)
        #expect(oldProfile.name == "旧账号")
        #expect(oldProfile.isFavorite)
        #expect(oldProfile.siteAddress == MuseSite.defaultAddress)
        #expect(oldProfile.isArchived == false)
        #expect(oldProfile.latestMessagePreview == nil)
    }

    @Test func backupDocumentDecodesProfilesAndRejectsUnknownVersion() throws {
        let profile = MuseProfile(name: "备份账号", note: "测试")
        let document = try ProfileBackupDocument(profiles: [profile])
        let contents = try ProfileBackupDocument.decode(from: document.data)
        #expect(contents.profiles.map(\.name) == ["备份账号"])

        let unknownVersion = try JSONSerialization.data(withJSONObject: ["version": 99, "profiles": []])
        #expect(throws: (any Error).self) {
            _ = try ProfileBackupDocument.decode(from: unknownVersion)
        }

        let garbage = Data("这不是备份".utf8)
        #expect(throws: (any Error).self) {
            _ = try ProfileBackupDocument.decode(from: garbage)
        }
    }

    @Test func museSiteValidated() {
        #expect(MuseSite.validated("") == nil)
        #expect(MuseSite.validated("   ") == nil)
        #expect(MuseSite.validated("muse.ai") == nil)
        #expect(MuseSite.validated("http://muse.ai/") == nil)
        #expect(MuseSite.validated("https://") == nil)
        #expect(MuseSite.validated("https:///") == nil)
        #expect(MuseSite.validated("  https://muse.ai/  ") == "https://muse.ai/")
        #expect(MuseSite.validated("https://example.com/notes") == "https://example.com/notes")
    }

    @Test func visitedPageStoreKeepsTwelveNewestAndDropsDuplicates() {
        let store = VisitedPageStore.shared
        let profileID = UUID()
        store.clear(profileID: profileID)
        defer { store.clear(profileID: profileID) }

        for index in 0..<14 {
            store.record(
                profileID: profileID,
                address: URL(string: "https://example.com/page-\(index)"),
                title: "页面 \(index)"
            )
        }
        let saved = store.pages(for: profileID)
        #expect(saved.count == 12)
        #expect(saved.first?.address == "https://example.com/page-13")

        // Recording an address again moves it to the top instead of duplicating.
        store.record(
            profileID: profileID,
            address: URL(string: "https://example.com/page-5"),
            title: "页面 5"
        )
        let updated = store.pages(for: profileID)
        #expect(updated.count == 12)
        #expect(updated.first?.address == "https://example.com/page-5")
        #expect(updated.filter { $0.address == "https://example.com/page-5" }.count == 1)
    }
}
