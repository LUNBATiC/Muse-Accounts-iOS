import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Network

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var store = ProfileStore()
    @ObservedObject private var visitedPageStore = VisitedPageStore.shared
    @StateObject private var backgroundStore = AccountListBackgroundStore()
    @State private var navigationPath: [UUID] = []
    @State private var pendingVisitedAddress: PendingVisitedAddress?
    @AppStorage("muse-accounts:ios:selected-workspace:v1") private var storedSelectedGroup = ""
    @AppStorage("muse-accounts:ios:sort-order:v1") private var storedSortOrder = ProfileSortOrder.name.rawValue
    @AppStorage("muse-accounts:ios:reverse-sort:v1") private var storedReverseSort = false
    @AppStorage("muse-accounts:ios:group-by-workspace:v1") private var isGroupingByWorkspace = false
    @AppStorage("muse-accounts:ios:message-preview-length:v1") private var storedMessagePreviewLength = MessagePreviewLength.standard.rawValue
    @AppStorage("muse-accounts:ios:privacy-lock:v1") private var isPrivacyLockEnabled = false
    @AppStorage("muse-accounts:ios:privacy-lock-delay:v1") private var storedAutoLockDelay = PrivacyAutoLockDelay.immediate.rawValue
    @AppStorage("muse-accounts:ios:list-layout:v1") private var storedListLayout = ProfileListLayout.list.rawValue
    @State private var expandedPreviewIDs: Set<UUID> = []
    @State private var expandedNoteIDs: Set<UUID> = []
    @State private var isListUnlocked = false
    @State private var isAuthenticatingForLock = false
    @State private var leftAppAt: Date?
    @AppStorage("muse-accounts:ios:favorites-filter:v1") private var storedFavoriteFilter = ProfileFavoriteFilter.all.rawValue
    @AppStorage("muse-accounts:ios:pinned-filter:v1") private var storedPinnedFilter = ProfilePinnedFilter.all.rawValue
    @AppStorage("muse-accounts:ios:preview-filter:v1") private var storedPreviewFilter = ProfilePreviewFilter.all.rawValue
    @AppStorage("muse-accounts:ios:selected-site:v1") private var storedSelectedSiteHost = ""
    @AppStorage("muse-accounts:ios:visited-site-filter:v1") private var storedVisitedSiteHost = ""
    @AppStorage("muse-accounts:ios:last-opened-filter:v1") private var storedLastOpenedFilter = ProfileLastOpenedFilter.all.rawValue
    @AppStorage("muse-accounts:ios:last-visited-filter:v1") private var storedLastVisitedFilter = ProfileLastVisitedFilter.all.rawValue
    @AppStorage("muse-accounts:ios:visited-pages-filter:v1") private var storedVisitedPagesFilter = ProfileVisitedPagesFilter.all.rawValue
    @State private var searchText = ""
    @State private var noteFilter = ProfileNoteFilter.all
    @State private var isSearching = false
    @AppStorage("muse-accounts:ios:archived-filter:v1") private var storedArchivedFilter = ProfileArchivedFilter.active.rawValue
    @FocusState private var isSearchFieldFocused: Bool
    @AppStorage("muse-accounts:ios:collapsed-workspace-groups:v1") private var storedCollapsedWorkspaceGroups = "[]"
    @AppStorage("muse-accounts:ios:show-message-previews:v1") private var areMessagePreviewsRevealed = false
    @State private var isSelectingProfiles = false
    @State private var selectedProfileIDs: Set<UUID> = []
    @State private var draggedProfileID: UUID?
    @State private var backupDocument = ProfileBackupDocument()
    @State private var backupExportFilename = "Muse-Accounts-Backup"
    @State private var isExportingBackup = false
    @State private var notesExportDocument = VisitedPagesTextDocument()
    @State private var notesExportFilename = "Muse-Accounts-Selected-Notes"
    @State private var isExportingNotes = false
    @State private var isImportingBackup = false
    @State private var pendingImportProfiles: [MuseProfile] = []
    @State private var pendingImportSettings: AppSettingsBackup?
    @State private var pendingImportVisitedPages: [UUID: [VisitedPage]] = [:]
    @State private var selectedImportWorkspaces: Set<String> = []
    @State private var importOverwritesDuplicates = false
    @State private var isShowingImportPicker = false
    @State private var importSummary = ""
    @State private var isShowingImportSummary = false
    @State private var isShowingClearPreviewsConfirmation = false
    @State private var shareSummaryText = ""
    @State private var isShowingShareSheet = false
    @State private var backupErrorMessage = ""
    @State private var isShowingBackupError = false
    @State private var editorProfile: MuseProfile?
    @State private var isShowingEditor = false
    @State private var isShowingWorkspaceManager = false
    @State private var isShowingSettings = false
    @State private var isShowingBackgroundSettings = false
    @State private var isShowingTintSettings = false
    @AppStorage(AppTint.appToneKey) private var appTintName = AppTint.purple.rawValue
    @State private var batchFavoriteMessage: String?
    @State private var undoDeletedProfiles: [MuseProfile]?
    @State private var undoNoticeMessage: String?
    @State private var undoNoticeToken: UUID?
    @State private var isShowingMoveWorkspacePrompt = false
    @State private var moveWorkspaceName = ""
    @State private var isShowingBatchWebsitePrompt = false
    @State private var batchWebsiteAddress = ""
    @State private var isShowingBatchNotePrompt = false
    @State private var batchNoteText = ""
    @State private var profileToDelete: MuseProfile?
    @State private var isShowingDeleteConfirmation = false
    @State private var profileToClearSession: MuseProfile?
    @State private var profileToClearVisitedPages: MuseProfile?
    @State private var profileToClearNote: MuseProfile?
    @State private var profileToEditNote: MuseProfile?
    @State private var editNoteText = ""
    @State private var pendingSessionClearIDs: Set<UUID> = []
    @State private var isShowingBatchClearConfirmation = false
    @State private var isShowingClearAllSessionsConfirmation = false
    @State private var isShowingBatchDeleteConfirmation = false
    @State private var isShowingBatchPreviewClearConfirmation = false
    @State private var isShowingBatchVisitedClearConfirmation = false
    @State private var isShowingBatchNoteClearConfirmation = false
    @AppStorage("muse-accounts:ios:group-order:v1") private var storedGroupOrder = "[]"
    @State private var groupToRename: String?
    @State private var renamedGroupName = ""
    @State private var isShowingSyncSheet = false
    @State private var isShowingProfileOptions = false
    @State private var syncStatusMessage = ""
    @State private var syncUploadTask: Task<Void, Never>?
    @State private var syncRetryPending = false
    @State private var syncTokenReminderShown = false
    @State private var syncRetryMonitor: NWPathMonitor?
    @State private var syncRetryAttempt = 0
    @State private var syncRetryTask: Task<Void, Never>?
    @State private var pendingCloudRestore: SyncClient.Payload?
    @State private var pendingCloudRestoreUpdatedAt: Date?
    @State private var cloudRestoreSummary = ""
    @State private var isShowingCloudRestoreConfirm = false
    @State private var isShowingCloudUploadConfirm = false
    @AppStorage("muse-accounts:ios:last-sync-date:v1") private var lastSyncTimestamp = 0.0
    @AppStorage("muse-accounts:ios:last-known-profile-count:v1") private var lastKnownProfileCount = 0
    @AppStorage("muse-accounts:ios:sync-message-previews:v1") private var syncsMessagePreviews = true
    @State private var isHidingInSwitcher = false

    private var selectedGroup: String? {
        guard !storedSelectedGroup.isEmpty, groups.contains(storedSelectedGroup) else { return nil }
        return storedSelectedGroup
    }

    private var sortOrder: ProfileSortOrder {
        ProfileSortOrder(rawValue: storedSortOrder) ?? .name
    }

    private var reverseSortEnabled: Bool {
        storedReverseSort
    }

    private var listLayout: ProfileListLayout {
        ProfileListLayout(rawValue: storedListLayout) ?? .list
    }

    private var visibleProfileIDs: [UUID] {
        visibleProfiles.map(\.id)
    }

    private func togglePreviewExpansion(_ profile: MuseProfile) {
        if expandedPreviewIDs.contains(profile.id) {
            expandedPreviewIDs.remove(profile.id)
        } else {
            expandedPreviewIDs.insert(profile.id)
        }
    }

    private func toggleNoteExpansion(_ profile: MuseProfile) {
        if expandedNoteIDs.contains(profile.id) {
            expandedNoteIDs.remove(profile.id)
        } else {
            expandedNoteIDs.insert(profile.id)
        }
    }

    private var groups: [String] {
        Array(Set(store.profiles.map(\.group).filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var siteHosts: [String] {
        Array(Set(store.profiles.map(\.siteHost)))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Only a site that accounts still use actually filters the list.
    private var activeSiteHost: String? {
        guard !storedSelectedSiteHost.isEmpty, siteHosts.contains(storedSelectedSiteHost) else { return nil }
        return storedSelectedSiteHost
    }

    private func siteCount(_ host: String) -> Int {
        store.profiles.filter { $0.siteHost == host }.count
    }

    /// Every site that appears in any account's saved visited pages.
    private var visitedPageSiteHosts: [String] {
        Array(Set(store.profiles.flatMap { profile in
            visitedPageStore.pages(for: profile.id).map(\.host)
        }))
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Only a site that accounts still have saved visited pages from filters the list.
    private var activeVisitedPageSiteHost: String? {
        guard !storedVisitedSiteHost.isEmpty,
              visitedPageSiteHosts.contains(storedVisitedSiteHost) else { return nil }
        return storedVisitedSiteHost
    }

    private func visitedPageSiteAccountCount(_ host: String) -> Int {
        store.profiles.filter { profile in
            visitedPageStore.pages(for: profile.id).contains { $0.host == host }
        }.count
    }

    private func matchesVisitedPageSiteFilter(_ profile: MuseProfile) -> Bool {
        guard let host = activeVisitedPageSiteHost else { return true }
        return visitedPageStore.pages(for: profile.id).contains { $0.host == host }
    }

    private var favoriteFilter: ProfileFavoriteFilter {
        ProfileFavoriteFilter(rawValue: storedFavoriteFilter) ?? .all
    }

    private var pinnedFilter: ProfilePinnedFilter {
        ProfilePinnedFilter(rawValue: storedPinnedFilter) ?? .all
    }

    private var lastOpenedFilter: ProfileLastOpenedFilter {
        ProfileLastOpenedFilter(rawValue: storedLastOpenedFilter) ?? .all
    }

    private var previewFilter: ProfilePreviewFilter {
        ProfilePreviewFilter(rawValue: storedPreviewFilter) ?? .all
    }

    private var visitedPagesFilter: ProfileVisitedPagesFilter {
        ProfileVisitedPagesFilter(rawValue: storedVisitedPagesFilter) ?? .all
    }

    private var lastVisitedFilter: ProfileLastVisitedFilter {
        ProfileLastVisitedFilter(rawValue: storedLastVisitedFilter) ?? .all
    }

    /// Matches accounts by when they last saved a visited page.
    private func matchesLastVisitedFilter(_ profile: MuseProfile) -> Bool {
        let newest = VisitedPageStore.shared.newestVisitedAt(for: profile.id)
        switch lastVisitedFilter {
        case .all:
            return true
        case .last7Days:
            guard let newest else { return false }
            return newest >= Date().addingTimeInterval(-7 * 24 * 60 * 60)
        case .last30Days:
            guard let newest else { return false }
            return newest >= Date().addingTimeInterval(-30 * 24 * 60 * 60)
        case .neverVisited:
            return newest == nil
        }
    }

    private func hasSavedNote(_ profile: MuseProfile) -> Bool {
        !profile.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func matchesNoteFilter(_ profile: MuseProfile) -> Bool {
        switch noteFilter {
        case .all:
            return true
        case .withNote:
            return hasSavedNote(profile)
        case .withoutNote:
            return !hasSavedNote(profile)
        }
    }

    /// True when the account holds at least one saved page in 最近访问.
    private func hasSavedVisitedPages(_ profile: MuseProfile) -> Bool {
        !VisitedPageStore.shared.pages(for: profile.id).isEmpty
    }

    private func matchesVisitedPagesFilter(_ profile: MuseProfile) -> Bool {
        switch visitedPagesFilter {
        case .all:
            return true
        case .withVisitedPages:
            return hasSavedVisitedPages(profile)
        case .withoutVisitedPages:
            return !hasSavedVisitedPages(profile)
        }
    }

    private func matchesLastOpenedFilter(_ profile: MuseProfile) -> Bool {
        switch lastOpenedFilter {
        case .all:
            return true
        case .last7Days:
            guard let lastOpenedAt = profile.lastOpenedAt else { return false }
            return lastOpenedAt >= Date().addingTimeInterval(-7 * 24 * 60 * 60)
        case .last30Days:
            guard let lastOpenedAt = profile.lastOpenedAt else { return false }
            return lastOpenedAt >= Date().addingTimeInterval(-30 * 24 * 60 * 60)
        case .neverOpened:
            return profile.lastOpenedAt == nil
        }
    }

    /// Accounts that actually hold a cached message and would lose it on clearing.
    private var cachedPreviewCount: Int {
        store.profiles.filter { $0.latestMessagePreview != nil }.count
    }

    private var archivedProfiles: [MuseProfile] {
        store.profiles.filter(\.isArchived)
    }

    private var unarchivedProfiles: [MuseProfile] {
        store.profiles.filter { !$0.isArchived }
    }

    private var archivedFilter: ProfileArchivedFilter {
        let saved = ProfileArchivedFilter(rawValue: storedArchivedFilter) ?? .active
        if saved == .archived, archivedProfiles.isEmpty { return .active }
        return saved
    }

    private func normalizeArchivedFilter() {
        let saved = ProfileArchivedFilter(rawValue: storedArchivedFilter) ?? .active
        if saved == .archived, archivedProfiles.isEmpty {
            storedArchivedFilter = ProfileArchivedFilter.active.rawValue
        }
    }

    /// How many accounts belong to the archive filter currently in use.
    private var scopedAccountCount: Int {
        archivedFilter == .archived ? archivedProfiles.count : unarchivedProfiles.count
    }

    /// True while any filter or the search narrows the account list.
    private var hasActiveFilters: Bool {
        archivedFilter != .active
            || selectedGroup != nil
            || favoriteFilter != .all
            || pinnedFilter != .all
            || activeSiteHost != nil
            || activeVisitedPageSiteHost != nil
            || previewFilter != .all
            || noteFilter != .all
            || lastOpenedFilter != .all
            || visitedPagesFilter != .all
            || lastVisitedFilter != .all
            || !normalizedSearchText.isEmpty
    }

    /// Clears every list filter and the search at once, leaving sorting, layout,
    /// pinned accounts, previews and the accounts themselves untouched.
    private func resetAllFilters() {
        Haptics.selectionChanged()
        storedArchivedFilter = ProfileArchivedFilter.active.rawValue
        storedSelectedGroup = ""
        storedFavoriteFilter = ProfileFavoriteFilter.all.rawValue
        storedPinnedFilter = ProfilePinnedFilter.all.rawValue
        storedSelectedSiteHost = ""
        storedVisitedSiteHost = ""
        storedPreviewFilter = ProfilePreviewFilter.all.rawValue
        noteFilter = ProfileNoteFilter.all
        storedLastOpenedFilter = ProfileLastOpenedFilter.all.rawValue
        storedVisitedPagesFilter = ProfileVisitedPagesFilter.all.rawValue
        storedLastVisitedFilter = ProfileLastVisitedFilter.all.rawValue
        if !searchText.isEmpty {
            closeSearch()
        }
    }

    private func normalizeSelectedSite() {
        guard !storedSelectedSiteHost.isEmpty, !siteHosts.contains(storedSelectedSiteHost) else { return }
        storedSelectedSiteHost = ""
    }

    private func workspaceCount(_ group: String) -> Int {
        store.profiles.filter { $0.group == group }.count
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cached message text is only searched while previews are revealed, so a
    /// masked preview is never revealed by matching a search.
    private func matchesCachedMessagePreview(_ profile: MuseProfile, query: String) -> Bool {
        guard areMessagePreviewsRevealed,
              !profile.isMessagePreviewHidden,
              let preview = profile.latestMessagePreview else {
            return false
        }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return preview.range(of: query, options: options) != nil
    }

    /// Saved visited page titles and addresses are searched exactly as they are
    /// kept in the account's 最近访问 list.
    private func matchesVisitedPages(_ profile: MuseProfile, query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return VisitedPageStore.shared.pages(for: profile.id).contains { page in
            page.displayTitle.range(of: query, options: options) != nil
                || page.address.range(of: query, options: options) != nil
        }
    }

    private func matchesPreviewFilter(_ profile: MuseProfile) -> Bool {
        switch previewFilter {
        case .all:
            return true
        case .withPreview:
            return hasVisiblePreview(profile)
        case .withoutPreview:
            return !hasVisiblePreview(profile)
        }
    }

    /// A preview counts only when it is cached and currently shown: the privacy
    /// toggle reveals previews and the profile's own preview switch is on.
    private func hasVisiblePreview(_ profile: MuseProfile) -> Bool {
        profile.latestMessagePreview != nil
            && areMessagePreviewsRevealed
            && !profile.isMessagePreviewHidden
    }

    /// The accounts in the current list that hold a cached preview.
    private var visiblePreviewCount: Int {
        visibleProfiles.filter { $0.latestMessagePreview != nil }.count
    }

    /// When the newest cached preview arrived, across every saved account.
    private var newestPreviewAt: Date? {
        store.profiles.compactMap(\.latestMessagePreviewUpdatedAt).max()
    }

    private var visibleProfiles: [MuseProfile] {
        let manualPositions = Dictionary(
            uniqueKeysWithValues: store.profiles.enumerated().map { ($0.element.id, $0.offset) }
        )
        let query = normalizedSearchText
        return store.profiles
            .filter { profile in
                (archivedFilter == .archived ? profile.isArchived : !profile.isArchived)
                    && (selectedGroup == nil || profile.group == selectedGroup)
                    && (favoriteFilter == .all || profile.isFavorite)
                    && (pinnedFilter == .all || profile.pinnedAt != nil)
                    && (activeSiteHost == nil || profile.siteHost == activeSiteHost)
                    && matchesVisitedPageSiteFilter(profile)
                    && matchesPreviewFilter(profile)
                    && matchesNoteFilter(profile)
                    && matchesVisitedPagesFilter(profile)
                    && matchesLastOpenedFilter(profile)
                    && matchesLastVisitedFilter(profile)
                    && (query.isEmpty
                        || profile.matchesSearch(query)
                        || matchesCachedMessagePreview(profile, query: query)
                        || matchesVisitedPages(profile, query: query))
            }
            .sorted { first, second in
                let firstPinned = first.pinnedAt != nil
                let secondPinned = second.pinnedAt != nil
                if firstPinned != secondPinned {
                    return firstPinned
                }
                if firstPinned, secondPinned {
                    let firstPinnedAt = first.pinnedAt ?? .distantPast
                    let secondPinnedAt = second.pinnedAt ?? .distantPast
                    if firstPinnedAt != secondPinnedAt {
                        return firstPinnedAt < secondPinnedAt
                    }
                }

                if sortOrder == .recentlyOpened {
                    switch (first.lastOpenedAt, second.lastOpenedAt) {
                    case let (.some(firstDate), .some(secondDate)) where firstDate != secondDate:
                        return firstDate > secondDate
                    case (.some, .none):
                        return true
                    case (.none, .some):
                        return false
                    default:
                        break
                    }
                }

                if first.isFavorite != second.isFavorite {
                    return first.isFavorite
                }

                switch sortOrder {
                case .name:
                    let comparison = first.name.localizedStandardCompare(second.name)
                    return reverseSortEnabled
                        ? comparison == .orderedDescending
                        : comparison == .orderedAscending
                case .workspace:
                    let firstGroup = first.group.trimmingCharacters(in: .whitespacesAndNewlines)
                    let secondGroup = second.group.trimmingCharacters(in: .whitespacesAndNewlines)
                    if firstGroup.isEmpty != secondGroup.isEmpty {
                        return !firstGroup.isEmpty
                    }
                    if !firstGroup.isEmpty {
                        let comparison = firstGroup.localizedStandardCompare(secondGroup)
                        if comparison != .orderedSame {
                            return reverseSortEnabled
                                ? comparison == .orderedDescending
                                : comparison == .orderedAscending
                        }
                    }
                    let nameComparison = first.name.localizedStandardCompare(second.name)
                    return reverseSortEnabled
                        ? nameComparison == .orderedDescending
                        : nameComparison == .orderedAscending
                case .site:
                    let comparison = first.siteHost.localizedStandardCompare(second.siteHost)
                    if comparison != .orderedSame {
                        return reverseSortEnabled
                            ? comparison == .orderedDescending
                            : comparison == .orderedAscending
                    }
                    let nameComparison = first.name.localizedStandardCompare(second.name)
                    return reverseSortEnabled
                        ? nameComparison == .orderedDescending
                        : nameComparison == .orderedAscending
                case .noteFirst:
                    let firstHasNote = !first.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let secondHasNote = !second.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if firstHasNote != secondHasNote {
                        return firstHasNote
                    }
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                case .recentlyOpened:
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                case .visitedPages:
                    switch (VisitedPageStore.shared.newestVisitedAt(for: first.id),
                            VisitedPageStore.shared.newestVisitedAt(for: second.id)) {
                    case let (.some(firstDate), .some(secondDate)) where firstDate != secondDate:
                        return firstDate > secondDate
                    case (.some, .none):
                        return true
                    case (.none, .some):
                        return false
                    default:
                        break
                    }
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                case .manual:
                    return manualPositions[first.id, default: 0] < manualPositions[second.id, default: 0]
                }
            }
    }

    /// The order the user arranged the groups in; groups it doesn't list follow
    /// alphabetically after the ones it does.
    private var savedGroupOrder: [String] {
        guard let data = storedGroupOrder.data(using: .utf8),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return names
    }

    private func saveGroupOrder(_ names: [String]) {
        guard let data = try? JSONEncoder().encode(names),
              let text = String(data: data, encoding: .utf8) else { return }
        storedGroupOrder = text
    }

    private func orderIndex(of group: String) -> Int? {
        savedGroupOrder.firstIndex(of: group)
    }

    private var renameGroupAlertIsPresented: Binding<Bool> {
        Binding(
            get: { groupToRename != nil },
            set: { isPresented in
                if !isPresented { groupToRename = nil }
            }
        )
    }

    private var collapsedWorkspaceGroups: Set<String> {
        guard let data = storedCollapsedWorkspaceGroups.data(using: .utf8),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(names)
    }

    private func saveCollapsedWorkspaceGroups(_ groups: Set<String>) {
        guard let data = try? JSONEncoder().encode(groups.sorted()),
              let text = String(data: data, encoding: .utf8) else { return }
        storedCollapsedWorkspaceGroups = text
    }

    /// Every workspace section currently known from the saved accounts.
    private var workspaceSectionNames: Set<String> {
        Set(store.profiles.map { $0.group.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    /// True only when every known workspace section is already collapsed.
    private var areAllWorkspaceSectionsCollapsed: Bool {
        let names = workspaceSectionNames
        return !names.isEmpty && names.isSubset(of: collapsedWorkspaceGroups)
    }

    private func setAllWorkspaceSectionsCollapsed(_ isCollapsed: Bool) {
        let names = workspaceSectionNames
        guard !names.isEmpty else { return }
        saveCollapsedWorkspaceGroups(isCollapsed ? names : [])
    }

    private func toggleWorkspaceExpansion(_ workspace: String) {
        var collapsed = collapsedWorkspaceGroups
        if collapsed.contains(workspace) {
            collapsed.remove(workspace)
        } else {
            collapsed.insert(workspace)
        }
        saveCollapsedWorkspaceGroups(collapsed)
    }

    private func beginRenamingGroup(_ workspace: String) {
        guard !workspace.isEmpty else { return }
        renamedGroupName = workspace
        groupToRename = workspace
    }

    private var workspaceSections: [WorkspaceProfileSection] {
        let profilesByWorkspace = Dictionary(grouping: visibleProfiles) {
            $0.group.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let order = savedGroupOrder
        return profilesByWorkspace.keys
            .sorted { first, second in
                if first.isEmpty != second.isEmpty {
                    return !first.isEmpty
                }
                let firstIndex = order.firstIndex(of: first)
                let secondIndex = order.firstIndex(of: second)
                if firstIndex != nil || secondIndex != nil {
                    switch (firstIndex, secondIndex) {
                    case let (.some(a), .some(b)):
                        return a < b
                    case (.some, .none):
                        return true
                    case (.none, .some):
                        return false
                    case (.none, .none):
                        break
                    }
                }
                return first.localizedStandardCompare(second) == .orderedAscending
            }
            .map { workspace in
                WorkspaceProfileSection(
                    workspace: workspace,
                    profiles: profilesByWorkspace[workspace] ?? []
                )
            }
    }

    var body: some View {
        Group {
            if isLocked {
                privacyLockScreen
            } else {
                accountList
            }
        }
        .task {
            Haptics.prepare()
            await restoreFromICloudIfNeeded()
            MusePagePool.shared.onPreviewCaptured = { profileID, text in
                store.updateLatestMessagePreview(profileID, text: text)
            }
            MusePagePool.shared.onLoginRequired = { profileID, needsReLogin in
                store.setNeedsReLogin(profileID, needsReLogin)
            }
            authenticateForLockIfNeeded()
            startSyncRetryMonitor()
            await automaticSyncOnLaunch()
        }
        .onChange(of: store.contentVersion) { _, _ in
            saveToICloud()
            scheduleUploadToSync()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            MusePagePool.shared.evictAllButActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            handleLeavingApp()
        }
        .onChange(of: batchFavoriteMessage) { _, message in
            guard message != nil else { return }
            Task {
                try? await Task.sleep(for: .seconds(2))
                withAnimation { batchFavoriteMessage = nil }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                handleLeavingApp()
            } else {
                handleReturningToApp()
                retryPendingUploadIfNeeded()
            }
        }
        .confirmationDialog(
            "清除全部消息预览？",
            isPresented: $isShowingClearPreviewsConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除 \(cachedPreviewCount) 个账号的消息预览", role: .destructive) {
                store.clearAllMessagePreviews()
                expandedPreviewIDs.removeAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这只会清除已缓存的最新消息和更新时间；账号名称、备注、工作区和收藏都会保留，Muse 登录会话也不会被清除。")
        }
        .sheet(isPresented: $isShowingShareSheet) {
            ActivityShareSheet(items: [shareSummaryText])
        }
        .alert("移动到工作区", isPresented: $isShowingMoveWorkspacePrompt) {
            TextField("工作区名称（可新建）", text: $moveWorkspaceName)
            Button("取消", role: .cancel) {
                moveWorkspaceName = ""
            }
            Button("移动") {
                applyBatchMove()
            }
            .disabled(moveWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("将所选的 \(selectedProfileIDs.count) 个账号移到该工作区，账号资料、消息预览和 Muse 会话都会保留。")
        }
        .alert("设置所选账号的网站", isPresented: $isShowingBatchWebsitePrompt) {
            TextField("自定义 https 地址", text: $batchWebsiteAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("设为 Muse") {
                applyBatchWebsite(MuseSite.defaultAddress)
            }
            Button("使用自定义地址") {
                applyBatchWebsite(batchWebsiteAddress)
            }
            Button("取消", role: .cancel) {
                batchWebsiteAddress = ""
            }
        } message: {
            Text("将所选的 \(selectedProfileIDs.count) 个账号设为 Muse 或同一个自定义 https 地址；名称、备注、工作区、收藏、头像、置顶状态、消息预览和 Muse 会话都会保留，留空或无效的地址不会改动任何账号。")
        }
        .alert("设置所选账号的备注", isPresented: $isShowingBatchNotePrompt) {
            TextField("私有备注", text: $batchNoteText)
            Button("取消", role: .cancel) {
                batchNoteText = ""
            }
            Button("设置") {
                applyBatchNote()
            }
            .disabled(batchNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("将所选的 \(selectedProfileIDs.count) 个账号设为同一条私有备注；名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
        }
    }

    private var autoLockDelay: PrivacyAutoLockDelay {
        PrivacyAutoLockDelay(rawValue: storedAutoLockDelay) ?? .immediate
    }

    private var isLocked: Bool {
        guard isPrivacyLockEnabled else { return false }
        guard isListUnlocked else { return true }
        if let leftAppAt, Date().timeIntervalSince(leftAppAt) >= autoLockDelay.seconds {
            return true
        }
        return false
    }

    /// Leaving the app either locks at once or starts the chosen delay; a delay keeps
    /// the list unlocked until its time has passed.
    private func handleLeavingApp() {
        saveToICloud()
        guard isPrivacyLockEnabled, isListUnlocked else { return }
        if autoLockDelay == .immediate {
            isListUnlocked = false
        } else if leftAppAt == nil {
            leftAppAt = Date()
        }
    }

    private func handleReturningToApp() {
        if let leftAppAt {
            if Date().timeIntervalSince(leftAppAt) >= autoLockDelay.seconds {
                isListUnlocked = false
            }
            self.leftAppAt = nil
        }
        store.expireStaleMessagePreviews()
        normalizeSelectedGroup()
        authenticateForLockIfNeeded()
    }

    private func authenticateForLockIfNeeded() {
        guard isPrivacyLockEnabled, !isListUnlocked, !isAuthenticatingForLock else { return }
        isAuthenticatingForLock = true
        Task {
            let unlocked = await ProfilePrivacyLock.authenticate()
            isAuthenticatingForLock = false
            if unlocked {
                isListUnlocked = true
            }
        }
    }

    private var privacyLockScreen: some View {
        ZStack {
            AmbientBackdrop()

            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.accentColor.opacity(0.34), .clear],
                                center: .center,
                                startRadius: 4,
                                endRadius: 72
                            )
                        )
                        .frame(width: 150, height: 150)
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.55), .white.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                        .frame(width: 108, height: 108)
                    Image(systemName: "lock.shield")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.white.opacity(0.92))
                }
                VStack(spacing: 6) {
                    Text("账号列表已锁定")
                        .font(.title3.weight(.semibold))
                    Text("解锁后才能查看账号名称、头像和消息预览。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button {
                    authenticateForLockIfNeeded()
                } label: {
                    Label("解锁", systemImage: "faceid")
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .shadow(color: Color.accentColor.opacity(0.45), radius: 16, x: 0, y: 6)
                .disabled(!ProfilePrivacyLock.isAvailable)
            }
            .padding(36)
            .background {
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 32, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.42), .white.opacity(0.06), .black.opacity(0.20)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    }
                    .shadow(color: .black.opacity(0.42), radius: 28, x: 0, y: 14)
            }
            .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var accountList: some View {
        AnyView(accountListExports)
    }

    private var accountListCollection: some View {
        Group {
            if store.profiles.isEmpty {
                emptyState
            } else {
                profileList
            }
        }
    }

    private var accountListRootModifiers: some View {
        AnyView(accountListCollection)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) {
                if isSearching, !isSelectingProfiles {
                    searchBar
                }
            }
            .safeAreaInset(edge: .bottom) {
                listBottomNotice
            }
                .toolbar {
                    accountListToolbar
                }
    }

    private var accountListNavigation: some View {
        NavigationStack(path: $navigationPath) {
            AnyView(accountListRootModifiers)
                .navigationDestination(for: UUID.self) { profileID in
                if let profile = store.profile(with: profileID) {
                    MuseAccountView(
                        profile: profile,
                        initialAddress: pendingVisitedAddress?.profileID == profileID
                            ? pendingVisitedAddress?.address
                            : nil,
                        onSessionViewClosed: { finishPendingSessionClear(profileID) }
                    )
                    .onAppear { store.markOpened(profileID) }
                } else {
                    ContentUnavailableView("账号不存在", systemImage: "person.crop.circle.badge.questionmark")
                }
            }
            .onAppear {
                normalizeSelectedGroup()
                normalizeSelectedSite()
                normalizeArchivedFilter()
            }
            .onChange(of: archivedProfiles.count) { _, _ in
                normalizeArchivedFilter()
            }
            .onChange(of: groups) { _, _ in
                normalizeSelectedGroup()
            }
            .onChange(of: siteHosts) { _, _ in
                normalizeSelectedSite()
            }
            .onChange(of: navigationPath) { previousPath, newPath in
                if newPath.isEmpty {
                    pendingVisitedAddress = nil
                }
                if !previousPath.isEmpty, newPath.isEmpty {
                    Haptics.accountClosed()
                    expandedPreviewIDs.removeAll()
                    expandedNoteIDs.removeAll()
                }
                // Returning to the list re-locks it, so the lock is not bypassed by navigating back.
                guard isPrivacyLockEnabled else { return }
                if !previousPath.isEmpty, newPath.isEmpty {
                    isListUnlocked = false
                    authenticateForLockIfNeeded()
                }
            }
            .onChange(of: visibleProfileIDs) { _, _ in
                expandedPreviewIDs.removeAll()
                expandedNoteIDs.removeAll()
            }
            .onChange(of: storedListLayout) { _, _ in
                expandedPreviewIDs.removeAll()
                expandedNoteIDs.removeAll()
            }
        }
    }

    private var accountListSheets: some View {
        AnyView(accountListNavigation)
            .sheet(isPresented: $isShowingEditor) {
            ProfileEditorView(profile: editorProfile) { name, note, group, avatarData, siteAddress in
                if let editorProfile {
                    store.update(
                        editorProfile.id,
                        name: name,
                        note: note,
                        group: group,
                        avatarData: avatarData,
                        siteAddress: siteAddress
                    )
                } else {
                    store.add(
                        name: name,
                        note: note,
                        group: group,
                        avatarData: avatarData,
                        siteAddress: siteAddress
                    )
                }
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            AccountListSettingsView(
                isGroupingByWorkspace: $isGroupingByWorkspace,
                areMessagePreviewsRevealed: $areMessagePreviewsRevealed,
                storedMessagePreviewLength: $storedMessagePreviewLength,
                isPrivacyLockEnabled: $isPrivacyLockEnabled,
                isPrivacyLockAvailable: ProfilePrivacyLock.isAvailable,
                accountsWithPreviewCount: visiblePreviewCount,
                newestPreviewAt: newestPreviewAt,
                accountProfiles: store.profiles,
                onClearAllNotes: { store.clearAllNotes() },
                onImportNotes: { entries in store.applyImportedNotes(entries) },
                onOpenVisitedPage: { profileID, address in
                    pendingVisitedAddress = PendingVisitedAddress(profileID: profileID, address: address)
                    isShowingSettings = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        if navigationPath.last != profileID {
                            navigationPath.append(profileID)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $isShowingWorkspaceManager) {
            WorkspaceManagerView(store: store)
        }
        .sheet(isPresented: $isShowingSyncSheet) {
            SyncAccountView(
                onUpload: { await uploadToSync() },
                onDownload: { await downloadFromSync() }
            )
        }
        .sheet(isPresented: $isShowingBackgroundSettings) {
            AccountListBackgroundSettingsView(store: backgroundStore)
        }
        .sheet(isPresented: $isShowingTintSettings) {
            AppTintSettingsView()
        }
        .alert("从云端恢复？", isPresented: $isShowingCloudRestoreConfirm) {
            Button("取消", role: .cancel) {
                pendingCloudRestore = nil
                syncStatusMessage = "已取消恢复，本地账号没有改动"
            }
            Button("恢复") {
                confirmCloudRestore()
            }
        } message: {
            Text(cloudRestoreSummary + "\n恢复前会在本地留一份当前账号的备份文件。")
        }
        .alert("本地账号变少了，要上传覆盖云端吗？", isPresented: $isShowingCloudUploadConfirm) {
            Button("取消", role: .cancel) {
                syncStatusMessage = "已取消上传，云端备份保持不变"
            }
            Button("上传") {
                Task { _ = await uploadToSync() }
            }
        } message: {
            Text("本地账号从 \(lastKnownProfileCount) 个变成 \(store.profileCount) 个，可能误删了账号。上传会用本地列表覆盖云端备份。")
        }
        .tint(AppTint(rawValue: appTintName)?.color ?? AppTint.purple.color)
        .overlay {
            if isHidingInSwitcher {
                ZStack {
                    Color(red: 0.045, green: 0.045, blue: 0.055)
                        .ignoresSafeArea()
                    VStack(spacing: 12) {
                        Image(systemName: "lock.fill")
                            .font(.title)
                            .foregroundStyle(.secondary)
                        Text("Muse Accounts")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
                .transition(.opacity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            isHidingInSwitcher = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            isHidingInSwitcher = false
        }
    }

    private var accountListMoreDialogs: some View {
        AnyView(accountListSheets)
            .confirmationDialog(
                "删除账号？",
            isPresented: $isShowingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除账号", role: .destructive) {
                if let profileToDelete {
                    store.delete(profileToDelete.id)
                    presentUndoNotice(for: [profileToDelete])
                }
                profileToDelete = nil
            }
            Button("取消", role: .cancel) {
                profileToDelete = nil
            }
        } message: {
            Text("这也会清除该账号独立保存的 Muse 登录会话。")
        }
        .confirmationDialog(
            "清除 \(profileToClearSession?.name ?? "") 的 Muse 会话？",
            isPresented: Binding(
                get: { profileToClearSession != nil },
                set: { isPresented in
                    if !isPresented {
                        profileToClearSession = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("清除会话", role: .destructive) {
                if let profile = profileToClearSession {
                    clearSession(for: profile)
                }
            }
            Button("取消", role: .cancel) {
                profileToClearSession = nil
            }
        } message: {
            Text("只会清除该账号保存的 Muse 网站数据，名称、备注、工作区和收藏状态都会保留。")
        }
        .confirmationDialog(
            "清除 \(profileToClearVisitedPages?.name ?? "") 的最近访问？",
            isPresented: Binding(
                get: { profileToClearVisitedPages != nil },
                set: { isPresented in
                    if !isPresented {
                        profileToClearVisitedPages = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("清除最近访问", role: .destructive) {
                if let profile = profileToClearVisitedPages {
                    VisitedPageStore.shared.clear(profileID: profile.id)
                }
                profileToClearVisitedPages = nil
            }
            Button("取消", role: .cancel) {
                profileToClearVisitedPages = nil
            }
        } message: {
            Text("只会清除该账号保存的最近访问页面；名称、备注、工作区、收藏、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
        }
        .alert(
            "编辑 \(profileToEditNote?.name ?? "") 的备注",
            isPresented: Binding(
                get: { profileToEditNote != nil },
                set: { isPresented in
                    if !isPresented {
                        profileToEditNote = nil
                        editNoteText = ""
                    }
                }
            )
        ) {
            TextField("私有备注", text: $editNoteText)
            Button("取消", role: .cancel) {
                profileToEditNote = nil
                editNoteText = ""
            }
            Button("保存") {
                if let profile = profileToEditNote {
                    store.setNote([profile.id], note: editNoteText)
                }
                profileToEditNote = nil
                editNoteText = ""
            }
            .disabled(editNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("只会修改该账号保存的私有备注；名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留，留空不会改动备注。")
        }
        .confirmationDialog(
            "清除 \(profileToClearNote?.name ?? "") 的备注？",
            isPresented: Binding(
                get: { profileToClearNote != nil },
                set: { isPresented in
                    if !isPresented {
                        profileToClearNote = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("清除备注", role: .destructive) {
                if let profile = profileToClearNote {
                    store.clearNotes([profile.id])
                    expandedNoteIDs.remove(profile.id)
                }
                profileToClearNote = nil
            }
            Button("取消", role: .cancel) {
                profileToClearNote = nil
            }
        } message: {
            Text("只会清除该账号保存的私有备注；名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
        }
    }

    private var accountListSelectionDialogs: some View {
        AnyView(accountListMoreDialogs)
        .confirmationDialog(
            "清除所选 \(selectedProfileIDs.count) 个账号的 Muse 会话？",
            isPresented: $isShowingBatchClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除会话", role: .destructive) {
                clearSessionsForSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除这些账号保存的 Muse 网站数据，名称、备注、工作区、收藏、头像、消息预览和最近打开时间都会保留。")
        }
        .confirmationDialog(
            "清除所有 \(store.profiles.count) 个账号的 Muse 会话？",
            isPresented: $isShowingClearAllSessionsConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除全部会话", role: .destructive) {
                clearAllSessions()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除每个账号保存的 Muse 网站数据；名称、备注、工作区、收藏、头像、置顶状态、消息预览和最近打开时间都会保留。")
        }
        .confirmationDialog(
            "删除所选的 \(selectedProfileIDs.count) 个账号？",
            isPresented: $isShowingBatchDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除账号", role: .destructive) {
                deleteSelectedProfiles()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这也会删除这些账号的 Muse 会话；其他账号和所有设置都会保留。")
        }
        .confirmationDialog(
            "清除所选 \(selectedProfileIDs.count) 个账号的消息预览？",
            isPresented: $isShowingBatchPreviewClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除预览", role: .destructive) {
                clearPreviewsForSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除这些账号已缓存的最新消息和更新时间；名称、备注、工作区、收藏、头像、置顶状态、最近打开时间和 Muse 会话都会保留。")
        }
        .confirmationDialog(
            "清除所选 \(selectedAccountsWithNoteCount) 个账号的备注？",
            isPresented: $isShowingBatchNoteClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除备注", role: .destructive) {
                clearNotesForSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除这些账号的私有备注；名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
        }
        .confirmationDialog(
            "清除所选 \(selectedAccountsWithVisitedPagesCount) 个账号的最近访问？",
            isPresented: $isShowingBatchVisitedClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除最近访问", role: .destructive) {
                clearVisitedPagesForSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除这些账号保存的最近访问页面；名称、备注、工作区、收藏、头像、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
        }
    }

    private var accountListExports: some View {
        AnyView(accountListSelectionDialogs)
        .fileExporter(
            isPresented: $isExportingBackup,
            document: backupDocument,
            contentType: .json,
            defaultFilename: backupExportFilename
        ) { result in
            if case let .failure(error) = result, !isUserCancellation(error) {
                presentBackupError(error)
            }
        }
        .fileExporter(
            isPresented: $isExportingNotes,
            document: notesExportDocument,
            contentType: .plainText,
            defaultFilename: notesExportFilename
        ) { _ in }
        .fileImporter(
            isPresented: $isImportingBackup,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false,
            onCompletion: importBackup
        )
        .sheet(isPresented: $isShowingImportPicker) {
            importWorkspacePicker
        }
        .alert("导入完成", isPresented: $isShowingImportSummary) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importSummary)
        }
        .alert("资料备份失败", isPresented: $isShowingBackupError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(backupErrorMessage)
        }
        .alert("重命名编组", isPresented: renameGroupAlertIsPresented) {
            TextField("编组名称", text: $renamedGroupName)
            Button("取消", role: .cancel) {
                groupToRename = nil
            }
            Button("保存") {
                if let groupToRename {
                    let newName = renamedGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !newName.isEmpty, newName != groupToRename {
                        var order = savedGroupOrder
                        if let index = order.firstIndex(of: groupToRename) {
                            order[index] = newName
                            saveGroupOrder(order)
                        }
                    }
                    store.renameGroup(groupToRename, to: renamedGroupName)
                }
                groupToRename = nil
            }
            .disabled(renamedGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("新名称会应用到该编组内的所有账号。")
        }
    }

    @ToolbarContentBuilder
    private var accountListToolbar: some ToolbarContent {
        if isSelectingProfiles {
            ToolbarItem(placement: .topBarLeading) {
                Button("完成") {
                    endSelection()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Text("已选 \(selectedProfileIDs.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("已选择 \(selectedProfileIDs.count) 个账号")
            }
        } else {
            ToolbarItemGroup(placement: .topBarLeading) {
                workspaceFilter
                searchToggleButton
                favoriteFilterMenu
                pinnedFilterMenu
                archivedFilterMenu
                siteFilterMenu
                visitedPageSiteFilterMenu
                previewFilterMenu
                noteFilterMenu
                lastOpenedFilterMenu
                visitedPagesFilterMenu
                lastVisitedFilterMenu
                layoutToggleButton
                resetFiltersButton
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                reverseSortButton
                sortMenu
                profileOptionsMenu
                if !isSelectingProfiles {
                    Text("\(visibleProfiles.count)/\(scopedAccountCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("已显示 \(visibleProfiles.count) 个，共 \(scopedAccountCount) 个账号")
                }
            }
        }
    }

    /// Lets the user choose which workspaces a backup brings in before anything is added.
    private var importWorkspacePicker: some View {
        NavigationStack {
            List {
                Section {
                    Text("新增 \(selectedImportMergePreview.added) 个、重复 \(selectedImportMergePreview.duplicates) 个")
                        .foregroundStyle(.secondary)
                    Toggle("覆盖重复账号", isOn: $importOverwritesDuplicates)
                        .disabled(selectedImportMergePreview.duplicates == 0)
                } footer: {
                    Text(importOverwritesDuplicates
                        ? "重复账号会用备份中的资料覆盖，其会话保持不变。"
                        : "重复账号会被跳过，不会新增重复账号。")
                }
                Section {
                    ForEach(importWorkspaceOptions, id: \.self) { workspace in
                        Button {
                            toggleImportWorkspace(workspace)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selectedImportWorkspaces.contains(workspace)
                                    ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selectedImportWorkspaces.contains(workspace)
                                        ? Color.accentColor : Color.secondary)
                                    .accessibilityHidden(true)
                                Text(workspace.isEmpty ? "未分组" : workspace)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(importWorkspaceCounts[workspace] ?? 0) 个账号")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            "\(workspace.isEmpty ? "未分组" : workspace)，\(importWorkspaceCounts[workspace] ?? 0) 个账号，\(selectedImportWorkspaces.contains(workspace) ? "已选择" : "未选择")"
                        )
                    }
                } header: {
                    Text("选择要导入的工作区（\(selectedImportProfiles.count) / \(pendingImportProfiles.count) 个账号）")
                } footer: {
                    Text("只会导入所选工作区中的账号，未选中的账号会被跳过；现有账号不会改动。")
                }
            }
            .navigationTitle("导入资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        isShowingImportPicker = false
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button(selectedImportWorkspaces.count == importWorkspaceOptions.count ? "取消全选" : "全选") {
                        toggleAllImportWorkspaces()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入 \(selectedImportProfiles.count) 个") {
                        confirmImport()
                    }
                    .disabled(selectedImportProfiles.isEmpty)
                }
            }
        }
    }

    private var profileList: some View {
        ScrollView {
            if visibleProfiles.isEmpty {
                ContentUnavailableView(
                    emptyListTitle,
                    systemImage: normalizedSearchText.isEmpty ? "person.crop.rectangle.stack" : "magnifyingglass",
                    description: Text(emptyListDescription)
                )
                .padding(.top, 32)
            } else {
                if sortOrder == .manual {
                    Text(
                        draggedProfileID == nil
                            ? "按住账号卡片拖动调整顺序；收藏账号始终排在前面。"
                            : "只能在同一收藏分组内拖动——收藏账号与非收藏账号之间无法互换位置。"
                    )
                    .font(.caption)
                    .foregroundStyle(draggedProfileID == nil ? Color.secondary : Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                }

                if isGroupingByWorkspace {
                    VStack(spacing: 12) {
                        ForEach(workspaceSections) { section in
                            workspaceSectionView(section)
                                .padding(.horizontal, 16)
                        }
                    }
                    .padding(.top, 12)
                } else {
                    profileCollection(visibleProfiles)
                        .padding(.horizontal, listLayout == .grid ? 16 : 0)
                        .padding(.top, 12)
                }
            }
        }
        .scrollIndicators(.hidden)
        .background {
            listBackground
        }
    }

    @ViewBuilder
    private var listBackground: some View {
        if let data = backgroundStore.imageData, let image = UIImage(data: data) {
            GeometryReader { geometry in
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()

                    LinearGradient(
                        colors: [Color.black.opacity(0.34), Color.black.opacity(0.54)],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    RadialGradient(
                        colors: [
                            Color(red: 0.26, green: 0.32, blue: 0.66).opacity(0.24),
                            Color(red: 0.10, green: 0.44, blue: 0.62).opacity(0.10),
                            .clear
                        ],
                        center: .top,
                        startRadius: 0,
                        endRadius: 480
                    )
                }
            }
            .ignoresSafeArea()
        } else {
            AmbientBackdrop()
        }
    }

    @ViewBuilder
    private func workspaceSectionView(_ section: WorkspaceProfileSection) -> some View {
        let isExpanded = !collapsedWorkspaceGroups.contains(section.workspace)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.80)) {
                        toggleWorkspaceExpansion(section.workspace)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Label(
                            section.title,
                            systemImage: section.workspace.isEmpty ? "tray" : "folder"
                        )
                        .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text("\(section.profiles.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.08), in: Capsule())
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.24), .white.opacity(0.05), .black.opacity(0.18)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    }
                    .shadow(color: .black.opacity(0.24), radius: 12, x: 0, y: 5)
            }

            if isExpanded {
                profileCollection(section.profiles)
                    .padding(.top, 12)
            }
        }
        .onDrop(of: [UTType.text], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let uuidString = object as? String, let id = UUID(uuidString: uuidString) else { return }
                DispatchQueue.main.async {
                    store.setGroup([id], group: section.workspace)
                }
            }
            return true
        }
    }

    /// A stable per-card number, so each card's glint and entrance can run on its
    /// own timing instead of moving together.
    private func cardSeed(_ profile: MuseProfile) -> Int {
        profile.id.uuidString.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
    }

    private func profileCard(_ profile: MuseProfile) -> some View {
        let seed = cardSeed(profile)
        let isSelected = selectedProfileIDs.contains(profile.id)
        let isDragged = draggedProfileID == profile.id
        let card = profileRow(profile)
            .padding(.vertical, 10)
            .glassSurface(
                shimmerSeed: seed,
                glow: isSelected ? Color.accentColor : nil
            )
            .scaleEffect(isDragged ? 1.035 : 1)
            .padding(.horizontal, 16)
            .animatedCardAppear(delay: Double(seed % 8) * 0.045)
            .animation(.spring(response: 0.36, dampingFraction: 0.74), value: isDragged)
        return Group {
            if isGroupingByWorkspace, sortOrder != .manual, !isSelectingProfiles {
                card.onDrag { NSItemProvider(object: profile.id.uuidString as NSString) }
            } else {
                card
            }
        }
    }

    @ViewBuilder
    private func profileCollection(_ profiles: [MuseProfile]) -> some View {
        switch listLayout {
        case .list:
            VStack(spacing: 12) {
                ForEach(profiles, id: \.id) { profile in
                    profileCard(profile)
                }
            }
        case .grid:
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12)
                ],
                spacing: 12
            ) {
                ForEach(profiles, id: \.id) { profile in
                    profileTile(profile)
                }
            }
        }
    }

    @ViewBuilder
    private func profileTile(_ profile: MuseProfile) -> some View {
        if sortOrder == .manual, !isSelectingProfiles {
            profileTileContent(profile)
                .scaleEffect(draggedProfileID == profile.id ? 1.04 : 1)
                .animation(.spring(response: 0.36, dampingFraction: 0.74), value: draggedProfileID == profile.id)
                .onDrag {
                    draggedProfileID = profile.id
                    return NSItemProvider(object: profile.id.uuidString as NSString)
                }
                .onDrop(
                    of: [UTType.text],
                    delegate: ProfileReorderDropDelegate(
                        targetID: profile.id,
                        targetIsFavorite: profile.isFavorite,
                        store: store,
                        draggedProfileID: $draggedProfileID
                    )
                )
        } else if isGroupingByWorkspace, !isSelectingProfiles {
            profileTileContent(profile)
                .animatedCardAppear(delay: Double(cardSeed(profile) % 8) * 0.045)
                .scaleEffect(draggedProfileID == profile.id ? 1.04 : 1)
                .animation(.spring(response: 0.36, dampingFraction: 0.74), value: draggedProfileID == profile.id)
                .onDrag { NSItemProvider(object: profile.id.uuidString as NSString) }
        } else {
            profileTileContent(profile)
                .animatedCardAppear(delay: Double(cardSeed(profile) % 8) * 0.045)
        }
    }

    private func profileTileContent(_ profile: MuseProfile) -> some View {
        let isSelected = selectedProfileIDs.contains(profile.id)
        return ZStack(alignment: .topLeading) {
            Button {
                if isSelectingProfiles {
                    toggleSelection(of: profile)
                } else {
                    Haptics.accountOpened()
                    pendingVisitedAddress = nil
                    navigationPath.append(profile.id)
                }
            } label: {
                VStack(spacing: 10) {
                    ZStack(alignment: .topTrailing) {
                        ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 96)
                        if !isSelectingProfiles {
                            Button {
                                store.toggleFavorite(profile.id)
                                Haptics.accountOpened()
                            } label: {
                                Image(systemName: profile.isFavorite ? "star.fill" : "star")
                                    .font(.caption)
                                    .foregroundStyle(profile.isFavorite ? .yellow : .secondary)
                                    .padding(4)
                                    .floatingCircle(tint: profile.isFavorite ? .yellow : .white)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(profile.isFavorite ? "取消收藏" : "收藏")
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if navigationPath.last == profile.id {
                            Circle()
                                .fill(.green)
                                .frame(width: 14, height: 14)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                                .shadow(color: .green.opacity(0.65), radius: 8, x: 0, y: 0)
                                .padding(3)
                                .accessibilityLabel("正在使用")
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if isSelectingProfiles {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                .padding(4)
                                .accessibilityHidden(true)
                        } else if hasSavedVisitedPages(profile) {
                            Image(systemName: "clock")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(4)
                                .floatingCircle()
                                .accessibilityLabel("有最近访问页面")
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if !isSelectingProfiles, hasSavedNote(profile) {
                            Image(systemName: "note.text")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(4)
                                .floatingCircle()
                                .accessibilityLabel("有备注")
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !isSelectingProfiles, profile.needsReLogin {
                            Image(systemName: "person.crop.circle.badge.exclamationmark")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .padding(4)
                                .floatingCircle()
                                .accessibilityLabel("需重新登录")
                        }
                    }

                    Text(profile.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .multilineTextAlignment(.center)

                    ProfileTileNoteLine(
                        profile: profile,
                        isExpanded: expandedNoteIDs.contains(profile.id),
                        onToggleExpansion: { toggleNoteExpansion(profile) },
                        alignment: .center
                    )

                    if !profile.isMuseSite {
                        Label(profile.siteHost, systemImage: "globe")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityLabel("网站：\(profile.siteHost)")
                    }

                    ProfilePreviewLine(
                        profile: profile,
                        areMessagePreviewsRevealed: areMessagePreviewsRevealed,
                        isExpanded: expandedPreviewIDs.contains(profile.id),
                        onToggleExpansion: { togglePreviewExpansion(profile) }
                    )

                    if let updatedAt = profile.latestMessagePreviewUpdatedAt {
                        Text("预览更新时间：\(updatedAt, style: .relative)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    } else if profile.latestMessagePreview != nil {
                        Text("预览更新时间未知")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
                .glassSurface(
                    shimmerSeed: cardSeed(profile),
                    glow: isSelected ? Color.accentColor : nil
                )
            }
            .buttonStyle(SoftPressStyle())
            .accessibilityLabel("\(profile.name)，\(isSelected ? "已选择" : "未选择")")
            .accessibilityHint(isSelectingProfiles ? "" : "在此账号独立的 Muse 会话中打开")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            // A tile's own pin, matching the list's actions menu: filling it pins
            // the account to the top, tapping it again unpins.
            if !isSelectingProfiles {
                Button {
                    store.togglePin(profile.id)
                    Haptics.accountOpened()
                } label: {
                    Image(systemName: profile.pinnedAt != nil ? "pin.fill" : "pin")
                        .font(.caption)
                        .foregroundStyle(profile.pinnedAt != nil ? Color.orange : Color.secondary)
                        .padding(7)
                        .floatingCircle(tint: profile.pinnedAt != nil ? .orange : .white)
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel(profile.pinnedAt != nil ? "取消置顶" : "置顶")
            }

            if !isSelectingProfiles {
                HStack {
                    Spacer()
                    Button {
                        Haptics.buttonTap()
                        editNoteText = profile.note
                        profileToEditNote = profile
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(7)
                            .floatingCircle()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑备注")
                }
                .padding(8)
            }
        }
        .contextMenu {
            if !isSelectingProfiles {
                profileActionMenuItems(profile)
            }
        }
    }

    private var emptyListTitle: String {
        if !normalizedSearchText.isEmpty {
            return "没有匹配的账号"
        }
        if archivedFilter == .archived {
            return "暂无已归档账号"
        }
        return favoriteFilter == .favorites
            ? (selectedGroup == nil ? "暂无收藏账号" : "当前工作区暂无收藏账号")
            : "当前工作区暂无账号"
    }

    private var emptyListDescription: String {
        if !normalizedSearchText.isEmpty {
            return "换一个名称、备注或消息里的词试试。"
        }
        if archivedFilter == .archived {
            return "归档的账号会显示在这里。"
        }
        return favoriteFilter == .favorites
            ? "收藏的账号会显示在这里。"
            : "添加账号或切换工作区。"
    }

    private func workspaceExpansionBinding(for workspace: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedWorkspaceGroups.contains(workspace) },
            set: { isExpanded in
                var collapsed = collapsedWorkspaceGroups
                if isExpanded {
                    collapsed.remove(workspace)
                } else {
                    collapsed.insert(workspace)
                }
                saveCollapsedWorkspaceGroups(collapsed)
            }
        )
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("还没有账号", systemImage: "person.crop.rectangle.stack")
        } description: {
            Text("添加账号资料后，在每个独立的 Muse 会话中登录。")
        } actions: {
            Button {
                presentEditor(for: nil)
            } label: {
                Label("添加第一个账号", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .shadow(color: Color.accentColor.opacity(0.40), radius: 14, x: 0, y: 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            AmbientBackdrop()
        }
    }

    private var workspaceFilter: some View {
        Menu {
            Button {
                storedSelectedGroup = ""
            } label: {
                if selectedGroup == nil {
                    Label("全部工作区（\(store.profiles.count)）", systemImage: "checkmark")
                } else {
                    Text("全部工作区（\(store.profiles.count)）")
                }
            }

            if !groups.isEmpty {
                Divider()
                ForEach(groups, id: \.self) { group in
                    Button {
                        Haptics.selectionChanged()
                        storedSelectedGroup = group
                    } label: {
                        let title = "\(group)（\(workspaceCount(group))）"
                        if selectedGroup == group {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }

            Divider()
            Button {
                isShowingWorkspaceManager = true
            } label: {
                Label("管理工作区", systemImage: "folder.badge.gearshape")
            }
        } label: {
            Label(selectedGroup ?? "工作区", systemImage: "folder")
        }
        .accessibilityLabel("按工作区筛选")
    }

    private var siteFilterMenu: some View {
        Menu {
            Button {
                storedSelectedSiteHost = ""
            } label: {
                if activeSiteHost == nil {
                    Label("全部网站", systemImage: "checkmark")
                } else {
                    Text("全部网站")
                }
            }

            if !siteHosts.isEmpty {
                Divider()
                ForEach(siteHosts, id: \.self) { host in
                    Button {
                        storedSelectedSiteHost = host
                    } label: {
                        let title = "\(host)（\(siteCount(host))）"
                        if activeSiteHost == host {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "globe")
                .foregroundStyle(activeSiteHost == nil ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按网站筛选：\(activeSiteHost ?? "全部网站")")
    }

    private var visitedPageSiteFilterMenu: some View {
        Menu {
            Button {
                storedVisitedSiteHost = ""
            } label: {
                if activeVisitedPageSiteHost == nil {
                    Label("全部网站", systemImage: "checkmark")
                } else {
                    Text("全部网站")
                }
            }

            if !visitedPageSiteHosts.isEmpty {
                Divider()
                ForEach(visitedPageSiteHosts, id: \.self) { host in
                    Button {
                        storedVisitedSiteHost = host
                    } label: {
                        let title = "\(host)（\(visitedPageSiteAccountCount(host))）"
                        if activeVisitedPageSiteHost == host {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "network")
                .foregroundStyle(activeVisitedPageSiteHost == nil ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按最近访问页面网站筛选：\(activeVisitedPageSiteHost ?? "全部网站")")
    }

    private var previewFilterMenu: some View {
        Menu {
            ForEach(ProfilePreviewFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    storedPreviewFilter = filter.rawValue
                } label: {
                    if previewFilter == filter {
                        Label(filter.title, systemImage: "checkmark")
                    } else {
                        Text(filter.title)
                    }
                }
            }
        } label: {
            Image(systemName: previewFilter == .all ? "text.bubble" : "text.bubble.fill")
                .foregroundStyle(previewFilter == .all ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按消息预览筛选：\(previewFilter.title)")
    }

    private var noteFilterMenu: some View {
        Menu {
            ForEach(ProfileNoteFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    noteFilter = filter
                } label: {
                    if noteFilter == filter {
                        Label(filter.title, systemImage: "checkmark")
                    } else {
                        Text(filter.title)
                    }
                }
            }
        } label: {
            Image(systemName: noteFilter == .all ? "note.text" : "note.text.badge.plus")
                .foregroundStyle(noteFilter == .all ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按备注筛选：\(noteFilter.title)")
    }

    private var lastOpenedFilterMenu: some View {
        Menu {
            ForEach(ProfileLastOpenedFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    storedLastOpenedFilter = filter.rawValue
                } label: {
                    if lastOpenedFilter == filter {
                        Label(filter.title, systemImage: "checkmark")
                    } else {
                        Text(filter.title)
                    }
                }
            }
        } label: {
            Image(systemName: "clock")
                .foregroundStyle(lastOpenedFilter == .all ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按最近打开筛选：\(lastOpenedFilter.title)")
    }

    private var visitedPagesFilterMenu: some View {
        Menu {
            ForEach(ProfileVisitedPagesFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    storedVisitedPagesFilter = filter.rawValue
                } label: {
                    if visitedPagesFilter == filter {
                        Label(filter.title, systemImage: "checkmark")
                    } else {
                        Text(filter.title)
                    }
                }
            }
        } label: {
            Image(systemName: visitedPagesFilter == .all ? "clock.arrow.circlepath" : "clock.fill")
                .foregroundStyle(visitedPagesFilter == .all ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按最近访问筛选：\(visitedPagesFilter.title)")
    }

    private var lastVisitedFilterMenu: some View {
        Menu {
            ForEach(ProfileLastVisitedFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    storedLastVisitedFilter = filter.rawValue
                } label: {
                    if lastVisitedFilter == filter {
                        Label(filter.title, systemImage: "checkmark")
                    } else {
                        Text(filter.title)
                    }
                }
            }
        } label: {
            Image(systemName: lastVisitedFilter == .all ? "hourglass" : "hourglass.circle.fill")
                .foregroundStyle(lastVisitedFilter == .all ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按最近访问时间筛选：\(lastVisitedFilter.title)")
    }

    private var layoutToggleButton: some View {
        Button {
            Haptics.selectionChanged()
            withAnimation(.easeInOut(duration: 0.25)) {
                storedListLayout = (listLayout == .list ? ProfileListLayout.grid : .list).rawValue
            }
        } label: {
            Image(systemName: listLayout.toggleIcon)
        }
        .accessibilityLabel(listLayout.toggleTitle)
    }

    private var resetFiltersButton: some View {
        Button {
            resetAllFilters()
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .disabled(!hasActiveFilters)
        .accessibilityLabel("清除全部筛选")
    }

    /// The search field lives behind a toolbar button rather than taking over the home
    /// screen, so the account list keeps its full height until search is actually used.
    private var searchToggleButton: some View {
        Button {
            if isSearching {
                closeSearch()
            } else {
                withAnimation(.spring(response: 0.40, dampingFraction: 0.86)) {
                    isSearching = true
                }
                isSearchFieldFocused = true
            }
        } label: {
            Image(systemName: isSearching ? "xmark" : "magnifyingglass")
        }
        .accessibilityLabel(isSearching ? "关闭搜索" : "搜索账号")
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote)
                    .foregroundStyle(isSearchFieldFocused ? Color.accentColor : Color.secondary)
                TextField("搜索名称、备注、工作区或消息", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isSearchFieldFocused)
                    .onSubmit { isSearchFieldFocused = false }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("清除搜索内容")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: isSearchFieldFocused
                                ? [Color.accentColor.opacity(0.85), Color.accentColor.opacity(0.22)]
                                : [.white.opacity(0.32), .white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .shadow(
                color: isSearchFieldFocused ? Color.accentColor.opacity(0.35) : .black.opacity(0.28),
                radius: isSearchFieldFocused ? 14 : 8,
                x: 0,
                y: 4
            )

            if !normalizedSearchText.isEmpty {
                Text("\(visibleProfiles.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .floatingCapsule()
                    .accessibilityLabel("\(visibleProfiles.count) 个结果")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func closeSearch() {
        isSearchFieldFocused = false
        searchText = ""
        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
            isSearching = false
        }
    }

    private var favoriteFilterMenu: some View {
        Menu {
            ForEach(ProfileFavoriteFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    storedFavoriteFilter = filter.rawValue
                } label: {
                    if favoriteFilter == filter {
                        Label(filter.title, systemImage: "checkmark")
                    } else {
                        Text(filter.title)
                    }
                }
            }
        } label: {
            Image(systemName: favoriteFilter == .favorites ? "star.fill" : "star")
                .foregroundStyle(favoriteFilter == .favorites ? .yellow : .primary)
        }
        .accessibilityLabel("收藏筛选：\(favoriteFilter.title)")
    }

    private var pinnedFilterMenu: some View {
        Menu {
            ForEach(ProfilePinnedFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    storedPinnedFilter = filter.rawValue
                } label: {
                    if pinnedFilter == filter {
                        Label(filter.title, systemImage: "checkmark")
                    } else {
                        Text(filter.title)
                    }
                }
            }
        } label: {
            Image(systemName: pinnedFilter == .pinned ? "pin.fill" : "pin")
                .foregroundStyle(pinnedFilter == .pinned ? Color.accentColor : Color.primary)
        }
        .accessibilityLabel("置顶筛选：\(pinnedFilter.title)")
    }

    private var archivedFilterMenu: some View {
        Menu {
            ForEach(ProfileArchivedFilter.allCases) { filter in
                Button {
                    Haptics.selectionChanged()
                    storedArchivedFilter = filter.rawValue
                    normalizeArchivedFilter()
                } label: {
                    let count = filter == .archived ? archivedProfiles.count : unarchivedProfiles.count
                    let title = "\(filter.title)（\(count)）"
                    if archivedFilter == filter {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            Image(systemName: archivedFilter == .archived ? "archivebox.fill" : "archivebox")
                .foregroundStyle(archivedFilter == .archived ? Color.accentColor : Color.primary)
        }
        .accessibilityLabel("按归档筛选：\(archivedFilter.title)，共 \(scopedAccountCount) 个账号")
    }

    private var reverseSortButton: some View {
        Button {
            Haptics.selectionChanged()
            storedReverseSort.toggle()
        } label: {
            Image(systemName: reverseSortEnabled
                ? "arrow.up.arrow.down.circle.fill"
                : "arrow.up.arrow.down.circle")
                .foregroundStyle(reverseSortEnabled ? Color.accentColor : Color.primary)
        }
        .accessibilityLabel(reverseSortEnabled ? "反向排序：已开启" : "反向排序：已关闭")
        .accessibilityHint("切换名称、工作区和网站排序的方向")
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ProfileSortOrder.allCases) { order in
                Button {
                    Haptics.selectionChanged()
                    storedSortOrder = order.rawValue
                } label: {
                    if sortOrder == order {
                        Label(order.title, systemImage: "checkmark")
                    } else {
                        Text(order.title)
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("排序方式：\(sortOrder.title)")
    }

    private var profileOptionsMenu: some View {
        Menu {
            Button {
                Haptics.buttonTap()
                presentEditor(for: nil)
            } label: {
                Label("添加账号", systemImage: "plus")
            }
            Button {
                Haptics.buttonTap()
                withAnimation(.easeInOut(duration: 0.25)) {
                    storedListLayout = (listLayout == .list ? ProfileListLayout.grid : .list).rawValue
                }
            } label: {
                Label(listLayout.toggleTitle, systemImage: listLayout.toggleIcon)
            }
            Button {
                Haptics.buttonTap()
                withAnimation(.easeInOut(duration: 0.25)) {
                    isGroupingByWorkspace.toggle()
                }
            } label: {
                Label(
                    isGroupingByWorkspace ? "取消按编组分类" : "按编组分类",
                    systemImage: isGroupingByWorkspace ? "folder.badge.minus" : "folder.badge.plus"
                )
            }
            Button {
                Haptics.buttonTap()
                let shouldExpand = areAllWorkspaceSectionsCollapsed
                withAnimation(.easeInOut(duration: 0.2)) {
                    setAllWorkspaceSectionsCollapsed(!shouldExpand)
                }
            } label: {
                Label(
                    areAllWorkspaceSectionsCollapsed ? "全部展开" : "全部折叠",
                    systemImage: areAllWorkspaceSectionsCollapsed ? "chevron.down" : "chevron.up"
                )
            }
            .disabled(workspaceSectionNames.isEmpty)
            Button {
                Haptics.buttonTap()
                isShowingWorkspaceManager = true
            } label: {
                Label("管理编组", systemImage: "folder.badge.gearshape")
            }
            Divider()
            Button {
                Haptics.buttonTap()
                isShowingSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            Divider()
            Button {
                Haptics.buttonTap()
                beginSelection()
            } label: {
                Label("多选账号", systemImage: "checkmark.circle")
            }
            Divider()
            Button(role: .destructive) {
                Haptics.buttonTap()
                isShowingClearPreviewsConfirmation = true
            } label: {
                Label("清除全部消息预览", systemImage: "eraser")
            }
            Button {
            } label: {
                Label("当前列表有预览：\(visiblePreviewCount) 个账号", systemImage: "text.bubble")
            }
            .disabled(true)
            Button {
            } label: {
                Label("当前列表有备注：\(visibleAccountsWithNoteCount) 个账号", systemImage: "note.text")
            }
            .disabled(true)
            Divider()
            Button {
                Haptics.buttonTap()
                isShowingBackgroundSettings = true
            } label: {
                Label("列表背景", systemImage: "photo")
            }
            Button {
                Haptics.buttonTap()
                isShowingTintSettings = true
            } label: {
                Label("色调", systemImage: "paintpalette")
            }
            Divider()
            Button {
                Haptics.buttonTap()
                prepareBackupExport()
            } label: {
                Label("导出资料", systemImage: "square.and.arrow.up")
            }
            Button {
                Haptics.buttonTap()
                prepareVisibleListExport()
            } label: {
                Label("导出当前列表", systemImage: "line.3.horizontal.decrease.circle")
            }
            Button {
                Haptics.buttonTap()
                prepareVisibleNotesExport()
            } label: {
                Label("导出当前列表备注", systemImage: "square.and.arrow.up")
            }
            .disabled(visibleAccountsWithNoteCount == 0)
            Button {
                Haptics.buttonTap()
                shareVisibleNotes()
            } label: {
                Label("分享当前列表备注", systemImage: "square.and.arrow.up")
            }
            .disabled(visibleAccountsWithNoteCount == 0)
            Button {
                Haptics.buttonTap()
                shareVisibleList()
            } label: {
                Label("分享当前列表", systemImage: "square.and.arrow.up.on.square")
            }
            Button {
                Haptics.buttonTap()
                UIPasteboard.general.string = visibleListText
            } label: {
                Label("复制当前列表", systemImage: "list.bullet.clipboard")
            }
            Button {
                Haptics.buttonTap()
                isShowingSyncSheet = true
            } label: {
                Label(
                    SyncClient.storedEmail().map { "云同步（\($0)）" } ?? "云同步",
                    systemImage: "arrow.triangle.2.circlepath.icloud"
                )
            }
            Button {
                Haptics.buttonTap()
                saveToICloud()
                if ICloudBackup.isAvailable {
                    batchFavoriteMessage = "已备份到 iCloud"
                } else {
                    batchFavoriteMessage = KeychainBackup.load() != nil
                        ? "已备份到本机钥匙串"
                        : "备份失败"
                }
            } label: {
                Label("备份到 iCloud", systemImage: "icloud.and.arrow.up")
            }
            Button {
                guard let contents = ICloudBackup.load() ?? KeychainBackup.load(), !contents.profiles.isEmpty else {
                    batchFavoriteMessage = "还没有备份"
                    return
                }
                let restored = contents.profiles.map { original in
                    MuseProfile(
                        id: UUID(),
                        name: original.name,
                        note: original.note,
                        group: original.group,
                        isFavorite: original.isFavorite,
                        hasBeenOpened: original.hasBeenOpened,
                        lastOpenedAt: original.lastOpenedAt,
                        avatarData: original.avatarData,
                        latestMessagePreview: original.latestMessagePreview,
                        latestMessagePreviewUpdatedAt: original.latestMessagePreviewUpdatedAt,
                        isMessagePreviewHidden: original.isMessagePreviewHidden,
                        siteAddress: original.siteAddress,
                        pinnedAt: original.pinnedAt,
                        isArchived: original.isArchived
                    )
                }
                store.appendImportedProfiles(restored)
                if let settings = contents.settings { applyImportedSettings(settings) }
                restoreCloudVisitedPages(contents, profiles: restored)
                batchFavoriteMessage = "已从备份恢复 \(contents.profiles.count) 个账号"
            } label: {
                Label("从 iCloud 恢复", systemImage: "icloud.and.arrow.down")
            }
            Button {
                isImportingBackup = true
            } label: {
                Label("导入资料", systemImage: "square.and.arrow.down")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("更多选项")
    }

    /// Runs an option after the panel has closed, so a sheet or dialog it opens
    /// does not collide with the panel still being on screen.
    private func runAfterOptionsDismiss(_ action: @escaping () -> Void) {
        isShowingProfileOptions = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
    }

    private func optionButton(
        _ title: String,
        _ icon: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: destructive ? .destructive : nil, action: {
            Haptics.buttonTap()
            action()
        }) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var profileOptionsPanel: some View {
        ScrollView {
            VStack(spacing: 0) {
                optionButton("添加账号", "plus") {
                    runAfterOptionsDismiss { presentEditor(for: nil) }
                }
                Divider()
                optionButton(listLayout.toggleTitle, listLayout.toggleIcon) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        storedListLayout = (listLayout == .list ? ProfileListLayout.grid : .list).rawValue
                    }
                    isShowingProfileOptions = false
                }
                Divider()
                optionButton(
                    isGroupingByWorkspace ? "取消按编组分类" : "按编组分类",
                    isGroupingByWorkspace ? "folder.badge.minus" : "folder.badge.plus"
                ) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isGroupingByWorkspace.toggle()
                    }
                    isShowingProfileOptions = false
                }
                Divider()
                optionButton("管理编组", "folder.badge.gearshape") {
                    runAfterOptionsDismiss { isShowingWorkspaceManager = true }
                }
                Divider()
                optionButton("设置", "gearshape") {
                    runAfterOptionsDismiss { isShowingSettings = true }
                }
                Divider()
                optionButton("多选账号", "checkmark.circle") {
                    runAfterOptionsDismiss { beginSelection() }
                }
                Divider()
                optionButton("清除全部消息预览", "eraser", destructive: true) {
                    runAfterOptionsDismiss { isShowingClearPreviewsConfirmation = true }
                }
                Divider()
                optionButton("列表背景", "photo") {
                    runAfterOptionsDismiss { isShowingBackgroundSettings = true }
                }
                optionButton("色调", "paintpalette") {
                    runAfterOptionsDismiss { isShowingTintSettings = true }
                }
                Divider()
                optionButton("导出资料", "square.and.arrow.up") {
                    runAfterOptionsDismiss { prepareBackupExport() }
                }
                Divider()
                optionButton("导出当前列表", "line.3.horizontal.decrease.circle") {
                    runAfterOptionsDismiss { prepareVisibleListExport() }
                }
                Divider()
                optionButton("导出当前列表备注", "square.and.arrow.up") {
                    runAfterOptionsDismiss { prepareVisibleNotesExport() }
                }
                .disabled(visibleAccountsWithNoteCount == 0)
                Divider()
                optionButton("分享当前列表备注", "square.and.arrow.up") {
                    runAfterOptionsDismiss { shareVisibleNotes() }
                }
                .disabled(visibleAccountsWithNoteCount == 0)
                Divider()
                optionButton("分享当前列表", "square.and.arrow.up.on.square") {
                    runAfterOptionsDismiss { shareVisibleList() }
                }
                Divider()
                optionButton("复制当前列表", "list.bullet.clipboard") {
                    UIPasteboard.general.string = visibleListText
                    isShowingProfileOptions = false
                }
                Divider()
                optionButton(
                    SyncClient.storedEmail().map { "云同步（\($0)）" } ?? "云同步",
                    "arrow.triangle.2.circlepath.icloud"
                ) {
                    runAfterOptionsDismiss { isShowingSyncSheet = true }
                }
                Divider()
                optionButton("备份到 iCloud", "icloud.and.arrow.up") {
                    saveToICloud()
                    if ICloudBackup.isAvailable {
                        batchFavoriteMessage = "已备份到 iCloud"
                    } else {
                        batchFavoriteMessage = KeychainBackup.load() != nil
                            ? "已备份到本机钥匙串"
                            : "备份失败"
                    }
                    isShowingProfileOptions = false
                }
                Divider()
                optionButton("从 iCloud 恢复", "icloud.and.arrow.down") {
                    guard let contents = ICloudBackup.load() ?? KeychainBackup.load(), !contents.profiles.isEmpty else {
                        batchFavoriteMessage = "还没有备份"
                        isShowingProfileOptions = false
                        return
                    }
                    let restored = contents.profiles.map { original in
                        MuseProfile(
                            id: UUID(),
                            name: original.name,
                            note: original.note,
                            group: original.group,
                            isFavorite: original.isFavorite,
                            hasBeenOpened: original.hasBeenOpened,
                            lastOpenedAt: original.lastOpenedAt,
                            avatarData: original.avatarData,
                            latestMessagePreview: original.latestMessagePreview,
                            latestMessagePreviewUpdatedAt: original.latestMessagePreviewUpdatedAt,
                            isMessagePreviewHidden: original.isMessagePreviewHidden,
                            siteAddress: original.siteAddress,
                            pinnedAt: original.pinnedAt,
                            isArchived: original.isArchived
                        )
                    }
                    store.appendImportedProfiles(restored)
                    if let settings = contents.settings { applyImportedSettings(settings) }
                    restoreCloudVisitedPages(contents, profiles: restored)
                    batchFavoriteMessage = "已从备份恢复 \(contents.profiles.count) 个账号"
                    isShowingProfileOptions = false
                }
                Divider()
                optionButton("导入资料", "square.and.arrow.down") {
                    runAfterOptionsDismiss { isImportingBackup = true }
                }
            }
            .padding(.vertical, 10)
        }
        .glassSurface(cornerRadius: 30)
        .padding(.horizontal, 18)
        .padding(.vertical, 28)
        .presentationDetents([.fraction(0.8)])
        .presentationBackground(.clear)
        .presentationDragIndicator(.hidden)
    }

    @ViewBuilder
    private var listBottomNotice: some View {
        if isSelectingProfiles {
            selectionActionsBar
        } else if let undoNoticeMessage {
            HStack(spacing: 12) {
                Text(undoNoticeMessage)
                    .font(.footnote.weight(.medium))
                if undoDeletedProfiles != nil {
                    Button("撤销") {
                        undoLastDeletion()
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityLabel("撤销删除账号")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .floatingCapsule()
            .padding(.bottom, 8)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else if let batchFavoriteMessage {
            Text(batchFavoriteMessage)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .floatingCapsule()
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .accessibilityAddTraits(.isStaticText)
        } else if !syncStatusMessage.isEmpty {
            Text(syncStatusMessage)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .floatingCapsule()
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .accessibilityAddTraits(.isStaticText)
        }
    }

    private var selectionActionsBar: some View {
        VStack(spacing: 10) {
            // The switches used most in a batch stay one tap away.
            HStack(spacing: 10) {
                Button {
                    applyBatchFavorite(true)
                } label: {
                    Label("收藏", systemImage: "star")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedProfileIDs.isEmpty)

                Button {
                    applyBatchFavorite(false)
                } label: {
                    Label("取消收藏", systemImage: "star.slash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(selectedProfileIDs.isEmpty)

                Button {
                    applyBatchPreviewVisibility()
                } label: {
                    Label(
                        shouldShowPreviewsSelection ? "显示预览" : "隐藏预览",
                        systemImage: shouldShowPreviewsSelection ? "eye" : "eye.slash"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(selectedProfileIDs.isEmpty)
            }

            // Everything else sits one layer down, grouped by what it touches.
            Menu {
                Section("账号") {
                    Button {
                        applyBatchPin()
                    } label: {
                        Label(
                            shouldUnpinSelection ? "取消置顶" : "置顶",
                            systemImage: shouldUnpinSelection ? "pin.slash" : "pin"
                        )
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        applyBatchArchive()
                    } label: {
                        Label(
                            shouldUnarchiveSelection ? "取消归档" : "归档",
                            systemImage: shouldUnarchiveSelection ? "archivebox.fill" : "archivebox"
                        )
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        moveWorkspaceName = ""
                        isShowingMoveWorkspacePrompt = true
                    } label: {
                        Label("移动到工作区", systemImage: "folder")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        duplicateSelectedProfiles()
                    } label: {
                        Label("复制账号", systemImage: "plus.square.on.square")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        Haptics.buttonTap()
                        copySelectedSiteAddresses()
                    } label: {
                        Label("复制网站地址", systemImage: "globe")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        Haptics.buttonTap()
                        batchWebsiteAddress = ""
                        isShowingBatchWebsitePrompt = true
                    } label: {
                        Label("批量设置网站", systemImage: "globe")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        Haptics.buttonTap()
                        batchNoteText = ""
                        isShowingBatchNotePrompt = true
                    } label: {
                        Label("设置备注", systemImage: "note.text")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        Haptics.buttonTap()
                        prepareSelectedNotesExport()
                    } label: {
                        Label("导出备注", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selectedAccountsWithNoteCount == 0)

                    Button {
                        Haptics.buttonTap()
                        shareSelectedNotes()
                    } label: {
                        Label("分享备注", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selectedAccountsWithNoteCount == 0)

                    Button(role: .destructive) {
                        isShowingBatchNoteClearConfirmation = true
                    } label: {
                        Label("清除备注", systemImage: "eraser")
                    }
                    .disabled(selectedAccountsWithNoteCount == 0)
                }

                Section("消息预览") {
                    Button(role: .destructive) {
                        isShowingBatchPreviewClearConfirmation = true
                    } label: {
                        Label("清除消息预览", systemImage: "text.bubble")
                    }
                    .disabled(selectedProfileIDs.isEmpty)
                }

                Section("数据") {
                    Button {
                        Haptics.buttonTap()
                        prepareSelectedExport()
                    } label: {
                        Label("导出所选", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        Haptics.buttonTap()
                        copySelectedSummaries()
                    } label: {
                        Label("复制摘要", systemImage: "list.bullet.clipboard")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button {
                        Haptics.buttonTap()
                        shareSelectedSummaries()
                    } label: {
                        Label("分享所选", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selectedProfileIDs.isEmpty)
                }

                Section("最近访问") {
                    Button(role: .destructive) {
                        isShowingBatchVisitedClearConfirmation = true
                    } label: {
                        Label("清除最近访问", systemImage: "clock.arrow.circlepath")
                    }
                    .disabled(selectedAccountsWithVisitedPagesCount == 0)
                }

                Section("Muse 会话") {
                    Button(role: .destructive) {
                        isShowingBatchClearConfirmation = true
                    } label: {
                        Label("清除会话", systemImage: "eraser")
                    }
                    .disabled(selectedProfileIDs.isEmpty)

                    Button(role: .destructive) {
                        isShowingClearAllSessionsConfirmation = true
                    } label: {
                        Label("清除全部会话", systemImage: "eraser.line.dashed")
                    }
                    .disabled(store.profiles.isEmpty)
                }

                Section {
                    Button(role: .destructive) {
                        isShowingBatchDeleteConfirmation = true
                    } label: {
                        Label("删除账号", systemImage: "trash")
                    }
                    .disabled(selectedProfileIDs.isEmpty)
                }
            } label: {
                Label("更多操作", systemImage: "ellipsis.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) {
            LinearGradient(
                colors: [.white.opacity(0.20), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 1)
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.28), radius: 16, x: 0, y: -4)
    }

    private func beginSelection() {
        selectedProfileIDs = []
        isSelectingProfiles = true
    }

    private func endSelection() {
        isSelectingProfiles = false
        selectedProfileIDs = []
    }

    /// True only when every selected account is already archived, so the same
    /// button then unarchives them all.
    private var shouldUnarchiveSelection: Bool {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        return !selected.isEmpty && selected.allSatisfy(\.isArchived)
    }

    /// True only when every selected account is already pinned, so the same
    /// button then unpins them all.
    private var shouldUnpinSelection: Bool {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        return !selected.isEmpty && selected.allSatisfy { $0.pinnedAt != nil }
    }

    /// How many selected accounts still have saved visited pages.
    private var selectedAccountsWithVisitedPagesCount: Int {
        VisitedPageStore.shared.accountsWithPagesCount(in: selectedProfileIDs)
    }

    /// How many selected accounts still have a private note.
    private var selectedAccountsWithNoteCount: Int {
        store.profiles.filter { profile in
            selectedProfileIDs.contains(profile.id)
                && !profile.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    /// Every selected account already has its preview hidden, so the action shows them.
    private var shouldShowPreviewsSelection: Bool {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        return !selected.isEmpty && selected.allSatisfy { $0.isMessagePreviewHidden }
    }

    private func applyBatchPreviewVisibility() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let hidden = !selected.allSatisfy { $0.isMessagePreviewHidden }
        store.setMessagePreviewsHidden(hidden, for: selectedProfileIDs)
        endSelection()
        batchFavoriteMessage = hidden
            ? "已隐藏 \(selected.count) 个账号的消息预览"
            : "已显示 \(selected.count) 个账号的消息预览"
    }

    private func duplicateSelectedProfiles() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        store.duplicateAll(selectedProfileIDs)
        endSelection()
        batchFavoriteMessage = "已复制 \(selected.count) 个账号"
    }

    private func applyBatchPin() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let isPinned = !selected.allSatisfy { $0.pinnedAt != nil }
        store.setPinned(selectedProfileIDs, isPinned: isPinned)
        endSelection()
        batchFavoriteMessage = isPinned
            ? "已置顶 \(selected.count) 个账号"
            : "已取消 \(selected.count) 个账号的置顶"
    }

    private func applyBatchArchive() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let isArchived = !selected.allSatisfy(\.isArchived)
        store.setArchived(selectedProfileIDs, isArchived: isArchived)
        endSelection()
        batchFavoriteMessage = isArchived
            ? "已归档 \(selected.count) 个账号"
            : "已取消 \(selected.count) 个账号的归档"
    }

    private func applyBatchFavorite(_ isFavorite: Bool) {
        let count = selectedProfileIDs.count
        guard count > 0 else { return }
        store.setFavorite(selectedProfileIDs, isFavorite: isFavorite)
        endSelection()
        batchFavoriteMessage = isFavorite ? "已将 \(count) 个账号设为收藏" : "已取消 \(count) 个账号的收藏"
    }

    private func applyBatchMove() {
        let count = selectedProfileIDs.count
        let workspace = moveWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard count > 0, !workspace.isEmpty else { return }
        store.setGroup(selectedProfileIDs, group: workspace)
        endSelection()
        batchFavoriteMessage = "已将 \(count) 个账号移到工作区“\(workspace)”"
    }

    /// Sets every selected profile to the same website; an empty or invalid
    /// address leaves the selection and every account untouched.
    private func applyBatchWebsite(_ address: String) {
        guard let validAddress = MuseSite.validated(address) else { return }
        let count = selectedProfileIDs.count
        guard count > 0 else { return }
        store.setSiteAddress(selectedProfileIDs, address: validAddress)
        batchWebsiteAddress = ""
        endSelection()
        batchFavoriteMessage = "已将 \(count) 个账号的网站设为 \(MuseSite.host(of: validAddress))"
    }

    /// Sets the same private note on every selected account and leaves
    /// everything else, including the saved Muse sessions, as it is.
    private func applyBatchNote() {
        let note = batchNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = selectedProfileIDs.count
        guard !note.isEmpty, count > 0 else { return }
        store.setNote(selectedProfileIDs, note: note)
        batchNoteText = ""
        endSelection()
        batchFavoriteMessage = "已将 \(count) 个账号的备注设为同一条"
    }

    /// Every selected account's private note, one line per account, line breaks flattened.
    private var selectedNotesText: String {
        store.profiles.compactMap { profile -> String? in
            guard selectedProfileIDs.contains(profile.id) else { return nil }
            let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { return nil }
            let flattened = note
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(profile.name)｜\(flattened)"
        }
        .joined(separator: "\n")
    }

    /// Saves only the selected accounts' private notes as a plain-text file and
    /// leaves everything else, including the saved Muse sessions, as it is.
    private func prepareSelectedNotesExport() {
        let text = selectedNotesText
        let count = selectedAccountsWithNoteCount
        guard !text.isEmpty, count > 0 else { return }
        notesExportDocument = VisitedPagesTextDocument(text: text)
        notesExportFilename = "Muse-Accounts-Selected-Notes"
        isExportingNotes = true
        endSelection()
        batchFavoriteMessage = "已导出 \(count) 个账号的备注"
    }

    /// Shares only the selected accounts' private notes as plain text and clears
    /// the selection, leaving everything else, including the saved Muse sessions,
    /// as it is.
    private func shareSelectedNotes() {
        let text = selectedNotesText
        let count = selectedAccountsWithNoteCount
        guard !text.isEmpty, count > 0 else { return }
        shareSummaryText = text
        isShowingShareSheet = true
        endSelection()
    }

    /// Clears every selected account's private note and leaves everything else,
    /// including the saved Muse sessions, as it is.
    private func clearNotesForSelection() {
        let count = selectedAccountsWithNoteCount
        guard count > 0 else { return }
        store.clearNotes(selectedProfileIDs)
        expandedNoteIDs.subtract(selectedProfileIDs)
        endSelection()
        batchFavoriteMessage = "已清除 \(count) 个账号的备注"
    }

    private func toggleSelection(of profile: MuseProfile) {
        if selectedProfileIDs.contains(profile.id) {
            selectedProfileIDs.remove(profile.id)
        } else {
            selectedProfileIDs.insert(profile.id)
        }
    }

    /// A short plain-text summary of one account, never anything about its session.
    private func profileSummary(_ profile: MuseProfile) -> String {
        var lines = [
            "账号：\(profile.name)",
            "工作区：\(profile.group.isEmpty ? "未分组" : profile.group)",
            "收藏：" + (profile.isFavorite ? "是" : "否")        ]
        if let lastOpenedAt = profile.lastOpenedAt {
            lines.append("最近打开：\(lastOpenedAt.formatted(date: .abbreviated, time: .shortened))")
        } else {
            lines.append("最近打开：从未打开")
        }
        lines.append("会话：\(profile.hasBeenOpened ? "已打开" : "未打开")")
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func profileActionMenuItems(_ profile: MuseProfile) -> some View {
        Button {
            Haptics.buttonTap()
            store.togglePin(profile.id)
        } label: {
            Label(
                profile.pinnedAt == nil ? "置顶账号" : "取消置顶",
                systemImage: profile.pinnedAt == nil ? "pin" : "pin.slash"
            )
        }
        Button {
            Haptics.buttonTap()
            store.toggleFavorite(profile.id)
        } label: {
            Label(
                profile.isFavorite ? "取消收藏" : "收藏账号",
                systemImage: profile.isFavorite ? "star.slash" : "star"
            )
        }
        Button {
            Haptics.buttonTap()
            store.setArchived(profile.id, isArchived: !profile.isArchived)
        } label: {
            Label(
                profile.isArchived ? "取消归档" : "归档账号",
                systemImage: profile.isArchived ? "archivebox.fill" : "archivebox"
            )
        }
        Button {
            Haptics.buttonTap()
            presentEditor(for: profile)
        } label: {
            Label("编辑资料", systemImage: "pencil")
        }
        Button {
            Haptics.buttonTap()
            if let preview = profile.latestMessagePreview {
                UIPasteboard.general.string = preview
            }
        } label: {
            Label("复制最近消息", systemImage: "doc.on.doc")
        }
        .disabled(profile.latestMessagePreview == nil)
        Button {
            Haptics.buttonTap()
            if let preview = profile.latestMessagePreview {
                shareSummaryText = preview
                isShowingShareSheet = true
            }
        } label: {
            Label("分享最近消息", systemImage: "square.and.arrow.up")
        }
        .disabled(
            profile.latestMessagePreview == nil
                || profile.isMessagePreviewHidden
                || !areMessagePreviewsRevealed
        )
        Button {
            Haptics.buttonTap()
            let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { return }
            UIPasteboard.general.string = note
        } label: {
            Label("复制备注", systemImage: "note.text")
        }
        .disabled(!hasSavedNote(profile))
        Button {
            Haptics.buttonTap()
            let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { return }
            notesExportDocument = VisitedPagesTextDocument(text: note)
            notesExportFilename = "\(sanitizedFilename(profile.name))-备注"
            isExportingNotes = true
        } label: {
            Label("导出备注", systemImage: "square.and.arrow.up")
        }
        .disabled(!hasSavedNote(profile))
        Button {
            Haptics.buttonTap()
            let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { return }
            shareSummaryText = note
            isShowingShareSheet = true
        } label: {
            Label("分享备注", systemImage: "square.and.arrow.up")
        }
        .disabled(!hasSavedNote(profile))
        Button {
            Haptics.buttonTap()
            editNoteText = profile.note
            profileToEditNote = profile
        } label: {
            Label("编辑备注", systemImage: "pencil")
        }
        Button(role: .destructive) {
            Haptics.buttonTap()
            profileToClearNote = profile
        } label: {
            Label("清除备注", systemImage: "eraser")
        }
        .disabled(!hasSavedNote(profile))
        Button {
            Haptics.buttonTap()
            if let page = VisitedPageStore.shared.pages(for: profile.id).first {
                pendingVisitedAddress = PendingVisitedAddress(
                    profileID: profile.id,
                    address: page.address
                )
                navigationPath.append(profile.id)
            }
        } label: {
            Label("打开最近访问的页面", systemImage: "clock.arrow.circlepath")
        }
        .disabled(VisitedPageStore.shared.pages(for: profile.id).isEmpty)
        Button(role: .destructive) {
            Haptics.buttonTap()
            profileToClearVisitedPages = profile
        } label: {
            Label("清除最近访问", systemImage: "eraser")
        }
        .disabled(VisitedPageStore.shared.pages(for: profile.id).isEmpty)
        Button {
            Haptics.buttonTap()
            UIPasteboard.general.string = profile.siteAddress
        } label: {
            Label("复制网站地址", systemImage: "globe")
        }
        Button {
            Haptics.buttonTap()
            UIPasteboard.general.string = profileSummary(profile)
        } label: {
            Label("复制资料摘要", systemImage: "list.bullet.rectangle")
        }
        Button {
            Haptics.buttonTap()
            shareSummaryText = profileSummary(profile)
            isShowingShareSheet = true
        } label: {
            Label("分享资料摘要", systemImage: "square.and.arrow.up")
        }
        Button {
            Haptics.buttonTap()
            prepareBackupExport(for: profile)
        } label: {
            Label("导出此账号", systemImage: "square.and.arrow.up")
        }
        Button {
            Haptics.buttonTap()
            store.toggleMessagePreviewHidden(profile.id)
        } label: {
            Label(
                profile.isMessagePreviewHidden ? "在此账号显示消息预览" : "在此账号隐藏消息预览",
                systemImage: profile.isMessagePreviewHidden ? "eye" : "eye.slash"
            )
        }
        Button {
            Haptics.buttonTap()
            store.duplicate(profile.id)
        } label: {
            Label("复制账号", systemImage: "plus.square.on.square")
        }
        Button(role: .destructive) {
            Haptics.buttonTap()
            profileToClearSession = profile
        } label: {
            Label("清除会话", systemImage: "eraser")
        }
        Button(role: .destructive) {
            Haptics.buttonTap()
            profileToDelete = profile
            isShowingDeleteConfirmation = true
        } label: {
            Label("删除账号", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func profileRow(_ profile: MuseProfile) -> some View {
        if sortOrder == .manual, !isSelectingProfiles {
            profileRowContent(profile)
                .onDrag {
                    draggedProfileID = profile.id
                    return NSItemProvider(object: profile.id.uuidString as NSString)
                }
                .onDrop(
                    of: [UTType.text],
                    delegate: ProfileReorderDropDelegate(
                        targetID: profile.id,
                        targetIsFavorite: profile.isFavorite,
                        store: store,
                        draggedProfileID: $draggedProfileID
                    )
                )
        } else {
            profileRowContent(profile)
        }
    }

    private func profileRowContent(_ profile: MuseProfile) -> some View {
        HStack(spacing: 8) {
            if isSelectingProfiles {
                Button {
                    toggleSelection(of: profile)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: selectedProfileIDs.contains(profile.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selectedProfileIDs.contains(profile.id) ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                        ProfileRowContent(
                            profile: profile,
                            isOpen: navigationPath.last == profile.id,
                            areMessagePreviewsRevealed: areMessagePreviewsRevealed,
                            isPreviewExpanded: expandedPreviewIDs.contains(profile.id),
                            isNoteExpanded: expandedNoteIDs.contains(profile.id),
                            hasVisitedPages: hasSavedVisitedPages(profile),
                            onTogglePreviewExpansion: { togglePreviewExpansion(profile) },
                            onToggleNoteExpansion: { toggleNoteExpansion(profile) }
                        )
                    }
                }
                .buttonStyle(SoftPressStyle())
                .accessibilityLabel("\(profile.name)，\(selectedProfileIDs.contains(profile.id) ? "已选择" : "未选择")")
                .accessibilityAddTraits(selectedProfileIDs.contains(profile.id) ? .isSelected : [])
            } else {
                Button {
                    Haptics.accountOpened()
                    pendingVisitedAddress = nil
                    navigationPath.append(profile.id)
                } label: {
                    ProfileRowContent(
                        profile: profile,
                        isOpen: navigationPath.last == profile.id,
                        areMessagePreviewsRevealed: areMessagePreviewsRevealed,
                        isPreviewExpanded: expandedPreviewIDs.contains(profile.id),
                        isNoteExpanded: expandedNoteIDs.contains(profile.id),
                        hasVisitedPages: hasSavedVisitedPages(profile),
                        onTogglePreviewExpansion: { togglePreviewExpansion(profile) },
                        onToggleNoteExpansion: { toggleNoteExpansion(profile) }
                    )
                }
                .buttonStyle(SoftPressStyle())
                .accessibilityHint("在此账号独立的 Muse 会话中打开")
            }

            if !isSelectingProfiles, sortOrder == .manual {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, height: 44)
                    .accessibilityLabel("拖动排序")
            }
        }
        .contextMenu {
            if !isSelectingProfiles {
                profileActionMenuItems(profile)
            }
        }
        .padding(.vertical, 4)
    }

    private func clearSession(for profile: MuseProfile) {
        profileToClearSession = nil

        if navigationPath.contains(profile.id) {
            pendingSessionClearIDs.insert(profile.id)
            navigationPath.removeAll { $0 == profile.id }
        } else {
            store.clearSession(profile.id)
        }
    }

    private func finishPendingSessionClear(_ profileID: UUID) {
        guard pendingSessionClearIDs.remove(profileID) != nil else { return }
        store.clearSession(profileID)
        let remaining = pendingSessionClearIDs
        guard !remaining.isEmpty else { return }
        pendingSessionClearIDs.removeAll()
        for id in remaining {
            store.clearSession(id)
        }
    }

    /// Clears the saved Muse session of every selected profile.
    /// Clears the cached message preview of every selected profile.
    private func clearPreviewsForSelection() {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return }
        store.clearMessagePreviews(for: ids)
        expandedPreviewIDs.subtract(ids)
        endSelection()
    }

    /// Clears the saved visited pages of every selected profile.
    private func clearVisitedPagesForSelection() {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return }
        let affected = VisitedPageStore.shared.accountsWithPagesCount(in: ids)
        VisitedPageStore.shared.clear(profileIDs: ids)
        endSelection()
        batchFavoriteMessage = "已清除 \(affected) 个账号的最近访问"
    }

    /// Brings back the account list and settings saved in iCloud on a fresh
    /// install, when this device has no accounts of its own yet.
    private func restoreFromICloudIfNeeded() async {
        guard store.profiles.isEmpty else { return }
        // Reading iCloud can wait on the network, so it stays off the main thread
        // and never holds up the first screen.
        let contents = await Task.detached(priority: .utility) {
            ICloudBackup.load() ?? KeychainBackup.load()
        }.value
        guard let contents, !contents.profiles.isEmpty else { return }
        store.restoreFromCloud(contents.profiles)
        if let settings = contents.settings {
            applyImportedSettings(settings)
        }
        restoreCloudVisitedPages(contents, profiles: contents.profiles)
    }

    /// Gives a backup's saved pages back to the accounts it restored.
    private func restoreCloudVisitedPages(
        _ contents: ICloudBackup.Contents,
        profiles: [MuseProfile]
    ) {
        guard let visitedPages = contents.visitedPages else { return }
        for (original, restored) in zip(contents.profiles, profiles) {
            if let pages = visitedPages[original.id.uuidString] {
                VisitedPageStore.shared.restorePages(pages, for: restored.id)
            }
        }
    }

    private func saveToICloud() {
        let visitedPages = VisitedPageStore.shared.pagesByProfileID(for: store.profiles)
        let savedToCloud = ICloudBackup.save(
            profiles: store.profiles,
            settings: currentAppSettingsBackup,
            visitedPages: visitedPages
        )
        if !savedToCloud {
            _ = KeychainBackup.save(
                profiles: store.profiles,
                settings: currentAppSettingsBackup,
                visitedPages: visitedPages
            )
        }
    }

    private func syncTimeText() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date())
    }

    private func syncFailureDescription(_ error: Error) -> String {
        let message = error.localizedDescription
        if message.contains("过期") || message.contains("登录") {
            if !syncTokenReminderShown {
                syncTokenReminderShown = true
                return "云同步登录已过期，请重新登录"
            }
            return "未登录"
        }
        return "同步失败（\(message)）"
    }

    private func scheduleUploadToSync() {
        guard SyncClient.storedToken() != nil || syncRetryPending else { return }
        // At most one automatic upload every five minutes; changes in between
        // are folded into that one upload, which is already scheduled.
        let elapsed = Date().timeIntervalSince1970 - lastSyncTimestamp
        let wait: TimeInterval = elapsed >= 300 ? 1.5 : 300 - elapsed
        syncUploadTask?.cancel()
        syncUploadTask = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            _ = await uploadToSync()
        }
    }

    /// Builds what goes to the cloud: cached message previews are left out when
    /// the user turned off uploading them, so conversations stay on the phone.
    private func currentSyncPayload() -> SyncClient.Payload {
        var accounts = store.profiles
        if !syncsMessagePreviews {
            accounts = accounts.map { profile -> MuseProfile in
                var copy = profile
                copy.latestMessagePreview = nil
                copy.latestMessagePreviewUpdatedAt = nil
                return copy
            }
        }
        return SyncClient.Payload(accounts: accounts, settings: currentAppSettingsBackup)
    }

    private func uploadToSync() async -> String {
        guard SyncClient.storedToken() != nil else {
            if syncRetryPending {
                syncStatusMessage = "未登录"
            }
            return "请先登录云同步"
        }
        do {
            try await SyncClient.upload(currentSyncPayload())
            syncRetryPending = false
            syncRetryAttempt = 0
            syncRetryTask?.cancel()
            lastSyncTimestamp = Date().timeIntervalSince1970
            lastKnownProfileCount = store.profileCount
            let message = "已同步 \(syncTimeText())"
            syncStatusMessage = message
            return message
        } catch {
            let message = syncFailureDescription(error)
            syncRetryPending = true
            syncStatusMessage = message
            scheduleRetryAfterFailure()
            return message
        }
    }

    /// Tries a failed upload again after a minute, then five, then every fifteen
    /// minutes, so the cloud does not stay behind silently.
    private func scheduleRetryAfterFailure() {
        syncRetryAttempt += 1
        let delay: TimeInterval
        switch syncRetryAttempt {
        case 1: delay = 60
        case 2: delay = 300
        default: delay = 900
        }
        syncRetryTask?.cancel()
        syncRetryTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            if syncRetryPending {
                _ = await uploadToSync()
            }
        }
    }

    /// Looks at what a cloud restore would do and asks the user to confirm
    /// before any local account is replaced. An automatic restore is only asked
    /// for when the local list is empty, and it never uploads over the cloud.
    private func requestCloudRestore(isAutomatic: Bool) async -> String {
        guard SyncClient.storedToken() != nil else {
            syncStatusMessage = "未登录"
            return "请先登录云同步"
        }
        do {
            let remote = try await SyncClient.fetchRemoteData()
            guard let payload = remote.payload, !payload.accounts.isEmpty else {
                if !isAutomatic {
                    syncStatusMessage = "云端还没有备份"
                }
                return "云端还没有备份"
            }
            if isAutomatic, lastSyncTimestamp > 0, let remoteDate = remote.updatedAt,
               remoteDate.timeIntervalSince1970 <= lastSyncTimestamp {
                let message = "云端没有比本地更新的备份"
                syncStatusMessage = message
                return message
            }
            pendingCloudRestore = payload
            pendingCloudRestoreUpdatedAt = remote.updatedAt
            let localOnly = store.profiles.filter { local in
                !payload.accounts.contains { $0.name == local.name && $0.group == local.group }
            }.count
            cloudRestoreSummary = "云端有 \(payload.accounts.count) 个账号，本地有 \(store.profileCount) 个账号；本地有而云端没有的 \(localOnly) 个账号会被替换掉。"
            isShowingCloudRestoreConfirm = true
            syncStatusMessage = "请确认是否从云端恢复 \(payload.accounts.count) 个账号"
            return syncStatusMessage
        } catch {
            let message = syncFailureDescription(error)
            syncStatusMessage = message
            return message
        }
    }

    /// Replaces the local accounts with the cloud backup after confirmation,
    /// keeping a copy of the current list first so it can be recovered by hand.
    private func confirmCloudRestore() {
        guard let payload = pendingCloudRestore else { return }
        pendingCloudRestore = nil
        store.backUpBeforeRestore()
        store.replaceFromSync(payload.accounts)
        if let settings = payload.settings {
            applyImportedSettings(settings)
        }
        lastSyncTimestamp = pendingCloudRestoreUpdatedAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        lastKnownProfileCount = store.profileCount
        syncStatusMessage = "已同步 \(syncTimeText())"
    }

    private func downloadFromSync() async -> String {
        await requestCloudRestore(isAutomatic: false)
    }

    /// What to do with the cloud when the app starts: restore when the local
    /// list is empty, ask before uploading when the list suddenly shrank, and
    /// upload normally otherwise.
    private func automaticSyncOnLaunch() async {
        guard SyncClient.storedToken() != nil else { return }
        if store.profiles.isEmpty {
            _ = await requestCloudRestore(isAutomatic: true)
            return
        }
        if lastKnownProfileCount >= 3, store.profileCount * 2 < lastKnownProfileCount {
            isShowingCloudUploadConfirm = true
            syncStatusMessage = "本地账号从 \(lastKnownProfileCount) 个变成 \(store.profileCount) 个，确认后才会上传覆盖云端"
            return
        }
        _ = await uploadToSync()
    }

    /// Watches for the network coming back so a failed automatic upload can be
    /// tried again without the user having to change anything.
    private func startSyncRetryMonitor() {
        guard syncRetryMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                retryPendingUploadIfNeeded()
            }
        }
        monitor.start(queue: DispatchQueue(label: "muse.sync.retry"))
        syncRetryMonitor = monitor
    }

    /// Retries an automatic upload that failed once the network or the app is
    /// available again.
    private func retryPendingUploadIfNeeded() {
        guard syncRetryPending, SyncClient.storedToken() != nil else { return }
        scheduleUploadToSync()
    }

    /// Deletes every selected profile along with its saved Muse session.
    private func deleteSelectedProfiles() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        endSelection()
        for profile in selected {
            store.delete(profile.id)
        }
        presentUndoNotice(for: selected)
    }

    /// Shows the undoable deletion notice for a few seconds, replacing any
    /// earlier one that was still waiting to be undone.
    private func presentUndoNotice(for deletedProfiles: [MuseProfile]) {
        guard !deletedProfiles.isEmpty else { return }
        let token = UUID()
        let message = deletedProfiles.count == 1
            ? "已删除「\(deletedProfiles[0].name)」"
            : "已删除 \(deletedProfiles.count) 个账号"
        undoDeletedProfiles = deletedProfiles
        undoNoticeToken = token
        withAnimation {
            undoNoticeMessage = message
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard undoNoticeToken == token else { return }
            undoNoticeToken = nil
            undoDeletedProfiles = nil
            withAnimation {
                undoNoticeMessage = nil
            }
        }
    }

    /// Puts the profiles from the latest deletion back, each with a fresh ID and
    /// an empty independent Muse session, leaving every other account alone.
    private func undoLastDeletion() {
        guard let deletedProfiles = undoDeletedProfiles, !deletedProfiles.isEmpty else { return }
        Haptics.buttonTap()
        store.restoreDeletedProfiles(deletedProfiles)
        undoNoticeToken = nil
        undoDeletedProfiles = nil
        withAnimation {
            undoNoticeMessage = nil
        }
    }

    private func clearSessionsForSelection() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        endSelection()
        for profile in selected {
            clearSession(for: profile)
        }
    }

    /// Clears every account's saved session in one go, leaving each account's
    /// own details and dates as they are.
    private func clearAllSessions() {
        let profiles = store.profiles
        guard !profiles.isEmpty else { return }
        endSelection()
        for profile in profiles {
            clearSession(for: profile)
        }
        batchFavoriteMessage = "已清除 \(profiles.count) 个账号的会话"
    }

    /// Copies the summary of every selected profile to the clipboard, in the
    /// same order they appear in the current list.
    private func copySelectedSummaries() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        let text = selected.map { profileSummary($0) }.joined(separator: "\n\n")
        UIPasteboard.general.string = text
        endSelection()
        batchFavoriteMessage = "已复制 \(selected.count) 个账号摘要"
    }

    /// Copies the website address of every selected profile to the clipboard,
    /// in the same order they appear in the current list.
    private func copySelectedSiteAddresses() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        UIPasteboard.general.string = selected.map(\.siteAddress).joined(separator: "\n")
        endSelection()
        batchFavoriteMessage = "已复制 \(selected.count) 个网站地址"
    }

    /// Shares the summary of every selected profile as plain text, in the
    /// same order they appear in the current list.
    private func shareSelectedSummaries() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        shareSummaryText = selected.map { profileSummary($0) }.joined(separator: "\n\n")
        isShowingShareSheet = true
    }

    private func normalizeSelectedGroup() {
        guard !storedSelectedGroup.isEmpty, !groups.contains(storedSelectedGroup) else { return }
        storedSelectedGroup = ""
    }

    private var importWorkspaceOptions: [String] {
        Array(Set(pendingImportProfiles.map(\.group)))
            .sorted { first, second in
                if first.isEmpty { return false }
                if second.isEmpty { return true }
                return first.localizedStandardCompare(second) == .orderedAscending
            }
    }

    private var importWorkspaceCounts: [String: Int] {
        Dictionary(grouping: pendingImportProfiles, by: \.group).mapValues(\.count)
    }

    private var selectedImportProfiles: [MuseProfile] {
        pendingImportProfiles.filter { selectedImportWorkspaces.contains($0.group) }
    }

    private var selectedImportMergePreview: (added: Int, duplicates: Int) {
        store.importPreview(for: selectedImportProfiles)
    }

    private func toggleImportWorkspace(_ workspace: String) {
        if selectedImportWorkspaces.contains(workspace) {
            selectedImportWorkspaces.remove(workspace)
        } else {
            selectedImportWorkspaces.insert(workspace)
        }
    }

    private func toggleAllImportWorkspaces() {
        if selectedImportWorkspaces.count == importWorkspaceOptions.count {
            selectedImportWorkspaces.removeAll()
        } else {
            selectedImportWorkspaces = Set(importWorkspaceOptions)
        }
    }

    private func confirmImport() {
        let selected = selectedImportProfiles
        let skipped = pendingImportProfiles.count - selected.count
        let settings = pendingImportSettings
        let visitedPages = pendingImportVisitedPages
        isShowingImportPicker = false
        pendingImportProfiles = []
        pendingImportSettings = nil
        pendingImportVisitedPages = [:]
        let result = store.appendImportedProfiles(selected, overwritingDuplicates: importOverwritesDuplicates)
        for (importedID, targetID) in result.pageTargets {
            if let pages = visitedPages[importedID] {
                VisitedPageStore.shared.restorePages(pages, for: targetID)
            }
        }
        if let settings {
            applyImportedSettings(settings)
        }
        var parts = ["新增 \(result.added) 个", "跳过 \(result.skipped) 个重复账号"]
        if result.overwritten > 0 {
            parts.append("覆盖 \(result.overwritten) 个重复账号")
        }
        if skipped > 0 {
            parts.append("跳过 \(skipped) 个未选工作区账号")
        }
        importSummary = "已导入：" + parts.joined(separator: "，") + "。"
        importOverwritesDuplicates = false
        isShowingImportSummary = true
    }

    /// The list settings saved alongside profiles, so a backup can restore them.
    private var currentAppSettingsBackup: AppSettingsBackup {
        AppSettingsBackup(
            isGroupingByWorkspace: isGroupingByWorkspace,
            listLayout: storedListLayout,
            previewLength: storedMessagePreviewLength,
            areMessagePreviewsRevealed: areMessagePreviewsRevealed,
            isPrivacyLockEnabled: isPrivacyLockEnabled,
            autoLockDelay: storedAutoLockDelay,
            selectedWorkspace: storedSelectedGroup,
            favoriteFilter: favoriteFilter.rawValue,
            sortOrder: storedSortOrder,
            isReverseSortEnabled: storedReverseSort,
            archivedFilter: archivedFilter.rawValue,
            collapsedWorkspaceGroups: collapsedWorkspaceGroups.sorted(),
            visitedPagesFilter: visitedPagesFilter.rawValue,
            lastVisitedFilter: lastVisitedFilter.rawValue
        )
    }

    /// Restores the settings a backup carries; backups without settings leave
    /// every current setting as it is.
    private func applyImportedSettings(_ settings: AppSettingsBackup) {
        if let value = settings.isGroupingByWorkspace {
            isGroupingByWorkspace = value
        }
        if let value = settings.listLayout, ProfileListLayout(rawValue: value) != nil {
            storedListLayout = value
        }
        if let value = settings.previewLength, MessagePreviewLength(rawValue: value) != nil {
            storedMessagePreviewLength = value
        }
        if let value = settings.areMessagePreviewsRevealed {
            areMessagePreviewsRevealed = value
        }
        if let value = settings.isPrivacyLockEnabled {
            isPrivacyLockEnabled = value
        }
        if let value = settings.autoLockDelay, PrivacyAutoLockDelay(rawValue: value) != nil {
            storedAutoLockDelay = value
        }
        if let value = settings.selectedWorkspace {
            storedSelectedGroup = value
        }
        if let value = settings.favoriteFilter, ProfileFavoriteFilter(rawValue: value) != nil {
            storedFavoriteFilter = value
        }
        if let value = settings.sortOrder, ProfileSortOrder(rawValue: value) != nil {
            storedSortOrder = value
        }
        if let value = settings.isReverseSortEnabled {
            storedReverseSort = value
        }
        if let value = settings.archivedFilter,
           ProfileArchivedFilter(rawValue: value) != nil {
            storedArchivedFilter = value
        }
        if let value = settings.collapsedWorkspaceGroups {
            saveCollapsedWorkspaceGroups(Set(value))
        }
        if let value = settings.visitedPagesFilter,
           ProfileVisitedPagesFilter(rawValue: value) != nil {
            storedVisitedPagesFilter = value
        }
        if let value = settings.lastVisitedFilter,
           ProfileLastVisitedFilter(rawValue: value) != nil {
            storedLastVisitedFilter = value
        }
        normalizeSelectedGroup()
        normalizeArchivedFilter()
    }

    private func prepareBackupExport(for profile: MuseProfile? = nil) {
        do {
            let profiles = profile.map { [$0] } ?? store.profiles
            backupDocument = try ProfileBackupDocument(
                profiles: profiles,
                settings: currentAppSettingsBackup,
                visitedPages: VisitedPageStore.shared.pagesByProfileID(for: profiles)
            )
            backupExportFilename = profile.map { sanitizedFilename($0.name) } ?? "Muse-Accounts-Backup"
            isExportingBackup = true
        } catch {
            presentBackupError(error)
        }
    }

    /// Exports only the profiles currently visible after filters and search.
    private func prepareVisibleListExport() {
        do {
            backupDocument = try ProfileBackupDocument(
                profiles: visibleProfiles,
                settings: currentAppSettingsBackup,
                visitedPages: VisitedPageStore.shared.pagesByProfileID(for: visibleProfiles)
            )
            backupExportFilename = "Muse-Accounts-Visible"
            isExportingBackup = true
        } catch {
            presentBackupError(error)
        }
    }

    /// Exports only the selected profiles in multi-select mode.
    private func prepareSelectedExport() {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        guard !selected.isEmpty else { return }
        do {
            backupDocument = try ProfileBackupDocument(
                profiles: selected,
                settings: currentAppSettingsBackup,
                visitedPages: VisitedPageStore.shared.pagesByProfileID(for: selected)
            )
            backupExportFilename = "Muse-Accounts-Selected"
            isExportingBackup = true
            endSelection()
            batchFavoriteMessage = "已导出 \(selected.count) 个账号"
        } catch {
            presentBackupError(error)
        }
    }

    /// Accounts currently shown that hold a saved private note.
    private var visibleAccountsWithNoteCount: Int {
        visibleProfiles.filter { profile in
            !profile.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    /// Every shown account's private note, one line per account, line breaks flattened.
    private var visibleNotesText: String {
        visibleProfiles.compactMap { profile -> String? in
            let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty else { return nil }
            let flattened = note
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(profile.name)｜\(flattened)"
        }
        .joined(separator: "\n")
    }

    /// Saves only the shown accounts' private notes as a plain-text file and
    /// leaves everything else, including the saved Muse sessions, as it is.
    private func prepareVisibleNotesExport() {
        let text = visibleNotesText
        guard !text.isEmpty else { return }
        notesExportDocument = VisitedPagesTextDocument(text: text)
        notesExportFilename = "Muse-Accounts-Visible-Notes"
        isExportingNotes = true
    }

    /// A plain-text line for each profile currently shown after filters and search.
    private var visibleListText: String {
        visibleProfiles.map { profile in
            let workspace = profile.group.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(profile.name)｜工作区：\(workspace.isEmpty ? "未分组" : workspace)｜网站：\(profile.siteHost)"
        }
        .joined(separator: "\n")
    }

    /// Shares the plain-text notes of only the shown accounts, one line each.
    private func shareVisibleNotes() {
        let text = visibleNotesText
        guard !text.isEmpty else { return }
        shareSummaryText = text
        isShowingShareSheet = true
    }

    /// Shares a plain-text line for each profile currently shown after filters and search.
    private func shareVisibleList() {
        shareSummaryText = visibleListText
        isShowingShareSheet = true
    }

    private func sanitizedFilename(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Muse-Accounts-Backup" : cleaned
    }

    private func importBackup(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let data = try Data(contentsOf: url)
                let backup = try ProfileBackupDocument.decode(from: data)
                let importedProfiles = backup.profiles
                guard !importedProfiles.isEmpty else {
                    backupErrorMessage = "这个备份文件里没有账号。"
                    isShowingBackupError = true
                    return
                }
                pendingImportProfiles = importedProfiles
                pendingImportSettings = backup.settings
                pendingImportVisitedPages = backup.visitedPages
                selectedImportWorkspaces = Set(importedProfiles.map(\.group))
                DispatchQueue.main.async {
                    isShowingImportPicker = true
                }
            } catch {
                presentBackupError(error)
            }
        case .failure(let error):
            if !isUserCancellation(error) {
                presentBackupError(error)
            }
        }
    }

    private func isUserCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    private func presentBackupError(_ error: Error) {
        backupErrorMessage = error.localizedDescription
        isShowingBackupError = true
    }

    private func presentEditor(for profile: MuseProfile?) {
        editorProfile = profile
        isShowingEditor = true
    }
}

private struct WorkspaceProfileSection: Identifiable {
    let workspace: String
    let profiles: [MuseProfile]

    var id: String { workspace }
    var title: String { workspace.isEmpty ? "未分组" : workspace }
}

private struct ProfileRowContent: View {
    let profile: MuseProfile
    let isOpen: Bool
    let areMessagePreviewsRevealed: Bool
    let isPreviewExpanded: Bool
    let isNoteExpanded: Bool
    let hasVisitedPages: Bool
    let onTogglePreviewExpansion: () -> Void
    let onToggleNoteExpansion: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 44)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(profile.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if profile.pinnedAt != nil {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("已置顶")
                    }
                    if profile.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("已收藏")
                    }
                    if hasVisitedPages {
                        Image(systemName: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("有最近访问页面")
                    }
                }

                if !profile.group.isEmpty {
                    Label(profile.group, systemImage: "folder")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }

                if !profile.isMuseSite {
                    Label(profile.siteHost, systemImage: "globe")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel("网站：\(profile.siteHost)")
                }

                if profile.needsReLogin {
                    Label("需重新登录", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }

                if profile.note.isEmpty {
                    Text("暂无备注")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    ProfileTileNoteLine(
                        profile: profile,
                        isExpanded: isNoteExpanded,
                        onToggleExpansion: onToggleNoteExpansion,
                        alignment: .leading
                    )
                }

                ProfilePreviewLine(
                    profile: profile,
                    areMessagePreviewsRevealed: areMessagePreviewsRevealed,
                    isExpanded: isPreviewExpanded,
                    onToggleExpansion: onTogglePreviewExpansion
                )

                if let updatedAt = profile.latestMessagePreviewUpdatedAt {
                    Text("预览更新时间：\(updatedAt, style: .relative)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if profile.latestMessagePreview != nil {
                    Text("预览更新时间未知")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if isOpen {
                    Label("正在使用", systemImage: "globe")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }

                if let lastOpenedAt = profile.lastOpenedAt {
                    Text("最近打开：\(lastOpenedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

#Preview {
    ContentView()
}

private enum ProfileListLayout: String, Identifiable {
    case list
    case grid

    var id: Self { self }

    var toggleIcon: String {
        switch self {
        case .list:
            return "square.grid.2x2"
        case .grid:
            return "list.bullet"
        }
    }

    var toggleTitle: String {
        switch self {
        case .list:
            return "切换为网格视图"
        case .grid:
            return "切换为列表视图"
        }
    }
}

private enum ProfileLastOpenedFilter: String, CaseIterable, Identifiable {
    case all
    case last7Days
    case last30Days
    case neverOpened

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "不限打开时间"
        case .last7Days:
            return "7 天内打开"
        case .last30Days:
            return "30 天内打开"
        case .neverOpened:
            return "从未打开"
        }
    }
}

private enum ProfileLastVisitedFilter: String, CaseIterable, Identifiable {
    case all
    case last7Days
    case last30Days
    case neverVisited

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "不限访问时间"
        case .last7Days:
            return "7 天内访问"
        case .last30Days:
            return "30 天内访问"
        case .neverVisited:
            return "从未保存页面"
        }
    }
}

private enum ProfileFavoriteFilter: String, CaseIterable, Identifiable {
    case all
    case favorites

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部账号"
        case .favorites:
            return "仅收藏账号"
        }
    }
}

private enum ProfilePreviewFilter: String, CaseIterable, Identifiable {
    case all
    case withPreview
    case withoutPreview

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部账号"
        case .withPreview:
            return "有消息预览"
        case .withoutPreview:
            return "无消息预览"
        }
    }
}

/// A saved visited page to open once its account page appears.
private struct PendingVisitedAddress: Equatable {
    let profileID: UUID
    let address: String
}

private enum ProfileNoteFilter: String, CaseIterable, Identifiable {
    case all
    case withNote
    case withoutNote

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部账号"
        case .withNote:
            return "有备注"
        case .withoutNote:
            return "无备注"
        }
    }
}

private enum ProfileVisitedPagesFilter: String, CaseIterable, Identifiable {
    case all
    case withVisitedPages
    case withoutVisitedPages

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部账号"
        case .withVisitedPages:
            return "有最近访问"
        case .withoutVisitedPages:
            return "无最近访问"
        }
    }
}

private enum ProfilePinnedFilter: String, CaseIterable, Identifiable {
    case all
    case pinned

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部账号"
        case .pinned:
            return "仅置顶账号"
        }
    }
}

private enum ProfileArchivedFilter: String, CaseIterable, Identifiable {
    case active
    case archived

    var id: Self { self }

    var title: String {
        switch self {
        case .active:
            return "未归档"
        case .archived:
            return "已归档"
        }
    }
}

private enum ProfileSortOrder: String, CaseIterable, Identifiable {
    case name
    case workspace
    case site
    case noteFirst
    case recentlyOpened
    case visitedPages
    case manual

    var id: Self { self }

    var title: String {
        switch self {
        case .name:
            return "名称 A–Z"
        case .workspace:
            return "工作区 A–Z"
        case .site:
            return "网站 A–Z"
        case .noteFirst:
            return "备注优先"
        case .recentlyOpened:
            return "最近打开"
        case .visitedPages:
            return "最近访问"
        case .manual:
            return "手动排序"
        }
    }
}
