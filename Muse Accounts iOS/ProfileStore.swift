import Foundation
import SwiftUI
import WebKit

@MainActor
final class ProfileStore: ObservableObject {
    @Published private(set) var profiles: [MuseProfile] = [] {
        didSet { profilesRevision &+= 1 }
    }
    /// 每次账号资料变化都会加一，筛选后的列表缓存用它判断是否需要重算。
    private(set) var profilesRevision = 0
    /// Changes only when something other than a cached message preview changes,
    /// so a streaming reply no longer triggers a cloud upload for every message.
    @Published private(set) var contentVersion = 0
    /// Set once at launch when the saved list file could not be decoded, so the
    /// list can tell the user the bad file was kept aside.
    @Published var loadNotice: String?
    /// True when the list file exists but could not be read yet, usually because
    /// the device is still locked after an update. Nothing is written or restored
    /// until it can be read, so a stale backup never replaces the local list.
    @Published private(set) var isLoadDeferred = false
    /// True only when the list can be restored from a backup without replacing
    /// any local file that just could not be read yet.
    var canRestoreFromCloud: Bool {
        !isLoadDeferred && profiles.isEmpty
    }

    private let storageKey = "muse-accounts:profiles:v1"
    private let storageURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("muse-accounts-profiles-v1.json")
    private let persistenceQueue = DispatchQueue(
        label: "com.lunbatic.muse-accounts.profile-persistence",
        qos: .utility
    )
    private var pendingPreviewSave: Task<Void, Never>?
    private var pendingSaveTask: Task<Void, Never>?
    private var hasPendingSave = false

    init() {
        loadProfiles()
        dropChatLikeQuotaText()
        expireStaleMessagePreviews()
    }

    /// 只读地读一次这台手机上保存的账号列表，供内置大脑的工具使用；不改任何文件。
    static func readSavedProfiles() -> [MuseProfile] {
        let url = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("muse-accounts-profiles-v1.json")
        if let data = try? Data(contentsOf: url),
           let profiles = try? JSONDecoder().decode([MuseProfile].self, from: data) {
            return profiles
        }
        guard let legacy = UserDefaults.standard.data(forKey: "muse-accounts:profiles:v1"),
              let profiles = try? JSONDecoder().decode([MuseProfile].self, from: legacy) else {
            return []
        }
        return profiles
    }

    func profile(with id: UUID) -> MuseProfile? {
        profiles.first { $0.id == id }
    }

    @discardableResult
    func add(
        name: String,
        note: String,
        group: String,
        avatarData: Data? = nil,
        siteAddress: String = MuseSite.defaultAddress,
        webTimeZone: String = "",
        webLanguage: String = "",
        webUserAgent: String = ""
    ) -> MuseProfile {
        let profile = MuseProfile(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            group: group.trimmingCharacters(in: .whitespacesAndNewlines),
            avatarData: avatarData,
            siteAddress: siteAddress,
            webTimeZone: webTimeZone,
            webLanguage: webLanguage,
            webUserAgent: webUserAgent
        )
        profiles.append(profile)
        saveProfiles()
        return profile
    }

    func update(
        _ id: UUID,
        name: String,
        note: String,
        group: String,
        avatarData: Data?,
        siteAddress: String = MuseSite.defaultAddress,
        webTimeZone: String = "",
        webLanguage: String = "",
        webUserAgent: String = ""
    ) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles[index].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles[index].group = group.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles[index].avatarData = avatarData
        profiles[index].siteAddress = MuseSite.validated(siteAddress) ?? MuseSite.defaultAddress
        profiles[index].webTimeZone = ProfileWebIdentity.normalizedTimeZone(webTimeZone)
        profiles[index].webLanguage = ProfileWebIdentity.normalizedLanguage(webLanguage)
        profiles[index].webUserAgent = ProfileWebIdentity.normalizedUserAgent(webUserAgent)
        saveProfiles()
    }

    /// Sets the same private note on the given profiles at once, leaving every
    /// other detail and saved Muse session untouched.
    func setNote(_ profileIDs: Set<UUID>, note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profileIDs.isEmpty, !trimmed.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if profiles[index].note != trimmed {
                profiles[index].note = trimmed
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Clears the private note of the given profiles at once, leaving every
    /// other detail and saved Muse session untouched.
    func clearNotes(_ profileIDs: Set<UUID>) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if !profiles[index].note.isEmpty {
                profiles[index].note = ""
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Clears only the saved quota／usage line and update time of one profile,
    /// leaving every other detail and saved Muse session untouched.
    func clearQuota(_ profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }),
              profiles[index].quotaText != nil || profiles[index].quotaUpdatedAt != nil else {
            return
        }
        profiles[index].quotaText = nil
        profiles[index].quotaUpdatedAt = nil
        saveProfiles(countsAsContentChange: false)
    }

    /// Applies imported notes to the accounts whose names match, leaving names,
    /// workspaces, favorites, avatars, pinned and archived state, previews,
    /// visited pages, last-opened dates and Muse sessions untouched. Returns how
    /// many accounts were updated and how many lines matched no account.
    func applyImportedNotes(_ entries: [(name: String, note: String)]) -> (updated: Int, skipped: Int) {
        var updated = 0
        var skipped = 0
        var didChange = false
        for entry in entries {
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let note = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchingIndices = profiles.indices.filter { profiles[$0].name == name }
            guard !name.isEmpty, !note.isEmpty, !matchingIndices.isEmpty else {
                skipped += 1
                continue
            }
            for index in matchingIndices {
                if profiles[index].note != note {
                    profiles[index].note = note
                    didChange = true
                }
                updated += 1
            }
        }
        if didChange { saveProfiles() }
        return (updated, skipped)
    }

    /// Clears every account's private note, leaving names, workspaces, favorites,
    /// avatars, pinned and archived state, previews, visited pages, last-opened
    /// dates and all saved Muse sessions untouched.
    func clearAllNotes() {
        var didChange = false
        for index in profiles.indices where !profiles[index].note.isEmpty {
            profiles[index].note = ""
            didChange = true
        }
        guard didChange else { return }
        saveProfiles()
    }

    func renameGroup(_ group: String, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != group else { return }

        let matchingIndices = profiles.indices.filter { profiles[$0].group == group }
        guard !matchingIndices.isEmpty else { return }
        for index in matchingIndices {
            profiles[index].group = name
        }
        saveProfiles()
    }

    func deleteGroup(_ group: String) {
        let matchingIndices = profiles.indices.filter { profiles[$0].group == group }
        guard !matchingIndices.isEmpty else { return }
        for index in matchingIndices {
            profiles[index].group = ""
        }
        saveProfiles()
    }

    @discardableResult
    func moveProfile(_ profileID: UUID, relativeTo targetID: UUID, after: Bool) -> Bool {
        guard profileID != targetID,
              let sourceIndex = profiles.firstIndex(where: { $0.id == profileID }),
              let targetIndex = profiles.firstIndex(where: { $0.id == targetID }),
              profiles[sourceIndex].isFavorite == profiles[targetIndex].isFavorite else {
            return false
        }

        let movedProfile = profiles.remove(at: sourceIndex)
        guard let updatedTargetIndex = profiles.firstIndex(where: { $0.id == targetID }) else {
            profiles.insert(movedProfile, at: min(sourceIndex, profiles.count))
            return false
        }
        profiles.insert(movedProfile, at: updatedTargetIndex + (after ? 1 : 0))
        saveProfiles()
        return true
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].isFavorite.toggle()
        saveProfiles()
    }

    /// Archives a profile out of the main list, or brings it back again,
    /// without changing its saved Muse session or any other details.
    func setArchived(_ id: UUID, isArchived: Bool) {
        guard let index = profiles.firstIndex(where: { $0.id == id }),
              profiles[index].isArchived != isArchived else { return }
        profiles[index].isArchived = isArchived
        saveProfiles()
    }

    /// Archives or unarchives the given profiles at once, leaving every other
    /// detail and saved Muse session untouched.
    func setArchived(_ profileIDs: Set<UUID>, isArchived: Bool) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if profiles[index].isArchived != isArchived {
                profiles[index].isArchived = isArchived
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Pins a profile to the top of the list, or unpins it again.
    func togglePin(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].pinnedAt = profiles[index].pinnedAt == nil ? Date() : nil
        saveProfiles()
    }

    /// Pins or unpins the given profiles at once. Newly pinned profiles are
    /// stamped in list order, so their pin order matches how they sit in the list.
    func setPinned(_ profileIDs: Set<UUID>, isPinned: Bool) {
        guard !profileIDs.isEmpty else { return }
        var stamp = Date()
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if isPinned {
                if profiles[index].pinnedAt == nil {
                    profiles[index].pinnedAt = stamp
                    stamp = stamp.addingTimeInterval(0.001)
                    didChange = true
                }
            } else if profiles[index].pinnedAt != nil {
                profiles[index].pinnedAt = nil
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Unpins every account at once, leaving names, notes, workspaces,
    /// favorites, avatars, archived state, previews, visited pages, opened
    /// records and all saved Muse sessions untouched.
    func clearAllPins() {
        var didChange = false
        for index in profiles.indices where profiles[index].pinnedAt != nil {
            profiles[index].pinnedAt = nil
            didChange = true
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Clears the favorite mark on every account at once, leaving names, notes,
    /// workspaces, avatars, pinned and archived state, previews, visited pages,
    /// opened records, quotas and all saved Muse sessions untouched.
    func clearAllFavorites() {
        var didChange = false
        for index in profiles.indices where profiles[index].isFavorite {
            profiles[index].isFavorite = false
            didChange = true
        }
        guard didChange else { return }
        saveProfiles()
    }

    func setFavorite(_ profileIDs: Set<UUID>, isFavorite: Bool) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if profiles[index].isFavorite != isFavorite {
                profiles[index].isFavorite = isFavorite
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Assigns the same workspace to the given profiles; everything else about
    /// each profile, including its Muse session, is left as it is.
    func setGroup(_ profileIDs: Set<UUID>, group: String) {
        guard !profileIDs.isEmpty else { return }
        let name = group.trimmingCharacters(in: .whitespacesAndNewlines)
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if profiles[index].group != name {
                profiles[index].group = name
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Clears the old site's saved login, cookies and cache after the account's
    /// website changes, so the next visit to the old site needs a fresh sign-in.
    private func clearOldSiteSession(_ id: UUID) {
        MusePagePool.shared.evict(id)
        guard #available(iOS 17.0, *) else { return }
        WKWebsiteDataStore(forIdentifier: id)
            .removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast,
                completionHandler: {}
            )
    }

    /// Assigns the same website to the given profiles at once, leaving every other
    /// detail, cached preview and Muse session untouched.
    func setSiteAddress(_ profileIDs: Set<UUID>, address: String) {
        guard !profileIDs.isEmpty, let validAddress = MuseSite.validated(address) else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if profiles[index].siteAddress != validAddress {
                profiles[index].siteAddress = validAddress
                clearOldSiteSession(profiles[index].id)
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles()
    }

    func duplicate(_ id: UUID) {
        guard let profile = profile(with: id) else { return }
        profiles.append(Self.duplicateCopy(of: profile))
        saveProfiles()
    }

    /// Duplicates the given profiles in the order they appear in the list,
    /// each copy starting with an empty independent session.
    func duplicateAll(_ profileIDs: Set<UUID>) {
        guard !profileIDs.isEmpty else { return }
        let copies = profiles
            .filter { profileIDs.contains($0.id) }
            .map(Self.duplicateCopy(of:))
        guard !copies.isEmpty else { return }
        profiles.append(contentsOf: copies)
        saveProfiles()
    }

    private static func duplicateCopy(of profile: MuseProfile) -> MuseProfile {
        MuseProfile(
            name: "\(profile.name) 副本",
            note: profile.note,
            group: profile.group,
            isFavorite: profile.isFavorite,
            hasBeenOpened: false,
            lastOpenedAt: nil,
            avatarData: profile.avatarData,
            siteAddress: profile.siteAddress,
            isArchived: profile.isArchived
        )
    }

    /// Matches imported profiles against the ones already saved by name and
    /// workspace, so importing the same backup again never adds a duplicate.
    static func importKey(for profile: MuseProfile) -> String {
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let group = profile.group.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(name)\u{1F}\(group)"
    }

    /// Counts what importing these profiles would add and what would be a
    /// duplicate of an account already in the list.
    func importPreview(for importedProfiles: [MuseProfile]) -> (added: Int, duplicates: Int) {
        var keys = Set(profiles.map(Self.importKey(for:)))
        var added = 0
        var duplicates = 0
        for imported in importedProfiles {
            let key = Self.importKey(for: imported)
            if keys.contains(key) {
                duplicates += 1
            } else {
                keys.insert(key)
                added += 1
            }
        }
        return (added, duplicates)
    }

    /// Adds imported profiles, skipping ones already in the list unless the user
    /// chose to overwrite them. Returns what was added, skipped or overwritten
    /// and which saved account each imported profile's visited pages belong to.
    @discardableResult
    func appendImportedProfiles(_ importedProfiles: [MuseProfile], overwritingDuplicates: Bool = false) -> (added: Int, skipped: Int, overwritten: Int, pageTargets: [UUID: UUID]) {
        guard !importedProfiles.isEmpty else { return (0, 0, 0, [:]) }
        var added = 0
        var skipped = 0
        var overwritten = 0
        var pageTargets = [UUID: UUID]()
        for imported in importedProfiles {
            let key = Self.importKey(for: imported)
            if let index = profiles.firstIndex(where: { Self.importKey(for: $0) == key }) {
                if overwritingDuplicates {
                    var updated = profiles[index]
                    updated.name = imported.name
                    updated.note = imported.note
                    updated.group = imported.group
                    updated.isFavorite = imported.isFavorite
                    updated.avatarData = imported.avatarData
                    updated.siteAddress = imported.siteAddress
                    updated.isArchived = imported.isArchived
                    profiles[index] = updated
                    overwritten += 1
                    pageTargets[imported.id] = updated.id
                } else {
                    skipped += 1
                }
            } else {
                profiles.append(imported)
                added += 1
                pageTargets[imported.id] = imported.id
            }
        }
        saveProfiles()
        return (added, skipped, overwritten, pageTargets)
    }

    /// Puts back a backup's accounts that are missing locally, keeping every
    /// account already on this device exactly as it is. A fresh install has no
    /// local accounts, so all of the backup comes back with their own IDs.
    @discardableResult
    func restoreFromCloud(_ restoredProfiles: [MuseProfile]) -> Int {
        guard !isLoadDeferred, !restoredProfiles.isEmpty else { return 0 }
        let existing = Set(profiles.map(\.id))
        let additions = restoredProfiles.filter { !existing.contains($0.id) }
        guard !additions.isEmpty else { return 0 }
        profiles.append(contentsOf: additions)
        saveProfiles()
        return additions.count
    }

    /// Replaces the list with the copy pulled from the sync server, keeping
    /// each profile's ID so its own saved website session still lines up.
    func replaceFromSync(_ restoredProfiles: [MuseProfile]) {
        profiles = restoredProfiles
        saveProfiles()
    }

    /// The number of saved accounts, used to notice a sudden drop before an
    /// automatic upload could overwrite the cloud backup.
    var profileCount: Int { profiles.count }

    /// Keeps a copy of the current accounts file before a cloud download
    /// replaces it, so the old list can be recovered by hand if needed.
    @discardableResult
    func backUpBeforeRestore() -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let name = "muse-accounts-profiles-v1-before-restore-\(formatter.string(from: Date())).json"
        let destination = storageURL.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.copyItem(at: storageURL, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    func markOpened(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].hasBeenOpened = true
        profiles[index].lastOpenedAt = Date()
        saveProfiles()
    }

    /// Resets the opened record of the given profiles to never opened, leaving
    /// every other detail and the saved Muse sessions untouched.
    func clearOpenedRecords(_ profileIDs: Set<UUID>) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if profiles[index].hasBeenOpened || profiles[index].lastOpenedAt != nil {
                profiles[index].hasBeenOpened = false
                profiles[index].lastOpenedAt = nil
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    /// Resets every account's opened record to never opened, leaving names,
    /// notes, workspaces, favorites, avatars, pinned and archived state,
    /// previews, visited pages and all saved Muse sessions untouched.
    func clearAllOpenedRecords() {
        var didChange = false
        for index in profiles.indices where profiles[index].hasBeenOpened || profiles[index].lastOpenedAt != nil {
            profiles[index].hasBeenOpened = false
            profiles[index].lastOpenedAt = nil
            didChange = true
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    func updateLatestMessagePreview(_ id: UUID, text: String) {
        let normalizedText = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let preview = String(normalizedText.prefix(MessagePreviewLength.current.rawValue))
        guard !preview.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == id }),
              profiles[index].latestMessagePreview != preview else {
            return
        }
        var updatedProfile = profiles[index]
        updatedProfile.latestMessagePreview = preview
        updatedProfile.latestMessagePreviewUpdatedAt = Date()
        profiles[index] = updatedProfile
        PreviewHistoryStore.shared.record(profileID: id, text: preview)
        schedulePreviewPersist()
    }

    /// 记下页面上读到的额度那一行，卡片上就能看到；没变化时不写文件。
    /// 手动刷新用量时即使文字没变也更新时间。
    func updateQuota(_ id: UUID, text: String, refreshesTimestamp: Bool = false) {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let stored = String(normalized.prefix(140))
        guard !stored.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == id }) else {
            return
        }
        guard profiles[index].quotaText != stored || refreshesTimestamp else { return }
        profiles[index].quotaText = stored
        profiles[index].quotaUpdatedAt = Date()
        saveProfiles(countsAsContentChange: false)
    }

    /// 合并官方 Cue Agent 列表：保留已有角色的提示文字与本地自定义角色，
    /// 当前选择失效时回到列表里的第一个；其余账号资料完全不变。
    func applyRemoteCueAgents(_ remote: [CueAgentProfile], for profileID: UUID) {
        guard !remote.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        let existing = profiles[index].cueAgents
        var merged: [CueAgentProfile] = []
        merged.reserveCapacity(remote.count + existing.count)
        for var item in remote {
            if let previous = existing.first(where: { $0.agentUID == item.agentUID }) {
                if item.rolePrompt == nil {
                    item.rolePrompt = previous.rolePrompt
                }
            }
            merged.append(item)
        }
        for custom in existing where custom.isCustom {
            if !merged.contains(where: { $0.agentUID == custom.agentUID }) {
                merged.append(custom)
            }
        }
        var nextActive = profiles[index].activeCueAgentUID
        if nextActive == nil || !merged.contains(where: { $0.agentUID == nextActive }) {
            nextActive = merged.first?.agentUID
        }
        guard profiles[index].cueAgents != merged
                || profiles[index].activeCueAgentUID != nextActive else {
            return
        }
        profiles[index].cueAgents = merged
        profiles[index].activeCueAgentUID = nextActive
        saveProfiles(countsAsContentChange: false)
    }

    func selectCueAgent(_ profileID: UUID, agentUID: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }),
              profiles[index].cueAgents.contains(where: { $0.agentUID == agentUID }),
              profiles[index].activeCueAgentUID != agentUID else {
            return
        }
        profiles[index].activeCueAgentUID = agentUID
        saveProfiles(countsAsContentChange: false)
    }

    /// 新建或更新一个自定义 Cue 角色，并把它设为当前选择。
    func saveCueCustomRole(
        for profileID: UUID,
        agentUID: String,
        name: String,
        sessionUID: String,
        rolePrompt: String?
    ) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        if let existing = profiles[index].cueAgents.firstIndex(where: {
            $0.agentUID == agentUID
        }) {
            profiles[index].cueAgents[existing].name = name
            profiles[index].cueAgents[existing].sessionUID = sessionUID
            profiles[index].cueAgents[existing].rolePrompt = rolePrompt
        } else {
            profiles[index].cueAgents.append(
                CueAgentProfile(
                    agentUID: agentUID,
                    sessionUID: sessionUID,
                    name: name,
                    description: "自定义角色",
                    avatarURL: nil,
                    isManus: false,
                    isCustom: true,
                    rolePrompt: rolePrompt
                )
            )
        }
        profiles[index].activeCueAgentUID = agentUID
        saveProfiles(countsAsContentChange: false)
    }

    /// Coalesces bursts of preview updates so a live Muse page does not rewrite the file repeatedly.
    private func schedulePreviewPersist() {
        pendingPreviewSave?.cancel()
        pendingPreviewSave = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            saveProfiles(countsAsContentChange: false)
        }
    }

    /// 后台刷新跑完、App 可能马上被系统挂起时，把还在等待的预览更新立刻写进文件。
    func flushPendingPreviewSave() {
        if let pending = pendingPreviewSave {
            pendingPreviewSave = nil
            if !pending.isCancelled {
                pending.cancel()
                saveProfiles(countsAsContentChange: false)
            }
        }
        flushPendingSaves()
    }

    /// 把还没写盘的账号列表立刻交给后台写入；短时间内的连续改动会先合并，避免一次写很多遍。
    func flushPendingSaves() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        guard hasPendingSave, !isLoadDeferred else { return }
        enqueueProfilesWrite()
    }

    func toggleMessagePreviewHidden(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].isMessagePreviewHidden.toggle()
        saveProfiles()
    }

    /// Hides or shows the cached latest message for the given profiles only,
    /// using the same per-account state as each card's own preview switch.
    func setMessagePreviewsHidden(_ hidden: Bool, for profileIDs: Set<UUID>) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            guard profiles[index].isMessagePreviewHidden != hidden else { continue }
            profiles[index].isMessagePreviewHidden = hidden
            didChange = true
        }
        guard didChange else { return }
        saveProfiles()
    }

    /// Clears every cached latest message and its update time. Names, notes,
    /// workspaces, favorites, avatars and Muse sessions are left as they are.
    func clearAllMessagePreviews() {
        var didChange = false
        for index in profiles.indices
        where profiles[index].latestMessagePreview != nil || profiles[index].latestMessagePreviewUpdatedAt != nil {
            profiles[index].latestMessagePreview = nil
            profiles[index].latestMessagePreviewUpdatedAt = nil
            didChange = true
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    /// 清除每个账号已保存的用量记录和更新时间。名称、备注、工作区、收藏、
    /// 头像、置顶和归档状态、消息预览、最近访问、最近打开时间与 Muse 会话都不动。
    func clearAllQuotas() {
        var didChange = false
        for index in profiles.indices
        where profiles[index].quotaText != nil || profiles[index].quotaUpdatedAt != nil {
            profiles[index].quotaText = nil
            profiles[index].quotaUpdatedAt = nil
            didChange = true
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    /// Clears only the saved quota／usage line and update time of the given
    /// profiles at once, leaving every other detail and saved Muse session
    /// untouched.
    func clearQuotas(_ profileIDs: Set<UUID>) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            if profiles[index].quotaText != nil || profiles[index].quotaUpdatedAt != nil {
                profiles[index].quotaText = nil
                profiles[index].quotaUpdatedAt = nil
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    /// Clears the cached latest message and its update time for the given
    /// profiles only, leaving everything else about them as it is.
    func clearMessagePreviews(for profileIDs: Set<UUID>) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for index in profiles.indices where profileIDs.contains(profiles[index].id) {
            guard profiles[index].latestMessagePreview != nil || profiles[index].latestMessagePreviewUpdatedAt != nil else { continue }
            profiles[index].latestMessagePreview = nil
            profiles[index].latestMessagePreviewUpdatedAt = nil
            didChange = true
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    /// Drops cached previews whose update time is older than the chosen expiry.
    func expireStaleMessagePreviews() {
        let interval = PreviewExpiry.current.interval
        guard interval > 0 else { return }
        let cutoff = Date().addingTimeInterval(-interval)
        var didChange = false
        for index in profiles.indices {
            guard let updatedAt = profiles[index].latestMessagePreviewUpdatedAt,
                  updatedAt < cutoff else { continue }
            profiles[index].latestMessagePreview = nil
            profiles[index].latestMessagePreviewUpdatedAt = nil
            didChange = true
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    /// 旧版本会把聊天正文误当成用量抓下来，也会从别家网站读到“限额”之类的文字，
    /// 所以这里清掉不是 Muse / Hark / Cue / Dot / 小豆 用量的旧值。
    func dropChatLikeQuotaText() {
        var didChange = false
        for index in profiles.indices {
            guard let text = profiles[index].quotaText else { continue }
            let isChatLike = text.contains("：") || text.contains("**") || text.contains("…")
            if isChatLike || !(profiles[index].isMuseSite || profiles[index].isHarkSite
                || profiles[index].isCueSite || profiles[index].isDotSite
                || profiles[index].isDoubaoSite) {
                profiles[index].quotaText = nil
                profiles[index].quotaUpdatedAt = nil
                didChange = true
            }
        }
        guard didChange else { return }
        saveProfiles(countsAsContentChange: false)
    }

    /// Marks an account whose Muse page went back to its sign-in page, so the card
    /// can show that it needs signing in again and the page it stopped on. Clearing
    /// the mark drops that login page address too.
    func setNeedsReLogin(
        _ id: UUID,
        _ needsReLogin: Bool,
        loginPageAddress: String? = nil
    ) {
        let trimmed = loginPageAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = needsReLogin ? (trimmed?.isEmpty == false ? trimmed : nil) : nil
        guard let index = profiles.firstIndex(where: { $0.id == id }),
              profiles[index].needsReLogin != needsReLogin
                || profiles[index].loginPageAddress != address else { return }
        profiles[index].needsReLogin = needsReLogin
        profiles[index].loginPageAddress = address
        saveProfiles(countsAsContentChange: false)
    }

    func clearSession(_ id: UUID) {
        MusePagePool.shared.evict(id)
        VisitedPageStore.shared.clear(profileID: id)
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].latestMessagePreview = nil
        profiles[index].latestMessagePreviewUpdatedAt = nil
        saveProfiles()
        guard #available(iOS 17.0, *) else { return }
        WKWebsiteDataStore(forIdentifier: id)
            .removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast,
                completionHandler: {}
            )
    }

    /// Puts deleted profiles back with fresh IDs and empty independent Muse
    /// sessions, keeping the profile details they were deleted with.
    func restoreDeletedProfiles(_ deletedProfiles: [MuseProfile]) {
        guard !deletedProfiles.isEmpty else { return }
        let restored = deletedProfiles.map { original in
            MuseProfile(
                name: original.name,
                note: original.note,
                group: original.group,
                isFavorite: original.isFavorite,
                avatarData: original.avatarData,
                latestMessagePreview: original.latestMessagePreview,
                latestMessagePreviewUpdatedAt: original.latestMessagePreviewUpdatedAt,
                isMessagePreviewHidden: original.isMessagePreviewHidden,
                siteAddress: original.siteAddress,
                pinnedAt: original.pinnedAt,
                isArchived: original.isArchived
            )
        }
        profiles.append(contentsOf: restored)
        saveProfiles()
    }

    func delete(_ id: UUID) {
        MusePagePool.shared.evict(id)
        ProfileProxyStore.shared.remove(for: id)
        VisitedPageStore.shared.clear(profileID: id)
        profiles.removeAll { $0.id == id }
        writtenAvatarData[id] = nil
        try? FileManager.default.removeItem(at: avatarFileURL(for: id))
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
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: storageURL.path) {
            guard let data = try? Data(contentsOf: storageURL) else {
                // The file exists but could not be read right now (for example
                // while the device is still locked after an update). Keep it
                // untouched and try again once the app becomes active.
                isLoadDeferred = true
                return
            }
            if let storedProfiles = try? JSONDecoder().decode([MuseProfile].self, from: data) {
                profiles = storedProfiles
                loadAvatarFiles()
                return
            }
            // A file that exists but cannot be read is kept aside, never deleted,
            // so the list starts empty instead of silently losing the broken copy.
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            let corruptName = "muse-accounts-profiles-v1-corrupt-\(formatter.string(from: Date())).json"
            let destination = storageURL.deletingLastPathComponent().appendingPathComponent(corruptName)
            do {
                try fileManager.moveItem(at: storageURL, to: destination)
                loadNotice = "本地资料文件已损坏，已改名保留为 \(corruptName)，并继续以空列表启动。"
            } catch {
                loadNotice = "本地资料文件已损坏，无法读取也无法改名保留。"
            }
            return
        }

        guard let legacyData = UserDefaults.standard.data(forKey: storageKey),
              let storedProfiles = try? JSONDecoder().decode([MuseProfile].self, from: legacyData) else {
            return
        }
        profiles = storedProfiles
        loadAvatarFiles()
        persist(legacyData, removingLegacyPreferences: true)
    }

    /// Reads the local list again once the device is unlocked after a deferred load.
    func reloadIfLoadDeferred() {
        guard isLoadDeferred else { return }
        isLoadDeferred = false
        loadProfiles()
    }

    private func saveProfiles(countsAsContentChange: Bool = true) {
        guard !isLoadDeferred else { return }
        if countsAsContentChange {
            contentVersion += 1
        }
        writeAvatarFiles()
        hasPendingSave = true
        // 批量操作或连续读回用量时，把 200 毫秒内的多次改动合并成一次编码和写盘。
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.pendingSaveTask = nil
            self.enqueueProfilesWrite()
        }
    }

    /// 编码和写盘都在后台线程，主线程只交出一份不含头像的账号列表快照。
    private func enqueueProfilesWrite() {
        hasPendingSave = false
        // Avatars live in their own files now; the list file only keeps the rest.
        let withoutAvatars = profiles.map { profile -> MuseProfile in
            var copy = profile
            copy.avatarData = nil
            return copy
        }
        // Encoding and writing happen off the main thread, so tapping a card
        // never waits for the whole list to be turned into JSON.
        let url = storageURL
        let legacyKey = storageKey
        persistenceQueue.async {
            guard let data = try? JSONEncoder().encode(withoutAvatars) else { return }
            Self.writePersisted(
                data,
                to: url,
                legacyKey: legacyKey,
                removingLegacyPreferences: false
            )
        }
    }

    /// Where one profile's avatar image is kept now that it has its own file.
    private func avatarFileURL(for id: UUID) -> URL {
        storageURL.deletingLastPathComponent()
            .appendingPathComponent("Avatars", isDirectory: true)
            .appendingPathComponent("\(id.uuidString).png")
    }

    /// A small fingerprint for an avatar, so saving the list does not compare
    /// multi-megabyte image data byte by byte on every change.
    private struct AvatarSignature: Equatable {
        let count: Int
        let head: Int
        let tail: Int

        init(_ data: Data) {
            count = data.count
            head = data.prefix(64).hashValue
            tail = data.suffix(64).hashValue
        }
    }

    /// Avatars already written to their files, so saving the list again does
    /// not touch disk for images that did not change.
    private var writtenAvatarData: [UUID: AvatarSignature] = [:]

    /// Writes each avatar next to the list file instead of inside the list JSON.
    private func writeAvatarFiles() {
        let fileManager = FileManager.default
        for profile in profiles {
            let url = avatarFileURL(for: profile.id)
            if let data = profile.avatarData, !data.isEmpty {
                let signature = AvatarSignature(data)
                if writtenAvatarData[profile.id] == signature {
                    continue
                }
                try? fileManager.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                writtenAvatarData[profile.id] = signature
            } else if writtenAvatarData[profile.id] != nil {
                try? fileManager.removeItem(at: url)
                writtenAvatarData[profile.id] = nil
            }
        }
    }

    /// Reads avatars back from their own files, including for profiles saved by
    /// older versions that still carried the image inside the list JSON.
    /// 在同步、编辑和备份读取账号前补齐头像，只发布一次列表更新。
    private func loadAvatarFiles() {
        var loaded = profiles
        var changed = false
        for index in loaded.indices where loaded[index].avatarData == nil {
            let id = loaded[index].id
            if let data = try? Data(contentsOf: avatarFileURL(for: id), options: .mappedIfSafe), !data.isEmpty {
                loaded[index].avatarData = data
                writtenAvatarData[id] = AvatarSignature(data)
                changed = true
            }
        }
        if changed { profiles = loaded }
    }

    private func persist(_ data: Data, removingLegacyPreferences: Bool = false) {
        let url = storageURL
        let legacyKey = storageKey
        persistenceQueue.async {
            Self.writePersisted(
                data,
                to: url,
                legacyKey: legacyKey,
                removingLegacyPreferences: removingLegacyPreferences
            )
        }
    }

    private nonisolated static func writePersisted(
        _ data: Data,
        to url: URL,
        legacyKey: String,
        removingLegacyPreferences: Bool
    ) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            // Profile names, notes and cached messages stay unreadable until
            // the device is first unlocked, and remain readable to a launch
            // that happens in the background while locked later on.
            try data.write(
                to: url,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            if removingLegacyPreferences {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
        } catch {
            return
        }
    }
}
