import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Network

/// 记住上一次筛选、排序后的账号列表，输入条件没变时直接复用。
private final class VisibleProfilesMemo {
    var key: VisibleProfilesKey?
    var profiles: [MuseProfile] = []
}

/// 影响账号列表筛选与排序的全部输入；任何一项变了才重新算一遍。
private struct VisibleProfilesKey: Equatable {
    let profilesRevision: Int
    let profileCount: Int
    let selectedGroup: String
    let archivedFilter: String
    let favoriteFilter: String
    let pinnedFilter: String
    let previewFilter: String
    let areMessagePreviewsRevealed: Bool
    let selectedSiteHost: String
    let visitedSiteHost: String
    let visitedPagesRevision: Int
    let lastOpenedFilter: String
    let lastVisitedFilter: String
    let visitedPagesFilter: String
    let openedFilter: String
    let noteFilter: ProfileNoteFilter
    let quotaFilter: ProfileQuotaFilter
    let quotaRangeFilter: ProfileQuotaRangeFilter
    let quotaUpdatedFilter: ProfileQuotaUpdatedFilter
    let noteTemplateFilter: NoteTemplateFilter
    let noteTemplateTexts: [String]
    let directChatFilter: ProfileDirectChatFilter
    let directChatPresenceRevision: Int
    let needsReLoginOnly: Bool
    let newMessagesOnly: Bool
    let inboxSeenTimestamp: Double
    let searchText: String
    let sortOrder: String
    let reverseSort: Bool
    let minuteBucket: Int
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var store = ProfileStore()
    @StateObject private var realtimeSync = RealtimeSyncManager()
    @ObservedObject private var visitedPageStore = VisitedPageStore.shared
    @StateObject private var backgroundStore = AccountListBackgroundStore.shared
    @State private var directChatPresenceRevision = 0
    @State private var visibleProfilesMemo = VisibleProfilesMemo()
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
    @AppStorage("muse-accounts:ios:grid-columns:v1") private var storedGridColumnCount = 2
    @State private var expandedPreviewIDs: Set<UUID> = []
    @State private var expandedNoteIDs: Set<UUID> = []
    @State private var expandedQuotaIDs: Set<UUID> = []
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
    @AppStorage("muse-accounts:ios:list-search-text:v1") private var searchText = ""
    @State private var noteFilter = ProfileNoteFilter.all
    @AppStorage("muse-accounts:ios:opened-filter:v1") private var storedOpenedFilter = ProfileOpenedFilter.all.rawValue
    @State private var quotaFilter = ProfileQuotaFilter.all
    @State private var quotaRangeFilter = ProfileQuotaRangeFilter.all
    @State private var quotaUpdatedFilter = ProfileQuotaUpdatedFilter.all
    @State private var noteTemplateFilter = NoteTemplateFilter.all
    @State private var directChatFilter = ProfileDirectChatFilter.all
    @ObservedObject private var noteTemplates = NoteTemplateStore.shared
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
    @State private var directChatExportDocument = VisitedPagesTextDocument()
    @State private var directChatExportFilename = "Muse-Accounts-Selected-Direct-Chat"
    @State private var isExportingDirectChat = false
    @State private var isShowingTemplateExportPicker = false
    @State private var isShowingSiteExportPicker = false
    @State private var isShowingSiteSharePicker = false
    @State private var isShowingTemplateSharePicker = false
    @State private var templateExportNoticeTitle = ""
    @State private var templateExportNoticeMessage = ""
    @State private var isShowingTemplateExportNotice = false
    @State private var siteExportNoticeTitle = ""
    @State private var siteExportNoticeMessage = ""
    @State private var isShowingSiteExportNotice = false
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
    @State private var isShowingIconSettings = false
    @AppStorage(AppTint.appToneKey) private var appTintName = AppTint.purple.rawValue
    @AppStorage(AppTint.customToneKey) private var customTintHex = "#FF9F0A"
    @State private var batchFavoriteMessage: String?
    /// 为需重新登录账号打开的页面，关闭时按这份名单释放它们。
    @State private var openedNeedsReLoginIDs: Set<UUID> = []
    /// 正在逐个重新检查需重新登录的账号时的进度。
    @State private var isRecheckingNeedsLogin = false
    @State private var recheckLoginDoneCount = 0
    @State private var recheckLoginTotalCount = 0
    @State private var undoDeletedProfiles: [MuseProfile]?
    @State private var undoNoticeMessage: String?
    @State private var undoNoticeToken: UUID?
    @State private var isShowingMoveWorkspacePrompt = false
    @State private var moveWorkspaceName = ""
    @State private var isShowingBatchWebsitePrompt = false
    @State private var batchWebsiteAddress = ""
    @State private var isShowingBatchNotePrompt = false
    @State private var batchNoteText = ""
    @State private var isShowingBatchTemplatePicker = false
    @State private var profileToDelete: MuseProfile?
    @State private var isShowingDeleteConfirmation = false
    @State private var profileToClearSession: MuseProfile?
    @State private var profileToClearVisitedPages: MuseProfile?
    @State private var profileToClearNote: MuseProfile?
    @State private var profileToClearQuota: MuseProfile?
    @State private var profileToEditNote: MuseProfile?
    @State private var editNoteText = ""
    @State private var pendingSessionClearIDs: Set<UUID> = []
    @State private var isShowingBatchClearConfirmation = false
    @State private var isShowingClearAllSessionsConfirmation = false
    @State private var isShowingUnarchiveAllConfirmation = false
    @State private var isShowingBatchDeleteConfirmation = false
    @State private var isShowingBatchPreviewClearConfirmation = false
    @State private var isShowingBatchVisitedClearConfirmation = false
    @State private var isShowingBatchNoteClearConfirmation = false
    @State private var isShowingBatchQuotaClearConfirmation = false
    @State private var isShowingBatchOpenedClearConfirmation = false
    @State private var isShowingBatchDirectHistoryClearConfirmation = false
    @AppStorage("muse-accounts:ios:group-order:v1") private var storedGroupOrder = "[]"
    @State private var groupToRename: String?
    @State private var renamedGroupName = ""
    @State private var isShowingSyncSheet = false
    @State private var isShowingProfileOptions = false
    @State private var syncStatusMessage = ""
    @State private var cloudBackupTask: Task<Void, Never>?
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
    @AppStorage("muse-accounts:ios:keychain-backup-failed:v1") private var keychainBackupFailed = false
    @State private var isHidingInSwitcher = false

    // Extras added alongside the existing features. Each one is opened from its own entry
    // and leaves every existing setting, account and session as it is.
    @State private var isShowingSessionCheck = false
    @State private var isShowingSyncQRCode = false
    @State private var isShowingNotebook = false
    @State private var isShowingRoom = false
    @State private var isShowingBroadcast = false
    @State private var isShowingAccountLinks = false
    @State private var accountLinkStartID: UUID?
    @State private var isShowingLocalTransfer = false
    @State private var isShowingBrain = false
    @State private var isShowingMCP = false
    @State private var isShowingMCPServer = false
    @State private var isShowingRemoteChat = false
    @State private var isShowingSharedPageInbox = false
    @State private var isShowingWebDAV = false
    @State private var isShowingGistHTTPSync = false
    @State private var profileForHistory: MuseProfile?
    @State private var profileForCookieImport: MuseProfile?
    @State private var profileForDirectChat: MuseProfile?
    @State private var isShowingEncryptedExportPassword = false
    @State private var isShowingEncryptedImportPassword = false
    @State private var pendingEncryptedProfiles: [MuseProfile] = []
    @State private var pendingEncryptedExportName = "Muse-Accounts-Backup"
    @State private var pendingEncryptedImportData: Data?

    // 新版导航：底部五个入口、首次引导、筛选胶囊与快捷筛选。
    @AppStorage(AppShellTab.storageKey) private var storedShellTab = AppShellTab.accounts.rawValue
    @AppStorage("muse-accounts:ios:onboarding-done:v1") private var hasFinishedOnboarding = false
    @AppStorage("muse-accounts:ios:background-intensity:v1") private var backgroundIntensity = 0.5
    @AppStorage("muse-accounts:ios:compact-cards:v1") private var usesCompactCards = false
    @AppStorage("muse-accounts:ios:inbox-seen:v1") private var inboxSeenTimestamp = 0.0
    @AppStorage("muse-accounts:ios:inbox-read-profiles:v1")
    private var storedInboxReadTimestamps = "{}"
    @AppStorage("muse-accounts:ios:needs-relogin-only:v1") private var needsReLoginOnly = false
    @AppStorage("muse-accounts:ios:new-messages-only:v1") private var newMessagesOnly = false
    @State private var isShowingFilterSheet = false
    @State private var isShowingLaunchSplash = true
    @State private var isShowingNoteTemplates = false
    @State private var isShowingSiteAdapters = false
    @State private var isShowingCrashLog = false
    @State private var previousCrashLogForViewer: String?
    @State private var isShowingClearHistoryConfirmation = false
    @State private var isShowingClearVisitedConfirmation = false
    @State private var isShowingImportNotesPicker = false
    @State private var isShowingCustomTintPalette = false

    private var shellTab: AppShellTab {
        AppShellTab(rawValue: storedShellTab) ?? .accounts
    }

    private var inboxSeenDate: Date {
        Date(timeIntervalSince1970: inboxSeenTimestamp)
    }

    /// Cached previews that arrived after the last time the messages page was left.
    private func isNewMessage(_ profile: MuseProfile) -> Bool {
        isNewMessage(profile, seenAt: inboxSeenDate)
    }

    private func isNewMessage(_ profile: MuseProfile, seenAt: Date) -> Bool {
        guard profile.latestMessagePreview != nil, !profile.isMessagePreviewHidden else { return false }
        guard let updatedAt = profile.latestMessagePreviewUpdatedAt else { return false }
        return updatedAt > seenAt
    }

    private var newMessageAccountCount: Int {
        store.profiles.filter { isNewMessage($0) }.count
    }

    private var inboxReadTimestamps: [String: Double] {
        guard let data = storedInboxReadTimestamps.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Double].self, from: data) else {
            return [:]
        }
        return decoded
    }

    /// 和「信息」页一样的未读判断：过了全局已读时间，也没有被单独标为已读。
    private var unreadInboxAccountCount: Int {
        let readTimestamps = inboxReadTimestamps
        return store.profiles.filter { profile in
            guard profile.latestMessagePreview != nil,
                  !profile.isMessagePreviewHidden,
                  let updatedAt = profile.latestMessagePreviewUpdatedAt else { return false }
            let readAt = max(inboxSeenTimestamp, readTimestamps[profile.id.uuidString] ?? 0)
            return updatedAt > Date(timeIntervalSince1970: readAt)
        }.count
    }

    /// 只记下这个账号在「信息」里的已读时间，不动其他账号、消息或会话。
    private func markInboxRead(_ profileID: UUID) {
        var readTimestamps = inboxReadTimestamps
        readTimestamps[profileID.uuidString] = Date().timeIntervalSince1970
        guard let data = try? JSONEncoder().encode(readTimestamps),
              let text = String(data: data, encoding: .utf8) else { return }
        storedInboxReadTimestamps = text
    }

    private var needsReLoginCount: Int {
        store.profiles.filter { $0.needsReLogin && !$0.isArchived }.count
    }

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

    /// How many tiles the grid layout puts on one row; two unless the user chose three.
    private var gridColumnCount: Int {
        storedGridColumnCount == 3 ? 3 : 2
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

    private func toggleQuotaExpansion(_ profile: MuseProfile) {
        if expandedQuotaIDs.contains(profile.id) {
            expandedQuotaIDs.remove(profile.id)
        } else {
            expandedQuotaIDs.insert(profile.id)
        }
    }

    private var groups: [String] {
        WorkspaceOrdering.names(from: scopedProfiles, storedOrder: storedGroupOrder)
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

    private func matchesVisitedPageSiteFilter(
        _ profile: MuseProfile,
        host: String?,
        store: VisitedPageStore
    ) -> Bool {
        guard let host else { return true }
        return store.pages(for: profile.id).contains { $0.host == host }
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
    private func matchesLastVisitedFilter(
        _ profile: MuseProfile,
        filter: ProfileLastVisitedFilter,
        store: VisitedPageStore,
        now: Date
    ) -> Bool {
        guard filter != .all else { return true }
        let newest = store.newestVisitedAt(for: profile.id)
        switch filter {
        case .all:
            return true
        case .last7Days:
            guard let newest else { return false }
            return newest >= now.addingTimeInterval(-7 * 24 * 60 * 60)
        case .last30Days:
            guard let newest else { return false }
            return newest >= now.addingTimeInterval(-30 * 24 * 60 * 60)
        case .neverVisited:
            return newest == nil
        }
    }

    private func hasSavedNote(_ profile: MuseProfile) -> Bool {
        !profile.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func matchesNoteFilter(_ profile: MuseProfile, filter: ProfileNoteFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .withNote:
            return hasSavedNote(profile)
        case .withoutNote:
            return !hasSavedNote(profile)
        }
    }

    /// True when the account holds a saved quota／usage line.
    private func hasSavedQuota(_ profile: MuseProfile) -> Bool {
        let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !quota.isEmpty
    }

    private func matchesQuotaFilter(_ profile: MuseProfile, filter: ProfileQuotaFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .withQuota:
            return hasSavedQuota(profile)
        case .withoutQuota:
            return !hasSavedQuota(profile)
        }
    }

    /// Matches accounts by the percentage saved in their quota line. Accounts
    /// without a saved quota percentage only pass 全部.
    private func matchesQuotaRangeFilter(
        _ profile: MuseProfile,
        filter: ProfileQuotaRangeFilter
    ) -> Bool {
        guard filter != .all else { return true }
        guard let percent = profile.quotaPercent else { return false }
        switch filter {
        case .all:
            return true
        case .below20:
            return percent < 0.2
        case .from20To50:
            return percent >= 0.2 && percent < 0.5
        case .from50To80:
            return percent >= 0.5 && percent < 0.8
        case .above80:
            return percent >= 0.8
        }
    }

    /// Matches accounts by when their saved quota line was last read or
    /// refreshed. Accounts without a saved quota record only pass 全部.
    private func matchesQuotaUpdatedFilter(
        _ profile: MuseProfile,
        filter: ProfileQuotaUpdatedFilter,
        now: Date
    ) -> Bool {
        guard filter != .all else { return true }
        guard hasSavedQuota(profile) else { return false }
        switch filter {
        case .all:
            return true
        case .today:
            guard let updatedAt = profile.quotaUpdatedAt else { return false }
            return Calendar.current.isDate(updatedAt, inSameDayAs: now)
        case .last7Days:
            guard let updatedAt = profile.quotaUpdatedAt else { return false }
            return updatedAt >= now.addingTimeInterval(-7 * 24 * 60 * 60)
        case .last30Days:
            guard let updatedAt = profile.quotaUpdatedAt else { return false }
            return updatedAt >= now.addingTimeInterval(-30 * 24 * 60 * 60)
        case .neverUpdated:
            return profile.quotaUpdatedAt == nil
        }
    }

    private func noteText(of profile: MuseProfile) -> String {
        profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Groups accounts by whether their saved note equals one of the templates.
    private func matchesNoteTemplateFilter(
        _ profile: MuseProfile,
        filter: NoteTemplateFilter,
        noteTexts: Set<String>
    ) -> Bool {
        switch filter {
        case .all:
            return true
        case .template(let text):
            return noteText(of: profile) == text
        case .other:
            return !noteTexts.contains(noteText(of: profile))
        }
    }

    private var noteTemplateFilterTitle: String {
        switch noteTemplateFilter {
        case .all:
            return "全部备注"
        case .template(let text):
            return text
        case .other:
            return "其他备注"
        }
    }

    private var otherNoteAccountCount: Int {
        store.profiles.filter { matchesOtherNoteTemplate($0) }.count
    }

    private func matchesOtherNoteTemplate(_ profile: MuseProfile) -> Bool {
        let texts = Set(noteTemplates.templates.map(\.text))
        return !texts.contains(noteText(of: profile))
    }

    /// True when the account holds at least one saved page in 最近访问.
    private func hasSavedVisitedPages(_ profile: MuseProfile) -> Bool {
        !VisitedPageStore.shared.pages(for: profile.id).isEmpty
    }

    private func matchesVisitedPagesFilter(
        _ profile: MuseProfile,
        filter: ProfileVisitedPagesFilter,
        store: VisitedPageStore
    ) -> Bool {
        switch filter {
        case .all:
            return true
        case .withVisitedPages:
            return !store.pages(for: profile.id).isEmpty
        case .withoutVisitedPages:
            return store.pages(for: profile.id).isEmpty
        }
    }

    /// True when the account holds at least one local direct chat message.
    private func hasSavedDirectChat(_ profile: MuseProfile) -> Bool {
        ChatHistoryDatabase.shared.hasDirectMessages(profileID: profile.id)
    }

    /// How many saved accounts hold a local direct chat record.
    private var directChatAccountCount: Int {
        store.profiles.filter { hasSavedDirectChat($0) }.count
    }

    /// How many saved accounts have no local direct chat record.
    private var noDirectChatAccountCount: Int {
        store.profiles.filter { !hasSavedDirectChat($0) }.count
    }

    private func matchesDirectChatFilter(
        _ profile: MuseProfile,
        filter: ProfileDirectChatFilter,
        history: ChatHistoryDatabase
    ) -> Bool {
        switch filter {
        case .all:
            return true
        case .withDirectChat:
            return history.hasDirectMessages(profileID: profile.id)
        case .withoutDirectChat:
            return !history.hasDirectMessages(profileID: profile.id)
        }
    }

    private func matchesLastOpenedFilter(
        _ profile: MuseProfile,
        filter: ProfileLastOpenedFilter,
        now: Date
    ) -> Bool {
        switch filter {
        case .all:
            return true
        case .last7Days:
            guard let lastOpenedAt = profile.lastOpenedAt else { return false }
            return lastOpenedAt >= now.addingTimeInterval(-7 * 24 * 60 * 60)
        case .last30Days:
            guard let lastOpenedAt = profile.lastOpenedAt else { return false }
            return lastOpenedAt >= now.addingTimeInterval(-30 * 24 * 60 * 60)
        case .neverOpened:
            return profile.lastOpenedAt == nil
        }
    }

    /// Accounts that actually hold a cached message and would lose it on clearing.
    private var cachedPreviewCount: Int {
        store.profiles.filter { $0.latestMessagePreview != nil }.count
    }

    /// How many saved accounts have been opened at least once.
    private var openedAccountCount: Int {
        store.profiles.filter(\.hasBeenOpened).count
    }

    private var openedFilter: ProfileOpenedFilter {
        ProfileOpenedFilter(rawValue: storedOpenedFilter) ?? .all
    }

    private var neverOpenedAccountCount: Int {
        store.profiles.filter { !$0.hasBeenOpened }.count
    }

    private func matchesOpenedFilter(
        _ profile: MuseProfile,
        filter: ProfileOpenedFilter
    ) -> Bool {
        switch filter {
        case .all:
            return true
        case .opened:
            return profile.hasBeenOpened
        case .neverOpened:
            return !profile.hasBeenOpened
        }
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

    /// The accounts the archive filter lets through. 编组和“全部”的数量都按这份算，
    /// 否则归档的账号会让菜单写着 9 个、点进去只有 6 个。
    private var scopedProfiles: [MuseProfile] {
        archivedFilter == .archived ? archivedProfiles : unarchivedProfiles
    }

    /// True while any filter or the search narrows the account list.
    private var hasActiveFilters: Bool {
        archivedFilter != .active
            || selectedGroup != nil
            || favoriteFilter != .all
            || pinnedFilter != .all
            || needsReLoginOnly
            || newMessagesOnly
            || activeSiteHost != nil
            || activeVisitedPageSiteHost != nil
            || previewFilter != .all
            || noteFilter != .all
            || openedFilter != .all
            || quotaFilter != .all
            || quotaRangeFilter != .all
            || quotaUpdatedFilter != .all
            || noteTemplateFilter != .all
            || lastOpenedFilter != .all
            || visitedPagesFilter != .all
            || directChatFilter != .all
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
        needsReLoginOnly = false
        newMessagesOnly = false
        storedSelectedSiteHost = ""
        storedVisitedSiteHost = ""
        storedPreviewFilter = ProfilePreviewFilter.all.rawValue
        noteFilter = ProfileNoteFilter.all
        storedOpenedFilter = ProfileOpenedFilter.all.rawValue
        quotaFilter = ProfileQuotaFilter.all
        quotaRangeFilter = ProfileQuotaRangeFilter.all
        quotaUpdatedFilter = ProfileQuotaUpdatedFilter.all
        noteTemplateFilter = .all
        storedLastOpenedFilter = ProfileLastOpenedFilter.all.rawValue
        storedVisitedPagesFilter = ProfileVisitedPagesFilter.all.rawValue
        directChatFilter = .all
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
        scopedProfiles.filter { $0.group == group }.count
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

    /// The saved quota／usage line is searched exactly as it is kept on the account;
    /// accounts without a quota record simply don't match through it.
    private func matchesQuotaText(_ profile: MuseProfile, query: String) -> Bool {
        guard let quota = profile.quotaText else { return false }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return quota.range(of: query, options: options) != nil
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

    private func matchesPreviewFilter(
        _ profile: MuseProfile,
        filter: ProfilePreviewFilter,
        revealed: Bool
    ) -> Bool {
        let hasVisiblePreview = profile.latestMessagePreview != nil
            && revealed
            && !profile.isMessagePreviewHidden
        switch filter {
        case .all:
            return true
        case .withPreview:
            return hasVisiblePreview
        case .withoutPreview:
            return !hasVisiblePreview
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

    /// When a quota／usage line was last read or refreshed, across every account.
    private var newestQuotaAt: Date? {
        store.profiles.compactMap(\.quotaUpdatedAt).max()
    }

    /// 外接键盘上 ⌘1…⌘9 直接打开列表里的第 1–9 个账号，iPad 上换号不用点。
    private var accountSwitcherShortcuts: some View {
        ForEach(Array(visibleProfiles.prefix(9).enumerated()), id: \.element.id) { index, profile in
            Button(profile.name) {
                openAccount(profile.id)
            }
            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private var visibleProfiles: [MuseProfile] {
        let key = visibleProfilesKey
        if visibleProfilesMemo.key == key {
            return visibleProfilesMemo.profiles
        }
        let computed = computeVisibleProfiles()
        visibleProfilesMemo.key = key
        visibleProfilesMemo.profiles = computed
        return computed
    }

    private var visibleProfilesKey: VisibleProfilesKey {
        VisibleProfilesKey(
            profilesRevision: store.profilesRevision,
            profileCount: store.profiles.count,
            selectedGroup: storedSelectedGroup,
            archivedFilter: storedArchivedFilter,
            favoriteFilter: storedFavoriteFilter,
            pinnedFilter: storedPinnedFilter,
            previewFilter: storedPreviewFilter,
            areMessagePreviewsRevealed: areMessagePreviewsRevealed,
            selectedSiteHost: storedSelectedSiteHost,
            visitedSiteHost: storedVisitedSiteHost,
            visitedPagesRevision: visitedPageStore.revision,
            lastOpenedFilter: storedLastOpenedFilter,
            lastVisitedFilter: storedLastVisitedFilter,
            visitedPagesFilter: storedVisitedPagesFilter,
            openedFilter: storedOpenedFilter,
            noteFilter: noteFilter,
            quotaFilter: quotaFilter,
            quotaRangeFilter: quotaRangeFilter,
            quotaUpdatedFilter: quotaUpdatedFilter,
            noteTemplateFilter: noteTemplateFilter,
            noteTemplateTexts: noteTemplates.templates.map(\.text),
            directChatFilter: directChatFilter,
            directChatPresenceRevision: directChatPresenceRevision,
            needsReLoginOnly: needsReLoginOnly,
            newMessagesOnly: newMessagesOnly,
            inboxSeenTimestamp: inboxSeenTimestamp,
            searchText: searchText,
            sortOrder: storedSortOrder,
            reverseSort: storedReverseSort,
            minuteBucket: Int(Date().timeIntervalSince1970 / 60)
        )
    }

    private func computeVisibleProfiles() -> [MuseProfile] {
        let profiles = store.profiles
        let sortOrder = self.sortOrder
        let reverseSortEnabled = self.reverseSortEnabled
        let manualPositions: [UUID: Int] = sortOrder == .manual
            ? Dictionary(
                uniqueKeysWithValues: profiles.enumerated().map { ($0.element.id, $0.offset) }
            )
            : [:]
        let selectedGroup = self.selectedGroup
        let archivedFilter = self.archivedFilter
        let favoriteFilter = self.favoriteFilter
        let pinnedFilter = self.pinnedFilter
        let previewFilter = self.previewFilter
        let noteFilter = self.noteFilter
        let quotaFilter = self.quotaFilter
        let quotaRangeFilter = self.quotaRangeFilter
        let quotaUpdatedFilter = self.quotaUpdatedFilter
        let noteTemplateFilter = self.noteTemplateFilter
        let noteTexts = Set(noteTemplates.templates.map(\.text))
        let visitedPagesFilter = self.visitedPagesFilter
        let directChatFilter = self.directChatFilter
        let lastOpenedFilter = self.lastOpenedFilter
        let openedFilter = self.openedFilter
        let lastVisitedFilter = self.lastVisitedFilter
        let needsReLoginOnly = self.needsReLoginOnly
        let newMessagesOnly = self.newMessagesOnly
        let revealedPreviews = areMessagePreviewsRevealed
        let activeSiteHost = self.activeSiteHost
        let visitedHost = activeVisitedPageSiteHost
        let query = normalizedSearchText
        let now = Date()
        let seenAt = inboxSeenDate
        let visitedStore = VisitedPageStore.shared
        let history = ChatHistoryDatabase.shared
        return profiles
            .filter { profile in
                (archivedFilter == .archived ? profile.isArchived : !profile.isArchived)
                    && (selectedGroup == nil || profile.group == selectedGroup)
                    && (favoriteFilter == .all || profile.isFavorite)
                    && (pinnedFilter == .all || profile.pinnedAt != nil)
                    && (!needsReLoginOnly || profile.needsReLogin)
                    && (!newMessagesOnly || isNewMessage(profile, seenAt: seenAt))
                    && (activeSiteHost == nil || profile.siteHost == activeSiteHost)
                    && matchesVisitedPageSiteFilter(profile, host: visitedHost, store: visitedStore)
                    && matchesPreviewFilter(profile, filter: previewFilter, revealed: revealedPreviews)
                    && matchesNoteFilter(profile, filter: noteFilter)
                    && matchesQuotaFilter(profile, filter: quotaFilter)
                    && matchesQuotaRangeFilter(profile, filter: quotaRangeFilter)
                    && matchesQuotaUpdatedFilter(profile, filter: quotaUpdatedFilter, now: now)
                    && matchesNoteTemplateFilter(profile, filter: noteTemplateFilter, noteTexts: noteTexts)
                    && matchesVisitedPagesFilter(profile, filter: visitedPagesFilter, store: visitedStore)
                    && matchesDirectChatFilter(profile, filter: directChatFilter, history: history)
                    && matchesLastOpenedFilter(profile, filter: lastOpenedFilter, now: now)
                    && matchesOpenedFilter(profile, filter: openedFilter)
                    && matchesLastVisitedFilter(profile, filter: lastVisitedFilter, store: visitedStore, now: now)
                    && (query.isEmpty
                        || profile.matchesSearch(query)
                        || matchesCachedMessagePreview(profile, query: query)
                        || matchesQuotaText(profile, query: query)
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
                case .quotaFirst:
                    switch (first.quotaPercent, second.quotaPercent) {
                    case let (.some(firstPercent), .some(secondPercent))
                        where firstPercent != secondPercent:
                        return firstPercent > secondPercent
                    case (.some, .none):
                        return true
                    case (.none, .some):
                        return false
                    default:
                        break
                    }
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                case .quotaRecentlyUpdated:
                    let firstDate = hasSavedQuota(first) ? first.quotaUpdatedAt : nil
                    let secondDate = hasSavedQuota(second) ? second.quotaUpdatedAt : nil
                    switch (firstDate, secondDate) {
                    case let (.some(firstUpdated), .some(secondUpdated))
                        where firstUpdated != secondUpdated:
                        return firstUpdated > secondUpdated
                    case (.some, .none):
                        return true
                    case (.none, .some):
                        return false
                    default:
                        break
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

    private var rootLifecycle: some View {
        Group {
            if isLocked {
                privacyLockScreen
            } else if !hasFinishedOnboarding {
                AppOnboardingView {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        hasFinishedOnboarding = true
                    }
                }
            } else {
                appShell
            }
        }
        .overlay {
            if isShowingLaunchSplash {
                AppLaunchSplashView()
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .background(accountSwitcherShortcuts)
        .tint(AppTint.activeColor)
        .task {
            await performLaunchTasks()
        }
        .onChange(of: store.contentVersion) { _, _ in
            saveToICloud()
            scheduleUploadToSync()
            realtimeSync.noteLocalChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            realtimeSync.noteLocalChange()
        }
        .onOpenURL { url in
            handleDeepLink(AccountDeepLink.action(for: url))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            MusePagePool.shared.evictAllButActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            MusePagePool.shared.evictIdlePages()
        }
        .onReceive(NotificationCenter.default.publisher(for: .directChatPresenceChanged)) { _ in
            directChatPresenceRevision &+= 1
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
        .onChange(of: syncStatusMessage) { _, message in
            guard !message.isEmpty, !isSyncFailureMessage(message) else { return }
            // 同步成功的提示只停留 3 秒，失败时才留在屏幕上等重试。
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard syncStatusMessage == message else { return }
                withAnimation { syncStatusMessage = "" }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                LocalNotices.shared.markActive()
                RoomAutomation.shared.checkNow()
                MCPServer.shared.refreshForForeground()
                RemoteChatBridge.shared.refreshForForeground()
            }
            if phase != .active {
                MCPServer.shared.stopForLeavingForeground()
                RemoteChatBridge.shared.stopForLeavingForeground()
                handleLeavingApp()
            } else {
                handleReturningToApp()
                retryPendingUploadIfNeeded()
                presentPendingSharedPageIfNeeded()
            }
        }
        .onChange(of: isListUnlocked) { _, unlocked in
            if unlocked {
                presentPendingSharedPageIfNeeded()
            }
        }
        .onChange(of: hasFinishedOnboarding) { _, finished in
            if finished {
                presentPendingSharedPageIfNeeded()
            }
        }
        .sheet(isPresented: $isShowingSharedPageInbox) {
            SharedPageInboxView()
                .presentationBackground(.ultraThinMaterial)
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
        .confirmationDialog(
            "按备注模板导出账号",
            isPresented: $isShowingTemplateExportPicker,
            titleVisibility: .visible
        ) {
            ForEach(noteTemplates.templates) { template in
                Button(template.text) {
                    prepareTemplateNotesExport(template)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会把备注文字与所选模板完全相同的账号写成纯文本文件，每行先账号名再备注；账号、资料和 Muse 会话都保持不变。")
        }
        .alert(templateExportNoticeTitle, isPresented: $isShowingTemplateExportNotice) {
            Button("好", role: .cancel) {}
        } message: {
            Text(templateExportNoticeMessage)
        }
    }

    private var rootSiteAndShare: some View {
        rootLifecycle
        .confirmationDialog(
            "按网站导出账号",
            isPresented: $isShowingSiteExportPicker,
            titleVisibility: .visible
        ) {
            ForEach(siteHosts, id: \.self) { host in
                Button(host) {
                    prepareSiteAccountsExport(host)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会把打开该网站的账号写成纯文本文件，每行先账号名再工作区，跳过其他网站的账号；账号、资料、设置和 Muse 会话都保持不变。")
        }
        .confirmationDialog(
            "按网站分享账号",
            isPresented: $isShowingSiteSharePicker,
            titleVisibility: .visible
        ) {
            ForEach(siteHosts, id: \.self) { host in
                Button(host) {
                    shareSiteAccounts(host)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会用系统分享面板以纯文本分享打开该网站的账号，每行先账号名再工作区；账号、资料、备注、设置和 Muse 会话都保持不变。")
        }
        .alert(siteExportNoticeTitle, isPresented: $isShowingSiteExportNotice) {
            Button("好", role: .cancel) {}
        } message: {
            Text(siteExportNoticeMessage)
        }
        .confirmationDialog(
            "按备注模板分享账号",
            isPresented: $isShowingTemplateSharePicker,
            titleVisibility: .visible
        ) {
            ForEach(noteTemplates.templates) { template in
                Button(template.text) {
                    shareAccounts(matching: template)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会用系统分享面板以纯文本分享备注文字与所选模板完全相同的账号，每行先账号名再备注；账号、资料和 Muse 会话都保持不变。")
        }
        .sheet(isPresented: $isShowingShareSheet) {
            ActivityShareSheet(items: [shareSummaryText])
        }
    }

    var body: some View {
        rootSiteAndShare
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
        .modifier(
            BatchNoteAlert(
                isPresented: $isShowingBatchNotePrompt,
                noteText: $batchNoteText,
                selectionCount: selectedProfileIDs.count,
                onApply: { applyBatchNote() }
            )
        )
        .confirmationDialog(
            "选择备注模板",
            isPresented: $isShowingBatchTemplatePicker,
            titleVisibility: .visible
        ) {
            ForEach(noteTemplates.templates) { template in
                Button(template.text) {
                    applyBatchNoteTemplate(template)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会把所选的 \(selectedProfileIDs.count) 个账号的私有备注一次设为所选模板的文字；名称、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
        }
    }

    private func performLaunchTasks() async {
        // 先把页面回调和第一屏需要的状态装好；备份、同步和后台刷新稍后再做，
        // 这样启动时主线程不用同时扛着磁盘、网络和整页重绘。
        MusePagePool.shared.onPreviewCaptured = { profileID, text in
            store.updateLatestMessagePreview(profileID, text: text)
            LocalNotices.shared.notify(
                profileID: profileID,
                name: store.profile(with: profileID)?.name ?? "账号",
                preview: text
            )
        }
        MusePagePool.shared.onLoginRequired = { profileID, needsReLogin, loginPageAddress in
            store.setNeedsReLogin(
                profileID,
                needsReLogin,
                loginPageAddress: loginPageAddress
            )
        }
        MusePagePool.shared.onQuotaCaptured = { profileID, text in
            store.updateQuota(profileID, text: text)
        }
        LocalNotices.shared.install()
        LocalNotices.shared.activeProfileID = navigationPath.last
        SharedPageInbox.shared.reload()
        if let notice = store.loadNotice {
            batchFavoriteMessage = notice
            store.loadNotice = nil
        }
        // A request left by a Siri or Shortcuts action is acted on once per launch.
        if let pending = PendingDeepLink.takePending() {
            handleDeepLink(pending)
        }
        authenticateForLockIfNeeded()
        presentPendingSharedPageIfNeeded()
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            withAnimation(.easeOut(duration: 0.25)) {
                isShowingLaunchSplash = false
            }
        }

        // 让第一帧先呈现，再启动长连接、监听与本地网络服务这些不急着这一刻做的事。
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            startDeferredLaunchWork()
        }

        await restoreFromICloudIfNeeded()
        await automaticSyncOnLaunch()
        // 额度刷新和直连定时刷新也错开第一帧；回到前台时它们仍照常工作。
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            MuseQuotaRefresher.shared.refreshIfNeeded(profiles: store.profiles, store: store)
            DirectRefreshCenter.shared.activate(store: store)
        }
    }

    /// 启动时稍后再做的事：预热触感、实时同步长连接、MCP 与远程聊天监听。
    private func startDeferredLaunchWork() {
        Haptics.prepare()
        realtimeSync.configure(
            makePayload: { currentSyncPayload() },
            applyPayload: { payload in applyRealtimePayload(payload) }
        )
        realtimeSync.activate()
        // 上次开着 MCP 服务时，启动回到前台就按开关继续监听。
        MCPServer.shared.refreshForForeground()
        RemoteChatBridge.shared.refreshForForeground()
        startSyncRetryMonitor()
        ICloudBackup.refreshAvailability()
    }

    /// 从 Safari 分享扩展回到 App 后，有待处理的网页就弹出来让用户选择保存到笔记或发给群聊。
    private func presentPendingSharedPageIfNeeded() {
        let inbox = SharedPageInbox.shared
        inbox.reload()
        guard inbox.hasUnseenPending, hasFinishedOnboarding, !isLocked else { return }
        inbox.markCurrentAsOffered()
        isShowingSharedPageInbox = true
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
        saveToICloudImmediately()
        store.flushPendingSaves()
        DirectRefreshCenter.shared.deactivate()
        realtimeSync.pause()
        // 离开 App 前先停掉 MCP 服务；开关保留着，回来再开。
        MCPServer.shared.stopForLeavingForeground()
        RemoteChatBridge.shared.stopForLeavingForeground()
        guard isPrivacyLockEnabled, isListUnlocked else { return }
        if autoLockDelay == .immediate {
            isListUnlocked = false
        } else if leftAppAt == nil {
            leftAppAt = Date()
        }
    }

    private func handleReturningToApp() {
        realtimeSync.activate()
        if let leftAppAt {
            if Date().timeIntervalSince(leftAppAt) >= autoLockDelay.seconds {
                isListUnlocked = false
            }
            self.leftAppAt = nil
        }
        store.expireStaleMessagePreviews()
        normalizeSelectedGroup()
        MuseQuotaRefresher.shared.refreshIfNeeded(profiles: store.profiles, store: store)
        DirectRefreshCenter.shared.activate(store: store)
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
            LockBackgroundImage(slot: .lock)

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

    /// 底部三个入口：账号、信息和「我的」，群聊和笔记本从各自的入口弹出。
    /// 三页都常驻，只把没显示的那页隐藏起来：各种弹窗都挂在各自的页面上，
    /// 页面一旦从层级里拿掉，点按钮就没有弹窗可弹了。
    private var shellPager: some View {
        ZStack {
            accountList
                .opacity(shellTab == .accounts ? 1 : 0)
                .allowsHitTesting(shellTab == .accounts)
                .accessibilityHidden(shellTab != .accounts)
            messagesInbox
                .opacity(shellTab == .messages ? 1 : 0)
                .allowsHitTesting(shellTab == .messages)
                .accessibilityHidden(shellTab != .messages)
            profileHub
                .opacity(shellTab == .me ? 1 : 0)
                .allowsHitTesting(shellTab == .me)
                .accessibilityHidden(shellTab != .me)
        }
        .background(
            SwipePagerObserver(
                onSwipeLeft: {
                    if shellTab == .accounts {
                        guard navigationPath.isEmpty else { return }
                        Haptics.selectionChanged()
                        switchShellTab(to: .messages)
                    } else if shellTab == .messages {
                        Haptics.selectionChanged()
                        switchShellTab(to: .me)
                    }
                },
                onSwipeRight: {
                    if shellTab == .me {
                        Haptics.selectionChanged()
                        switchShellTab(to: .messages)
                    } else if shellTab == .messages {
                        Haptics.selectionChanged()
                        switchShellTab(to: .accounts)
                    }
                },
                canSwipe: {
                    // 只在账号主列表上响应整屏左右滑动；打开账号网页后，
                    // 滑动留给网页自己，不能再把别的页面滑出来。
                    if shellTab == .accounts {
                        return navigationPath.isEmpty
                    }
                    return true
                }
            )
            .allowsHitTesting(false)
        )
    }

    /// 底部导航的「信息」页：点账号卡片直接进入直连对话，不再跳去网页。
    private var messagesInbox: some View {
        MessageInboxView(
            profiles: store.profiles,
            areMessagePreviewsRevealed: areMessagePreviewsRevealed,
            isEmbedded: true,
            onOpenAccount: { _ in },
            onOpenDirectChat: { profileID in
                guard let profile = store.profile(with: profileID) else { return }
                markInboxRead(profileID)
                profileForDirectChat = profile
            }
        )
    }

    private var appShell: some View {
        ZStack {
            // 背景铺满整屏，包括状态栏和底部导航下方的安全区，
            // 这样每个版面上下都没有黑边，整页通透。
            AppPageBackdrop()
            shellPager
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !(shellTab == .accounts && !navigationPath.isEmpty) {
                AppBottomNavBar(
                    selection: shellTab,
                    tint: AppTint.activeColor,
                    unreadMessageCount: unreadInboxAccountCount
                ) { tab in
                    switchShellTab(to: tab)
                }
            }
        }
        .overlay {
            if isHidingInSwitcher {
                switcherCover
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            isHidingInSwitcher = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            isHidingInSwitcher = false
            // A launch that happened while the device was locked could not read
            // the local list; read it again now before anything can be written.
            store.reloadIfLoadDeferred()
            visitedPageStore.reloadIfLoadDeferred()
        }
        .sheet(item: $profileForDirectChat) { profile in
            DirectChatView(
                profileID: profile.id,
                store: store,
                session: MuseDirectChatStore.shared.session(for: profile.id, store: store),
                onFallbackToWeb: {
                    profileForDirectChat = nil
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        storedShellTab = AppShellTab.accounts.rawValue
                        openAccount(profile.id)
                    }
                }
            )
        }
    }

    private func switchShellTab(to tab: AppShellTab) {
        storedShellTab = tab.rawValue
    }

    /// 切到底部的「信息」页。
    private func openInboxTab() {
        storedShellTab = AppShellTab.messages.rawValue
    }

    private func markInboxSeen() {
        inboxSeenTimestamp = Date().timeIntervalSince1970
    }

    private func openAccountFromShell(_ profileID: UUID) {
        markInboxSeen()
        storedShellTab = AppShellTab.accounts.rawValue
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            openAccount(profileID)
        }
    }

    /// True when a sync status line reports a failure or needs the user, so it stays
    /// on screen with a retry instead of fading after three seconds.
    private func isSyncFailureMessage(_ message: String) -> Bool {
        message.contains("失败") || message.contains("过期") || message.contains("未登录")
            || message.contains("重试") || message.contains("无法")
    }

    private var profileHub: some View {
        ProfileHubView(
            profileCount: store.profiles.count,
            needsReLoginCount: needsReLoginCount,
            previewCount: cachedPreviewCount,
            lastBackupText: lastSyncTimestamp > 0 ? syncTimeText(lastSyncTimestamp) : "尚未备份",
            lastSyncText: lastSyncTimestamp > 0 ? "上次同步 \(syncTimeText(lastSyncTimestamp))" : "尚未同步",
            syncAccountText: SyncClient.storedEmail() ?? "未登录",
            noteTemplateCount: noteTemplates.templates.count,
            visitedPageCount: store.profiles.reduce(0) { total, profile in
                total + visitedPageStore.pages(for: profile.id).count
            },
            versionText: "\(appVersionText)",
            areMessagePreviewsRevealed: $areMessagePreviewsRevealed,
            backgroundIntensity: $backgroundIntensity,
            usesCompactCards: $usesCompactCards,
            startsInGrid: Binding(
                get: { storedListLayout == ProfileListLayout.grid.rawValue },
                set: { storedListLayout = $0 ? ProfileListLayout.grid.rawValue : ProfileListLayout.list.rawValue }
            ),
            actions: hubActions
        )
    }

    private var appVersionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private func syncTimeText(_ timestamp: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    private var hubActions: ProfileHubActions {
        var actions = ProfileHubActions()
        actions.openBrain = { isShowingBrain = true }
        actions.openSessionCheck = { isShowingSessionCheck = true }
        actions.openMessages = { openInboxTab() }
        actions.openRooms = { isShowingRoom = true }
        actions.openBroadcast = { isShowingBroadcast = true }
        actions.openNotebook = { isShowingNotebook = true }
        actions.openEncryptedBackup = { beginEncryptedBackupExport() }
        actions.openICloudBackup = {
            backupToICloudNow()
        }
        actions.openSync = { isShowingSyncSheet = true }
        actions.openWebDAV = { isShowingWebDAV = true }
        actions.openGistHTTPSync = { isShowingGistHTTPSync = true }
        actions.openLocalTransfer = { isShowingLocalTransfer = true }
        actions.openSyncQRCode = { isShowingSyncQRCode = true }
        actions.openImportBackup = { isImportingBackup = true }
        actions.importCookies = { storedShellTab = AppShellTab.accounts.rawValue }
        actions.openTintSettings = { isShowingTintSettings = true }
        actions.openIconSettings = { isShowingIconSettings = true }
        actions.openCustomTintPalette = { isShowingCustomTintPalette = true }
        actions.openBackgroundSettings = { isShowingBackgroundSettings = true }
        actions.openSettings = { isShowingSettings = true }
        actions.openAccountLinks = {
            accountLinkStartID = nil
            isShowingAccountLinks = true
        }
        actions.openNoteTemplates = { isShowingNoteTemplates = true }
        actions.openMCP = { isShowingMCP = true }
        actions.openMCPServer = { isShowingMCPServer = true }
        actions.openRemoteChat = { isShowingRemoteChat = true }
        actions.openSiteAdapters = { isShowingSiteAdapters = true }
        actions.openCrashLog = {
            if let log = CrashLogger.previousLog() {
                previousCrashLogForViewer = log
                isShowingCrashLog = true
            } else {
                batchFavoriteMessage = "没有闪退记录"
            }
        }
        actions.checkForUpdate = {
            Task { @MainActor in
                do {
                    let info = try await UpdateChecker.check()
                    batchFavoriteMessage = info.isNewer
                        ? "发现新版本 \(info.latestVersion)"
                        : "已是最新版本"
                } catch {
                    batchFavoriteMessage = "检查更新失败，请稍后再试"
                }
            }
        }
        actions.sendFeedback = {
            if let url = URL(string: "https://github.com/LUNBATiC/Muse-Accounts-iOS/issues") {
                UIApplication.shared.open(url)
            }
        }
        actions.clearPreviews = { isShowingClearPreviewsConfirmation = true }
        actions.clearMessageHistory = { isShowingClearHistoryConfirmation = true }
        actions.clearVisitedPages = { isShowingClearVisitedConfirmation = true }
        actions.clearSessions = { isShowingClearAllSessionsConfirmation = true }
        return actions
    }

    /// Every filter dimension the list already had, shown in the full filter page.
    private var filterSheetSections: [AppFilterSection] {
        var sections: [AppFilterSection] = [
            AppFilterSection(
                title: "收藏",
                options: ProfileFavoriteFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: $storedFavoriteFilter
            ),
            AppFilterSection(
                title: "置顶",
                options: ProfilePinnedFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: $storedPinnedFilter
            ),
            AppFilterSection(
                title: "归档",
                options: ProfileArchivedFilter.allCases.map {
                    AppFilterOption(
                        value: $0.rawValue,
                        title: $0.title,
                        count: $0 == .archived ? archivedProfiles.count : unarchivedProfiles.count
                    )
                },
                selection: $storedArchivedFilter
            ),
            AppFilterSection(
                title: "账号状态",
                options: [
                    AppFilterOption(value: "all", title: "不限"),
                    AppFilterOption(value: "needsReLogin", title: "需重新登录", count: needsReLoginCount),
                    AppFilterOption(value: "newMessages", title: "有新消息", count: newMessageAccountCount)
                ],
                selection: Binding(
                    get: { needsReLoginOnly ? "needsReLogin" : (newMessagesOnly ? "newMessages" : "all") },
                    set: { value in
                        needsReLoginOnly = value == "needsReLogin"
                        newMessagesOnly = value == "newMessages"
                    }
                )
            ),
            AppFilterSection(
                title: "打开状态",
                options: ProfileOpenedFilter.allCases.map {
                    AppFilterOption(
                        value: $0.rawValue,
                        title: $0.title,
                        count: $0 == .opened ? openedAccountCount : (
                            $0 == .neverOpened ? neverOpenedAccountCount : store.profiles.count
                        )
                    )
                },
                selection: $storedOpenedFilter
            ),
            AppFilterSection(
                title: "消息预览",
                options: ProfilePreviewFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: $storedPreviewFilter
            ),
            AppFilterSection(
                title: "直连对话",
                options: ProfileDirectChatFilter.allCases.map {
                    AppFilterOption(
                        value: $0.rawValue,
                        title: $0.title,
                        count: $0 == .withDirectChat ? directChatAccountCount : (
                            $0 == .withoutDirectChat ? noDirectChatAccountCount : store.profiles.count
                        )
                    )
                },
                selection: Binding(
                    get: { directChatFilter.rawValue },
                    set: { directChatFilter = ProfileDirectChatFilter(rawValue: $0) ?? .all }
                )
            ),
            AppFilterSection(
                title: "备注",
                options: ProfileNoteFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: Binding(
                    get: { noteFilter.rawValue },
                    set: { noteFilter = ProfileNoteFilter(rawValue: $0) ?? .all }
                )
            ),
            AppFilterSection(
                title: "用量",
                options: ProfileQuotaFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: Binding(
                    get: { quotaFilter.rawValue },
                    set: { quotaFilter = ProfileQuotaFilter(rawValue: $0) ?? .all }
                )
            ),
            AppFilterSection(
                title: "用量范围",
                options: ProfileQuotaRangeFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: Binding(
                    get: { quotaRangeFilter.rawValue },
                    set: { quotaRangeFilter = ProfileQuotaRangeFilter(rawValue: $0) ?? .all }
                )
            ),
            AppFilterSection(
                title: "用量更新时间",
                options: ProfileQuotaUpdatedFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: Binding(
                    get: { quotaUpdatedFilter.rawValue },
                    set: { quotaUpdatedFilter = ProfileQuotaUpdatedFilter(rawValue: $0) ?? .all }
                )
            ),
            AppFilterSection(
                title: "备注模板",
                options: [AppFilterOption(value: "", title: "全部备注", count: store.profiles.count)]
                    + noteTemplates.templates.map { template in
                        AppFilterOption(
                            value: "template:\(template.text)",
                            title: template.text,
                            count: noteTemplateCount(template.text)
                        )
                    }
                    + [AppFilterOption(value: "other", title: "其他备注", count: otherNoteAccountCount)],
                selection: Binding(
                    get: {
                        switch noteTemplateFilter {
                        case .all: return ""
                        case .template(let text): return "template:\(text)"
                        case .other: return "other"
                        }
                    },
                    set: { value in
                        if value.isEmpty {
                            noteTemplateFilter = .all
                        } else if value == "other" {
                            noteTemplateFilter = .other
                        } else if value.hasPrefix("template:") {
                            noteTemplateFilter = .template(String(value.dropFirst("template:".count)))
                        }
                    }
                )
            ),
            AppFilterSection(
                title: "最近打开",
                options: ProfileLastOpenedFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: $storedLastOpenedFilter
            ),
            AppFilterSection(
                title: "最近访问",
                options: ProfileVisitedPagesFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: $storedVisitedPagesFilter
            ),
            AppFilterSection(
                title: "上次访问",
                options: ProfileLastVisitedFilter.allCases.map {
                    AppFilterOption(value: $0.rawValue, title: $0.title)
                },
                selection: $storedLastVisitedFilter
            ),
            AppFilterSection(
                title: "网站",
                options: [AppFilterOption(value: "", title: "全部网站")]
                    + siteHosts.map { host in
                        AppFilterOption(value: host, title: host, count: siteCount(host))
                    },
                selection: $storedSelectedSiteHost
            ),
            AppFilterSection(
                title: "最近访问的网站",
                options: [AppFilterOption(value: "", title: "全部网站")]
                    + visitedPageSiteHosts.map { host in
                        AppFilterOption(
                            value: host,
                            title: host,
                            count: visitedPageSiteAccountCount(host)
                        )
                    },
                selection: $storedVisitedSiteHost
            )
        ]
        sections.append(
            AppFilterSection(
                title: "编组",
                options: [AppFilterOption(value: "", title: "全部编组", count: scopedAccountCount)]
                    + groups.map { group in
                        AppFilterOption(value: group, title: group, count: workspaceCount(group))
                    },
                selection: $storedSelectedGroup
            )
        )
        return sections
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
            .safeAreaInset(edge: .top, spacing: 0) {
                if !isSelectingProfiles {
                    listTopChrome
                }
            }
            .safeAreaInset(edge: .bottom) {
                listBottomNotice
            }
                .toolbar {
                    accountListToolbar
                }
    }

    /// 顶部区域只保留搜索框（点放大镜后出现）和真正筛选时的一行简短提示，
    /// 编组、筛选、需登录、消息与同步都收进导航栏的菜单里，主界面保持干净。
    private var listTopChrome: some View {
        VStack(spacing: 0) {
            if isSearching {
                searchBar
            } else if hasActiveFilters {
                activeFiltersSummary
            }
        }
    }

    /// 筛选生效时的一行提示：点按打开筛选页，右侧可直接清除全部筛选。
    private var activeFiltersSummary: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.selectionChanged()
                isShowingFilterSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("已筛选 \(activeFilterCount) 项 · 显示 \(visibleProfiles.count) 个")
                        .font(.system(size: AppDesignTokens.captionSize, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(AppTint.activeColor)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("已启用 \(activeFilterCount) 项筛选，当前显示 \(visibleProfiles.count) 个账号，点按查看筛选")

            Spacer(minLength: 6)

            Button {
                resetAllFilters()
            } label: {
                Text("清除")
                    .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清除全部筛选")
        }
        .padding(.horizontal, AppDesignTokens.horizontalPadding)
        .padding(.vertical, 6)
    }

    /// 当前生效的全部筛选数量，包括快捷筛选项。
    private var activeFilterCount: Int {
        var count = extraActiveFilterCount
        if favoriteFilter == .favorites { count += 1 }
        if pinnedFilter == .pinned { count += 1 }
        if needsReLoginOnly { count += 1 }
        if newMessagesOnly { count += 1 }
        return count
    }

    /// 除了这两处快捷入口外，还在生效的筛选数量。
    private var extraActiveFilterCount: Int {
        var count = 0
        if archivedFilter != .active { count += 1 }
        if selectedGroup != nil { count += 1 }
        if activeSiteHost != nil { count += 1 }
        if activeVisitedPageSiteHost != nil { count += 1 }
        if previewFilter != .all { count += 1 }
        if noteFilter != .all { count += 1 }
        if openedFilter != .all { count += 1 }
        if quotaFilter != .all { count += 1 }
        if quotaRangeFilter != .all { count += 1 }
        if quotaUpdatedFilter != .all { count += 1 }
        if noteTemplateFilter != .all { count += 1 }
        if lastOpenedFilter != .all { count += 1 }
        if visitedPagesFilter != .all { count += 1 }
        if directChatFilter != .all { count += 1 }
        if lastVisitedFilter != .all { count += 1 }
        return count
    }

    /// 顶部左侧标题：当前是全部还是某个编组，点按直接切换编组。
    private var accountTitleMenu: some View {
        Menu {
            Button {
                storedSelectedGroup = ""
            } label: {
                Label("全部账号（\(scopedAccountCount)）", systemImage: selectedGroup == nil ? "checkmark" : "folder")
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
            if !archivedProfiles.isEmpty {
                Divider()
                // 归档的账号不在默认列表里，直接从标题这里给出入口和数量，
                // 免得看起来像“账号少了”。
                Button {
                    Haptics.selectionChanged()
                    storedArchivedFilter = archivedFilter == .archived
                        ? ProfileArchivedFilter.active.rawValue
                        : ProfileArchivedFilter.archived.rawValue
                    normalizeArchivedFilter()
                } label: {
                    let title = "已归档（\(archivedProfiles.count)）"
                    if archivedFilter == .archived {
                        Label("取消查看" + title, systemImage: "archivebox.fill")
                    } else {
                        Label(title, systemImage: "archivebox")
                    }
                }
                if archivedFilter == .archived {
                    Button {
                        Haptics.buttonTap()
                        isShowingUnarchiveAllConfirmation = true
                    } label: {
                        Label("恢复全部已归档账号", systemImage: "arrow.uturn.backward")
                    }
                }
            }
            Divider()
            Button {
                isShowingWorkspaceManager = true
            } label: {
                Label("管理编组", systemImage: "folder.badge.gearshape")
            }
        } label: {
            HStack(spacing: 5) {
                Text(selectedGroup ?? "全部账号")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(selectedGroup.map { "当前编组：\($0)，点按切换" } ?? "全部账号，点按切换编组")
    }

    private var addAccountButton: some View {
        AppAnimatedIconButton(icon: "plus", accessibilityLabel: "添加账号") {
            presentEditor(for: nil)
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
            .onChange(of: visibleProfileIDs) { _, _ in
                // 列表重新加载（换筛选或搜索）时，用量详情收起。
                expandedQuotaIDs.removeAll()
            }
            .onChange(of: navigationPath) { previousPath, newPath in
                LocalNotices.shared.activeProfileID = newPath.last
                if let openedID = newPath.last, openedID != previousPath.last {
                    markInboxRead(openedID)
                }
                if newPath.isEmpty {
                    pendingVisitedAddress = nil
                }
                if !previousPath.isEmpty, newPath.isEmpty {
                    Haptics.accountClosed()
                    expandedPreviewIDs.removeAll()
                    expandedNoteIDs.removeAll()
                    expandedQuotaIDs.removeAll()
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
            ProfileEditorView(profile: editorProfile) { name, note, group, avatarData, siteAddress, proxy, webIdentity in
                if let editorProfile {
                    store.update(
                        editorProfile.id,
                        name: name,
                        note: note,
                        group: group,
                        avatarData: avatarData,
                        siteAddress: siteAddress,
                        webTimeZone: webIdentity.timeZone,
                        webLanguage: webIdentity.language,
                        webUserAgent: webIdentity.userAgent
                    )
                    if ProfileProxyStore.shared.save(proxy, for: editorProfile.id) {
                        MusePagePool.shared.evict(editorProfile.id)
                    }
                } else {
                    let profile = store.add(
                        name: name,
                        note: note,
                        group: group,
                        avatarData: avatarData,
                        siteAddress: siteAddress,
                        webTimeZone: webIdentity.timeZone,
                        webLanguage: webIdentity.language,
                        webUserAgent: webIdentity.userAgent
                    )
                    ProfileProxyStore.shared.save(proxy, for: profile.id)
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
                isICloudAvailable: ICloudBackup.isAvailable,
                keychainBackupFailed: keychainBackupFailed,
                accountsWithPreviewCount: visiblePreviewCount,
                newestPreviewAt: newestPreviewAt,
                newestQuotaAt: newestQuotaAt,
                accountProfiles: store.profiles,
                onClearAllNotes: { store.clearAllNotes() },
                onClearAllQuotas: { store.clearAllQuotas() },
                onClearArchivedAccounts: { clearAllArchivedAccounts() },
                onClearAllOpenedRecords: { clearAllOpenedRecords() },
                onClearAllPins: { clearAllPins() },
                onClearAllFavorites: { clearAllFavorites() },
                onClearAllPreviews: {
                    store.clearAllMessagePreviews()
                    expandedPreviewIDs.removeAll()
                },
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
                },
                onOpenAccount: { profileID in
                    isShowingSettings = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        openAccount(profileID)
                    }
                }
            )
        }
        .sheet(isPresented: $isShowingAccountLinks) {
            AccountLinksView(store: store, initialAccountID: accountLinkStartID)
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingWorkspaceManager) {
            WorkspaceManagerView(store: store)
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingSyncSheet) {
            SyncAccountView(
                profiles: store.profiles,
                realtimeSync: realtimeSync,
                onUpload: { await uploadToSync() },
                onDownload: { await downloadFromSync() }
            )
        }
        .sheet(isPresented: $isShowingBackgroundSettings) {
            AccountListBackgroundSettingsView(store: backgroundStore)
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingTintSettings) {
            AppTintSettingsView()
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingIconSettings) {
            AppIconSettingsView()
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(item: $profileForHistory) { profile in
            PreviewHistoryView(profile: profile) { markdown in
                notesExportDocument = VisitedPagesTextDocument(text: markdown)
                notesExportFilename = "\(sanitizedFilename(profile.name))-消息记录"
                isExportingNotes = true
            }
        }
        .sheet(item: $profileForCookieImport) { profile in
            CookieImportView(profile: profile) { written in
                if written > 0 {
                    batchFavoriteMessage = "已为 \(profile.name) 写入 \(written) 条 Cookie，重新打开账号即可生效"
                    MusePagePool.shared.evict(profile.id)
                }
            }
        }
        .sheet(isPresented: $isShowingSessionCheck) {
            SessionCheckView(profiles: store.profiles) { outcomes in
                finishSessionCheck(outcomes)
            }
            .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingSyncQRCode) {
            SyncQRCodeSheet()
                .presentationBackground(.ultraThinMaterial)
        }
        .fullScreenCover(isPresented: $isShowingNotebook) {
            NotebookView()
        }
        .fullScreenCover(isPresented: $isShowingRoom) {
            RoomView(profiles: store.profiles.filter { !$0.isArchived })
        }
        .sheet(isPresented: $isShowingBroadcast) {
            BroadcastView(store: store) { profileID in
                isShowingBroadcast = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(320))
                    if let profile = store.profile(with: profileID) {
                        profileForDirectChat = profile
                    }
                }
            }
            .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingBrain) {
            BrainView()
        }
        .sheet(isPresented: $isShowingMCP) {
            MCPView()
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingMCPServer) {
            MCPServerView()
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingRemoteChat) {
            RemoteChatView()
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingWebDAV) {
            WebDAVBackupView(
                makeBackupData: {
                    try ProfileBackupDocument(
                        profiles: store.profiles,
                        settings: currentAppSettingsBackup,
                        visitedPages: VisitedPageStore.shared.pagesByProfileID(for: store.profiles)
                    ).data
                },
                onDownload: { data in
                    // The same path a chosen file takes: an encrypted file asks for its
                    // password, anything else opens the workspace picker.
                    if EncryptedBackup.isEncrypted(data) {
                        pendingEncryptedImportData = data
                        isShowingEncryptedImportPassword = true
                    } else {
                        do {
                            try applyImportedBackupData(data)
                        } catch {
                            presentBackupError(error)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $isShowingGistHTTPSync) {
            GistHTTPSyncView(
                profileCount: store.profileCount,
                makeBackupData: {
                    try ProfileBackupDocument(
                        profiles: store.profiles,
                        settings: currentAppSettingsBackup,
                        visitedPages: VisitedPageStore.shared.pagesByProfileID(for: store.profiles)
                    ).data
                },
                onDownload: { data in
                    // 和 WebDAV 下载一样：加密文件先问密码，其他交给现有导入流程。
                    if EncryptedBackup.isEncrypted(data) {
                        pendingEncryptedImportData = data
                        isShowingEncryptedImportPassword = true
                    } else {
                        do {
                            try applyImportedBackupData(data)
                        } catch {
                            presentBackupError(error)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $isShowingLocalTransfer) {
            LocalTransferView(
                makeBackupData: {
                    try ProfileBackupDocument(
                        profiles: store.profiles,
                        settings: currentAppSettingsBackup,
                        visitedPages: VisitedPageStore.shared.pagesByProfileID(for: store.profiles)
                    ).data
                },
                onDownload: { data in
                    if EncryptedBackup.isEncrypted(data) {
                        pendingEncryptedImportData = data
                        isShowingEncryptedImportPassword = true
                    } else {
                        do {
                            try applyImportedBackupData(data)
                        } catch {
                            presentBackupError(error)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $isShowingFilterSheet) {
            AppFilterSheet(sections: filterSheetSections)
        }
        .sheet(isPresented: $isShowingCustomTintPalette) {
            CustomTintPaletteView()
                .presentationBackground(.ultraThinMaterial)
        }
        .confirmationDialog(
            "清除全部消息记录？",
            isPresented: $isShowingClearHistoryConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除记录", role: .destructive) {
                PreviewHistoryStore.shared.clearAll()
                batchFavoriteMessage = "已清除全部消息记录"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除本机保存的消息记录；账号、备注、工作区、收藏、设置、预览和 Muse 会话都会保留。")
        }
        .confirmationDialog(
            "清除全部最近访问？",
            isPresented: $isShowingClearVisitedConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除最近访问", role: .destructive) {
                visitedPageStore.clearAll()
                batchFavoriteMessage = "已清除全部最近访问"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除每个账号保存的最近访问页面；名称、备注、工作区、收藏、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
        }
        .sheet(isPresented: $isShowingNoteTemplates) {
            NoteTemplatesView(profiles: store.profiles) { profileID in
                isShowingNoteTemplates = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(320))
                    openAccount(profileID)
                }
            }
        }
        .sheet(isPresented: $isShowingSiteAdapters) {
            SiteAdapterSettingsView()
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingCrashLog) {
            if let log = previousCrashLogForViewer {
                CrashLogView(log: log) {
                    previousCrashLogForViewer = nil
                    isShowingCrashLog = false
                }
            }
        }
        .sheet(isPresented: $isShowingEncryptedExportPassword) {
            BackupPasswordSheet(
                title: "设置备份密码",
                message: "这份加密备份会连同账号资料、备注、最近访问和设置一起封进文件；只有输入同一密码才能打开。密码不会保存在任何地方。",
                confirmTitle: "加密导出",
                profileCount: nil
            ) { password in
                writeEncryptedBackup(password: password)
            }
        }
        .sheet(isPresented: $isShowingEncryptedImportPassword) {
            BackupPasswordSheet(
                title: "输入备份密码",
                message: "这是一个加密备份，请输入当初导出时设置的密码。",
                confirmTitle: "打开",
                profileCount: pendingEncryptedImportData.flatMap { EncryptedBackup.profileCount(in: $0) }
            ) { password in
                openEncryptedBackup(password: password)
            }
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
        .tint(AppTint.activeColor)
    }

    /// 切到后台／应用切换器时盖住整个界面，连底部导航一起藏起来。
    private var switcherCover: some View {
        ZStack {
            Color(red: 0.045, green: 0.045, blue: 0.055)
                .ignoresSafeArea()
            LockBackgroundImage(slot: .switcher)
            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.title)
                    .foregroundStyle(.secondary)
                Text("Turbo")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
        }
        .ignoresSafeArea()
        .transition(.opacity)
        .allowsHitTesting(false)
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
        .modifier(
            EditNoteAlert(
                profile: $profileToEditNote,
                noteText: $editNoteText,
                onSave: { profile, text in
                    store.setNote([profile.id], note: text)
                }
            )
        )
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
        .confirmationDialog(
            "清除 \(profileToClearQuota?.name ?? "") 的用量记录？",
            isPresented: Binding(
                get: { profileToClearQuota != nil },
                set: { isPresented in
                    if !isPresented {
                        profileToClearQuota = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("清除用量", role: .destructive) {
                if let profile = profileToClearQuota {
                    store.clearQuota(profile.id)
                }
                profileToClearQuota = nil
            }
            Button("取消", role: .cancel) {
                profileToClearQuota = nil
            }
        } message: {
            Text("只会清除该账号保存的用量文字和更新时间；名称、备注、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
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
            "把 \(archivedProfiles.count) 个已归档账号全部恢复到列表？",
            isPresented: $isShowingUnarchiveAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("恢复全部") {
                unarchiveAllProfiles()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("恢复后它们会重新出现在账号列表里，名称、备注、工作区、收藏、头像、置顶状态、消息预览和 Muse 会话都不变。")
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
            "清除所选 \(selectedAccountsWithOpenedRecordCount) 个账号的打开记录？",
            isPresented: $isShowingBatchOpenedClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除打开记录", role: .destructive) {
                clearOpenedRecordsForSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会把所选账号的打开状态和上次打开时间恢复为未打开；名称、备注、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、已保存的 Muse 会话和设置都会保留。")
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
        .confirmationDialog(
            "清除所选 \(selectedAccountsWithQuotaCount) 个账号的用量记录？",
            isPresented: $isShowingBatchQuotaClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除用量", role: .destructive) {
                clearQuotasForSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除这些账号保存的用量文字和更新时间；名称、备注、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
        }
        .confirmationDialog(
            "清除所选 \(selectedAccountsWithDirectMessagesCount) 个账号的直连对话？",
            isPresented: $isShowingBatchDirectHistoryClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除直连对话", role: .destructive) {
                clearDirectMessagesForSelection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除这些账号在本机保存的直连对话消息；名称、备注、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、已保存的附件文件、账号资料和 Muse 会话都会保留。")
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
        .fileExporter(
            isPresented: $isExportingDirectChat,
            document: directChatExportDocument,
            contentType: .plainText,
            defaultFilename: directChatExportFilename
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
            ToolbarItem(placement: .topBarLeading) {
                accountTitleMenu
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                searchToggleButton
                addAccountButton
                profileOptionsMenu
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
        let profiles = visibleProfiles
        return ScrollView {
            if profiles.isEmpty {
                ContentUnavailableView {
                    Label(
                        emptyListTitle,
                        systemImage: normalizedSearchText.isEmpty ? "person.crop.rectangle.stack" : "magnifyingglass"
                    )
                } description: {
                    Text(emptyListDescription)
                } actions: {
                    if normalizedSearchText.isEmpty, !hasActiveFilters {
                        Button {
                            presentEditor(for: nil)
                        } label: {
                            Label("添加第一个账号", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            resetAllFilters()
                        } label: {
                            Label("清除全部筛选", systemImage: "line.3.horizontal.decrease.circle")
                        }
                        .buttonStyle(.bordered)
                    }
                }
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
                    LazyVStack(spacing: 12) {
                        ForEach(workspaceSections) { section in
                            workspaceSectionView(section)
                                .padding(.horizontal, 16)
                        }
                    }
                    .padding(.top, 12)
                } else {
                    profileCollection(profiles)
                        .padding(.horizontal, listLayout == .grid ? 16 : 0)
                        .padding(.top, 12)
                }
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .background {
            listBackground
        }
    }

    @ViewBuilder
    private var listBackground: some View {
        AppPageBackdrop()
    }

    @ViewBuilder
    private func workspaceSectionView(_ section: WorkspaceProfileSection) -> some View {
        let isExpanded = !collapsedWorkspaceGroups.contains(section.workspace)
        VStack(spacing: 0) {
            WorkspaceSectionHeader(
                title: section.title,
                workspace: section.workspace,
                count: section.profiles.count,
                isExpanded: isExpanded,
                onToggle: {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.80)) {
                        toggleWorkspaceExpansion(section.workspace)
                    }
                }
            )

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
        let isSelected = selectedProfileIDs.contains(profile.id)
        let isDragged = draggedProfileID == profile.id
        let card = profileRow(profile)
            .padding(.horizontal, 14)
            .padding(.vertical, usesCompactCards ? 4 : 10)
            .glassSurface(
                glow: isSelected ? Color.accentColor : nil
            )
            .scaleEffect(isDragged ? 1.035 : 1)
            .padding(.horizontal, 16)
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
            LazyVStack(spacing: 12) {
                ForEach(profiles, id: \.id) { profile in
                    profileCard(profile)
                }
            }
        case .grid:
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 12),
                    count: gridColumnCount
                ),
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
                .scaleEffect(draggedProfileID == profile.id ? 1.04 : 1)
                .animation(.spring(response: 0.36, dampingFraction: 0.74), value: draggedProfileID == profile.id)
                .onDrag { NSItemProvider(object: profile.id.uuidString as NSString) }
        } else {
            profileTileContent(profile)
        }
    }

    private func profileTileContent(_ profile: MuseProfile) -> some View {
        ProfileTileContent(
            profile: profile,
            isSelectingProfiles: isSelectingProfiles,
            isSelected: selectedProfileIDs.contains(profile.id),
            isInUse: navigationPath.last == profile.id,
            areMessagePreviewsRevealed: areMessagePreviewsRevealed,
            isNoteExpanded: expandedNoteIDs.contains(profile.id),
            isPreviewExpanded: expandedPreviewIDs.contains(profile.id),
            hasVisitedPages: hasSavedVisitedPages(profile),
            hasDirectChat: hasSavedDirectChat(profile),
            hasNote: hasSavedNote(profile),
            onTap: {
                if isSelectingProfiles {
                    toggleSelection(of: profile)
                } else {
                    Haptics.accountOpened()
                    pendingVisitedAddress = nil
                    navigationPath.append(profile.id)
                }
            },
            onToggleFavorite: {
                store.toggleFavorite(profile.id)
                Haptics.accountOpened()
            },
            onTogglePin: {
                store.togglePin(profile.id)
                Haptics.accountOpened()
            },
            onEditNote: {
                Haptics.buttonTap()
                editNoteText = profile.note
                profileToEditNote = profile
            },
            onToggleNoteExpansion: { toggleNoteExpansion(profile) },
            onTogglePreviewExpansion: { togglePreviewExpansion(profile) },
            isQuotaExpanded: expandedQuotaIDs.contains(profile.id),
            onToggleQuotaExpansion: { toggleQuotaExpansion(profile) }
        ) {
            profileActionMenuItems(profile)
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
                    Label("全部工作区（\(scopedAccountCount)）", systemImage: "checkmark")
                } else {
                    Text("全部工作区（\(scopedAccountCount)）")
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

    /// Groups accounts by whether their private note equals a saved template.
    private var noteTemplateFilterMenu: some View {
        Menu {
            Button {
                Haptics.selectionChanged()
                noteTemplateFilter = .all
            } label: {
                let title = "全部备注（\(store.profiles.count)）"
                if noteTemplateFilter == .all {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }

            if !noteTemplates.templates.isEmpty {
                Divider()
                ForEach(noteTemplates.templates) { template in
                    Button {
                        Haptics.selectionChanged()
                        noteTemplateFilter = .template(template.text)
                    } label: {
                        let title = "\(template.text)（\(noteTemplateCount(template.text))）"
                        if noteTemplateFilter == .template(template.text) {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }

            Divider()
            Button {
                Haptics.selectionChanged()
                noteTemplateFilter = .other
            } label: {
                let title = "其他备注（\(otherNoteAccountCount)）"
                if noteTemplateFilter == .other {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
        } label: {
            Image(systemName: noteTemplateFilter == .all ? "square.stack" : "square.stack.3d.up.fill")
                .foregroundStyle(noteTemplateFilter == .all ? Color.primary : Color.accentColor)
        }
        .accessibilityLabel("按备注模板筛选：\(noteTemplateFilterTitle)")
    }

    private func noteTemplateCount(_ text: String) -> Int {
        store.profiles.filter { noteText(of: $0) == text }.count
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
        AppAnimatedIconButton(
            icon: isSearching ? "xmark" : "magnifyingglass",
            accessibilityLabel: isSearching ? "关闭搜索" : "搜索账号"
        ) {
            if isSearching {
                closeSearch()
            } else {
                withAnimation(.spring(response: 0.40, dampingFraction: 0.86)) {
                    isSearching = true
                }
                isSearchFieldFocused = true
            }
        }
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
        AccountListOptionsMenu(
            layoutToggleTitle: listLayout.toggleTitle,
            layoutToggleIcon: listLayout.toggleIcon,
            isGroupingByWorkspace: isGroupingByWorkspace,
            areAllWorkspaceSectionsCollapsed: areAllWorkspaceSectionsCollapsed,
            canToggleWorkspaceSections: !workspaceSectionNames.isEmpty,
            activeFilterCount: activeFilterCount,
            newMessageCount: newMessageAccountCount,
            needsReLoginCount: needsReLoginCount,
            hasOpenNeedsReLoginPages: !openNeedsReLoginPageIDs.isEmpty,
            isRecheckingNeedsLogin: isRecheckingNeedsLogin,
            recheckProgress: recheckLoginDoneCount,
            recheckTotal: recheckLoginTotalCount,
            onToggleLayout: {
                Haptics.buttonTap()
                withAnimation(.easeInOut(duration: 0.25)) {
                    storedListLayout = (listLayout == .list ? ProfileListLayout.grid : .list).rawValue
                }
            },
            onToggleGrouping: {
                Haptics.buttonTap()
                withAnimation(.easeInOut(duration: 0.25)) {
                    isGroupingByWorkspace.toggle()
                }
            },
            onToggleAllWorkspaceSections: {
                Haptics.buttonTap()
                let shouldExpand = areAllWorkspaceSectionsCollapsed
                withAnimation(.easeInOut(duration: 0.2)) {
                    setAllWorkspaceSectionsCollapsed(!shouldExpand)
                }
            },
            onManageWorkspaces: {
                Haptics.buttonTap()
                isShowingWorkspaceManager = true
            },
            onBeginSelection: {
                Haptics.buttonTap()
                beginSelection()
            },
            onOpenListSettings: {
                Haptics.buttonTap()
                isShowingSettings = true
            },
            onOpenFilters: {
                Haptics.buttonTap()
                isShowingFilterSheet = true
            },
            onClearFilters: { resetAllFilters() },
            onOpenMessages: {
                Haptics.buttonTap()
                markInboxSeen()
                openInboxTab()
            },
            onOpenSync: {
                Haptics.buttonTap()
                isShowingSyncSheet = true
            },
            onShowNeedsReLogin: {
                Haptics.selectionChanged()
                needsReLoginOnly = true
                newMessagesOnly = false
            },
            onOpenNeedsReLogin: { openNeedsReLoginAccounts() },
            onCloseNeedsReLoginPages: { closeNeedsReLoginPages() },
            onRecheckNeedsReLogin: { recheckNeedsReLoginAccounts() }
        )
    }

    /// Runs an option after the panel has closed, so a sheet or dialog it opens
    /// does not collide with the panel still being on screen.
    private func runAfterOptionsDismiss(_ action: @escaping () -> Void) {
        isShowingProfileOptions = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
    }

    private var profileOptionsPanel: some View {
        AccountListOptionsPanel(
            layoutToggleTitle: listLayout.toggleTitle,
            layoutToggleIcon: listLayout.toggleIcon,
            isGridLayout: listLayout == .grid,
            gridColumnCount: gridColumnCount,
            isGroupingByWorkspace: isGroupingByWorkspace,
            visibleAccountsWithNoteCount: visibleAccountsWithNoteCount,
            visibleAccountsWithQuotaCount: visibleAccountsWithQuotaCount,
            visibleAccountsWithOpenedRecordCount: visibleAccountsWithOpenedRecordCount,
            canExportTemplateNotes: !noteTemplates.templates.isEmpty,
            canShareTemplateNotes: !noteTemplates.templates.isEmpty,
            syncTitle: SyncClient.storedEmail().map { "云同步（\($0)）" } ?? "云同步",
            onAddAccount: { runAfterOptionsDismiss { presentEditor(for: nil) } },
            onToggleLayout: {
                withAnimation(.easeInOut(duration: 0.25)) {
                    storedListLayout = (listLayout == .list ? ProfileListLayout.grid : .list).rawValue
                }
                isShowingProfileOptions = false
            },
            onSetGridColumnCount: { count in
                Haptics.buttonTap()
                storedGridColumnCount = count == 3 ? 3 : 2
                isShowingProfileOptions = false
            },
            onToggleGrouping: {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isGroupingByWorkspace.toggle()
                }
                isShowingProfileOptions = false
            },
            onManageWorkspaces: { runAfterOptionsDismiss { isShowingWorkspaceManager = true } },
            onOpenSettings: { runAfterOptionsDismiss { isShowingSettings = true } },
            onBeginSelection: { runAfterOptionsDismiss { beginSelection() } },
            onClearAllPreviews: { runAfterOptionsDismiss { isShowingClearPreviewsConfirmation = true } },
            onOpenBackgroundSettings: { runAfterOptionsDismiss { isShowingBackgroundSettings = true } },
            onOpenTintSettings: { runAfterOptionsDismiss { isShowingTintSettings = true } },
            onOpenIconSettings: { runAfterOptionsDismiss { isShowingIconSettings = true } },
            onExportBackup: { runAfterOptionsDismiss { prepareBackupExport() } },
            onExportVisibleList: { runAfterOptionsDismiss { prepareVisibleListExport() } },
            onExportVisibleNotes: { runAfterOptionsDismiss { prepareVisibleNotesExport() } },
            onExportVisibleQuotas: { runAfterOptionsDismiss { prepareVisibleQuotasExport() } },
            onShareVisibleQuotas: { runAfterOptionsDismiss { shareVisibleQuotas() } },
            onExportVisibleOpenedRecords: { runAfterOptionsDismiss { prepareVisibleOpenedRecordsExport() } },
            onExportTemplateNotes: { runAfterOptionsDismiss { isShowingTemplateExportPicker = true } },
            onExportSiteAccounts: { runAfterOptionsDismiss { isShowingSiteExportPicker = true } },
            onShareSiteAccounts: { runAfterOptionsDismiss { isShowingSiteSharePicker = true } },
            onShareTemplateNotes: { runAfterOptionsDismiss { isShowingTemplateSharePicker = true } },
            onShareVisibleNotes: { runAfterOptionsDismiss { shareVisibleNotes() } },
            onShareVisibleList: { runAfterOptionsDismiss { shareVisibleList() } },
            onCopyVisibleList: {
                UIPasteboard.general.string = visibleListText
                isShowingProfileOptions = false
            },
            onOpenSync: { runAfterOptionsDismiss { isShowingSyncSheet = true } },
            onBackupToICloud: {
                backupToICloudNow()
                isShowingProfileOptions = false
            },
            onRestoreFromICloud: {
                guard let contents = ICloudBackup.latest(), !contents.profiles.isEmpty else {
                    batchFavoriteMessage = backupMissingMessage()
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
                let result = store.appendImportedProfiles(restored)
                if let settings = contents.settings { applyImportedSettings(settings) }
                restoreCloudVisitedPages(contents, profiles: restored, targets: result.pageTargets)
                batchFavoriteMessage = restoreFromBackupMessage(
                    added: result.added,
                    skipped: result.skipped,
                    backupCount: contents.profiles.count,
                    archivedCount: contents.profiles.filter(\.isArchived).count
                )
                isShowingProfileOptions = false
            },
            onImportBackup: { runAfterOptionsDismiss { isImportingBackup = true } }
        )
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
            HStack(spacing: 10) {
                Circle()
                    .fill(isSyncFailureMessage(syncStatusMessage) ? Color.orange : Color.green)
                    .frame(width: 8, height: 8)
                Text(syncStatusMessage)
                    .font(.footnote.weight(.medium))
                if isSyncFailureMessage(syncStatusMessage) {
                    Button("重试") {
                        Task { _ = await uploadToSync() }
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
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
            BatchActionsMenu(
                hasSelection: !selectedProfileIDs.isEmpty,
                hasProfiles: !store.profiles.isEmpty,
                shouldUnpinSelection: shouldUnpinSelection,
                shouldUnarchiveSelection: shouldUnarchiveSelection,
                accountsWithNoteCount: selectedAccountsWithNoteCount,
                accountsWithQuotaCount: selectedAccountsWithQuotaCount,
                accountsWithOpenedRecordCount: selectedAccountsWithOpenedRecordCount,
                accountsWithReadableQuotaCount: selectedAccountsWithReadableQuotaCount,
                accountsWithVisitedPagesCount: selectedAccountsWithVisitedPagesCount,
                accountsWithDirectMessagesCount: selectedAccountsWithDirectMessagesCount,
                hasNoteTemplates: !noteTemplates.templates.isEmpty,
                onPin: { applyBatchPin() },
                onArchive: { applyBatchArchive() },
                onMoveToWorkspace: {
                    moveWorkspaceName = ""
                    isShowingMoveWorkspacePrompt = true
                },
                onDuplicate: { duplicateSelectedProfiles() },
                onCopySiteAddresses: { copySelectedSiteAddresses() },
                onSetWebsite: {
                    batchWebsiteAddress = ""
                    isShowingBatchWebsitePrompt = true
                },
                onSetNote: {
                    batchNoteText = ""
                    isShowingBatchNotePrompt = true
                },
                onApplyNoteTemplate: { isShowingBatchTemplatePicker = true },
                onCopyNotes: { copySelectedNotes() },
                onExportNotes: { prepareSelectedNotesExport() },
                onShareNotes: { shareSelectedNotes() },
                onClearNotes: { isShowingBatchNoteClearConfirmation = true },
                onClearQuotas: { isShowingBatchQuotaClearConfirmation = true },
                onClearOpenedRecords: { isShowingBatchOpenedClearConfirmation = true },
                onRefreshQuotas: { refreshQuotasForSelection() },
                onClearPreviews: { isShowingBatchPreviewClearConfirmation = true },
                onExportSelection: { prepareSelectedExport() },
                onCopySummaries: { copySelectedSummaries() },
                onShareSelection: { shareSelectedSummaries() },
                onClearVisitedPages: { isShowingBatchVisitedClearConfirmation = true },
                onExportDirectChat: { prepareSelectedDirectChatExport() },
                onClearDirectMessages: { isShowingBatchDirectHistoryClearConfirmation = true },
                onClearSessions: { isShowingBatchClearConfirmation = true },
                onClearAllSessions: { isShowingClearAllSessionsConfirmation = true },
                onDelete: { isShowingBatchDeleteConfirmation = true }
            )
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

    /// How many selected accounts still have direct chat messages saved locally.
    private var selectedAccountsWithDirectMessagesCount: Int {
        ChatHistoryDatabase.shared.accountsWithDirectMessagesCount(in: selectedProfileIDs)
    }

    /// How many selected accounts still have an opened status or last-opened time.
    private var selectedAccountsWithOpenedRecordCount: Int {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return 0 }
        return store.profiles.filter { profile in
            ids.contains(profile.id) && (profile.hasBeenOpened || profile.lastOpenedAt != nil)
        }.count
    }

    /// How many selected accounts still hold a saved quota record.
    private var selectedAccountsWithQuotaCount: Int {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return 0 }
        return store.profiles.filter { profile in
            ids.contains(profile.id)
                && (profile.quotaText != nil || profile.quotaUpdatedAt != nil)
        }.count
    }

    /// How many selected accounts are on Muse, Hark, Cue, Dot or 小豆, where a quota line can be read.
    private var selectedAccountsWithReadableQuotaCount: Int {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return 0 }
        return store.profiles.filter { profile in
            ids.contains(profile.id)
                && (profile.isMuseSite || profile.isHarkSite || profile.isCueSite
                    || profile.isDotSite || profile.isDoubaoSite)
        }.count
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

    /// Brings every archived account back to the main list at once.
    private func unarchiveAllProfiles() {
        let ids = Set(archivedProfiles.map(\.id))
        guard !ids.isEmpty else { return }
        store.setArchived(ids, isArchived: false)
        storedArchivedFilter = ProfileArchivedFilter.active.rawValue
        batchFavoriteMessage = "已恢复 \(ids.count) 个账号"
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

    /// Sets one saved note template's text as the private note of every selected
    /// account at once, leaving everything else as it is and clearing the selection.
    private func applyBatchNoteTemplate(_ template: NoteTemplate) {
        let count = selectedProfileIDs.count
        guard count > 0 else { return }
        store.setNote(selectedProfileIDs, note: template.text)
        endSelection()
        batchFavoriteMessage = "已将 \(count) 个账号的备注套用为所选模板"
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

    /// Copies only the selected accounts' private notes as plain text, one
    /// account per line, and clears the selection, leaving everything else,
    /// including the saved Muse sessions, as it is.
    private func copySelectedNotes() {
        let text = selectedNotesText
        let count = selectedAccountsWithNoteCount
        guard !text.isEmpty, count > 0 else { return }
        UIPasteboard.general.string = text
        endSelection()
        batchFavoriteMessage = "已复制 \(count) 个账号的备注"
    }

    /// Direct chat blocks of the selected accounts, in the same order they
    /// appear in the current list: the account name first, then one line per
    /// message giving the sender and the message text in order. Line breaks
    /// inside a message are flattened, empty replies are left out, and selected
    /// accounts with no saved messages are skipped.
    private var selectedDirectChatBlocks: [String] {
        let selected = store.profiles.filter { selectedProfileIDs.contains($0.id) }
        return selected.compactMap { profile -> String? in
            let lines = ChatHistoryDatabase.shared.allDirectMessages(profileID: profile.id).compactMap { message -> String? in
                let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let flattened = text
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                return "\(message.role == .user ? "我" : "对方")：\(flattened)"
            }
            guard !lines.isEmpty else { return nil }
            return ([profile.name] + lines).joined(separator: "\n")
        }
    }

    /// Saves only the selected accounts' saved direct chat messages as one
    /// plain-text file, then clears the selection, leaving everything else,
    /// including the saved Muse sessions, as it is.
    private func prepareSelectedDirectChatExport() {
        let blocks = selectedDirectChatBlocks
        guard !blocks.isEmpty else { return }
        directChatExportDocument = VisitedPagesTextDocument(text: blocks.joined(separator: "\n\n"))
        directChatExportFilename = "Muse-Accounts-Selected-Direct-Chat"
        isExportingDirectChat = true
        endSelection()
        batchFavoriteMessage = "已导出 \(blocks.count) 个账号的直连对话"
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

    /// 先不打开网页，直接从账号自己的 Cookie 或 OAuth 令牌读 Muse / Hark / Cue / Dot / 小豆
    /// 的额度与套餐；读不到时再让已经打开的页面读一次它显示的额度／用量。页面没打开、
    /// 还在加载或读不到时保留原来的用量并提示；只动这个账号的用量，不碰其他账号。
    private func refreshQuota(for profile: MuseProfile) {
        guard profile.isMuseSite || profile.isHarkSite || profile.isCueSite
            || profile.isDotSite || profile.isDoubaoSite else {
            return
        }
        Haptics.buttonTap()
        let profileID = profile.id
        let name = profile.name
        let isDoubao = profile.isDoubaoSite
        let isDot = profile.isDotSite
        let isHark = profile.isHarkSite
        let isCue = profile.isCueSite
        Task { @MainActor in
            let outcome: MuseQuotaOutcome
            if isDoubao {
                outcome = await DoubaoQuotaProtocol.fetch(profileID: profileID)
            } else if isDot {
                outcome = await DotQuotaProtocol.fetch(profileID: profileID)
            } else if isCue {
                outcome = await CueQuotaProtocol.fetch(profileID: profileID)
            } else if isHark {
                outcome = await HarkQuotaProtocol.fetch(profileID: profileID)
            } else {
                outcome = await MuseQuotaProtocol.fetch(profileID: profileID)
            }
            switch outcome {
            case .success(let info):
                let text = info.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    refreshQuotaFromPage(profileID: profileID, name: name)
                    return
                }
                MuseQuotaRefresher.apply(.success(info), profileID: profileID, store: store)
                batchFavoriteMessage = "已刷新「\(name)」的用量"
            case .needsAuth:
                MuseQuotaRefresher.apply(.needsAuth, profileID: profileID, store: store)
                batchFavoriteMessage = "「\(name)」需要重新登录"
            case .fallback:
                refreshQuotaFromPage(profileID: profileID, name: name)
            }
        }
    }

    /// 协议这一轮失败时保留原来的网页抓取：只读已经打开的页面，不改账号资料。
    private func refreshQuotaFromPage(profileID: UUID, name: String) {
        guard let page = MusePagePool.shared.pageIfPresent(for: profileID) else {
            batchFavoriteMessage = "没有读到「\(name)」的用量，已保留原来的用量"
            return
        }
        guard !page.webView.isLoading else {
            batchFavoriteMessage = "「\(name)」的页面还在加载，请稍后再试"
            return
        }
        page.refreshQuotaNowForCard { text in
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                batchFavoriteMessage = "没有读到「\(name)」的用量，已保留原来的用量"
                return
            }
            store.updateQuota(profileID, text: text, refreshesTimestamp: true)
            batchFavoriteMessage = "已刷新「\(name)」的用量"
        }
    }

    /// 在多选模式的「更多操作」里刷新所选账号的用量：先不打开网页，用协议读
    /// Muse / Hark / Cue / Dot / 小豆 的额度与套餐；协议失败时才让已经打开的页面读一次它显示的额度／用量。
    /// 没读到或未登录的账号保留原来的用量；资料、预览、最近访问和会话都不动，
    /// 完成后清除选择并用一句提示说明结果。
    private func refreshQuotasForSelection() {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return }
        let selected = store.profiles.filter { ids.contains($0.id) }
        let readable = selected.filter {
            $0.isMuseSite || $0.isHarkSite || $0.isCueSite || $0.isDotSite
                || $0.isDoubaoSite
        }
        guard !readable.isEmpty else { return }
        Haptics.buttonTap()
        let profiles = readable
        let nonMuseCount = selected.count - readable.count
        Task { @MainActor in
            var refreshed = 0
            var skipped = 0
            var unread = nonMuseCount
            for profile in profiles {
                guard store.profile(with: profile.id) != nil else { continue }
                let outcome: MuseQuotaOutcome
                if profile.isDoubaoSite {
                    outcome = await DoubaoQuotaProtocol.fetch(profileID: profile.id)
                } else if profile.isDotSite {
                    outcome = await DotQuotaProtocol.fetch(profileID: profile.id)
                } else if profile.isCueSite {
                    outcome = await CueQuotaProtocol.fetch(profileID: profile.id)
                } else if profile.isHarkSite {
                    outcome = await HarkQuotaProtocol.fetch(profileID: profile.id)
                } else {
                    outcome = await MuseQuotaProtocol.fetch(profileID: profile.id)
                }
                switch outcome {
                case .success(let info):
                    let text = info.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else {
                        unread += 1
                        continue
                    }
                    MuseQuotaRefresher.apply(.success(info), profileID: profile.id, store: store)
                    refreshed += 1
                case .needsAuth:
                    MuseQuotaRefresher.apply(.needsAuth, profileID: profile.id, store: store)
                    unread += 1
                case .fallback:
                    guard let page = MusePagePool.shared.pageIfPresent(for: profile.id) else {
                        unread += 1
                        continue
                    }
                    guard !page.webView.isLoading else {
                        skipped += 1
                        continue
                    }
                    let text: String? = await withCheckedContinuation { continuation in
                        page.refreshQuotaNowForCard { text in
                            continuation.resume(returning: text)
                        }
                    }
                    if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        store.updateQuota(profile.id, text: text, refreshesTimestamp: true)
                        refreshed += 1
                    } else {
                        unread += 1
                    }
                }
            }
            finishBatchQuotaRefresh(refreshed: refreshed, skipped: skipped, unread: unread)
        }
    }

    /// 批量刷新用量结束后给出简短提示并清除多选。
    private func finishBatchQuotaRefresh(refreshed: Int, skipped: Int, unread: Int) {
        var parts: [String] = []
        if refreshed > 0 {
            parts.append("已刷新 \(refreshed) 个账号的用量")
        } else {
            parts.append("没有读到所选账号的用量")
        }
        if skipped > 0 {
            parts.append("\(skipped) 个页面没打开或还在加载")
        }
        if unread > 0 {
            parts.append("\(unread) 个账号没有读到用量，已保留原来的用量")
        }
        batchFavoriteMessage = parts.joined(separator: "；")
        endSelection()
    }

    /// 该账号已保存的用量文字和更新时间，合成一行纯文本；
    /// 没有用量记录时为 nil。
    private func quotaRecordText(for profile: MuseProfile) -> String? {
        let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !quota.isEmpty else { return nil }
        let flattened = quota
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let updated = profile.quotaUpdatedAt.map { formatter.string(from: $0) } ?? "未知"
        return "\(profile.name)｜\(flattened)｜\(updated)"
    }

    /// 只把该账号已保存的用量文字和更新时间以纯文本复制到剪贴板，
    /// 不改动账号、资料、设置、预览、最近访问或 Muse 会话。
    private func copyQuota(for profile: MuseProfile) {
        guard let text = quotaRecordText(for: profile) else { return }
        UIPasteboard.general.string = text
    }

    /// 只把该账号已保存的用量文字和更新时间写成纯文本文件，建议文件名包含账号名，
    /// 不改动账号、资料、设置、预览、最近访问或 Muse 会话。
    private func exportQuota(for profile: MuseProfile) {
        guard let text = quotaRecordText(for: profile) else { return }
        notesExportDocument = VisitedPagesTextDocument(text: text)
        notesExportFilename = "\(sanitizedFilename(profile.name))-用量"
        isExportingNotes = true
    }

    /// 只把该账号已保存的用量文字和更新时间以纯文本分享出去，
    /// 不改动账号、资料、设置、预览、最近访问或 Muse 会话。
    private func shareQuota(for profile: MuseProfile) {
        guard let text = quotaRecordText(for: profile) else { return }
        shareSummaryText = text
        isShowingShareSheet = true
    }

    /// 只把该账号的名称以纯文本复制到剪贴板并给一句提示，
    /// 不改动账号、其资料、设置、预览、备注或 Muse 会话。
    private func copyProfileName(for profile: MuseProfile) {
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        UIPasteboard.general.string = name
        batchFavoriteMessage = "已复制账号名「\(name)」"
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
            copyProfileName(for: profile)
        } label: {
            Label("复制账号名", systemImage: "character.cursor.ibeam")
        }
        Button {
            Haptics.buttonTap()
            markInboxRead(profile.id)
            profileForDirectChat = profile
        } label: {
            Label("直连对话", systemImage: "bubble.left.and.bubble.right")
        }
        .disabled(
            !profile.isMuseSite && !profile.isHarkSite && !profile.isCueSite
                && !profile.isDotSite && !profile.isDoubaoSite
        )
        Button {
            Haptics.buttonTap()
            accountLinkStartID = profile.id
            isShowingAccountLinks = true
        } label: {
            Label("关联账号", systemImage: "link")
        }
        ProfileMessageMenuItems(
            profile: profile,
            areMessagePreviewsRevealed: areMessagePreviewsRevealed,
            onShare: { preview in
                shareSummaryText = preview
                isShowingShareSheet = true
            }
        )
        Button {
            refreshQuota(for: profile)
        } label: {
            Label("刷新用量", systemImage: "arrow.clockwise")
        }
        .disabled(
            !profile.isMuseSite && !profile.isHarkSite && !profile.isCueSite
                && !profile.isDotSite && !profile.isDoubaoSite
        )
        Button {
            Haptics.buttonTap()
            copyQuota(for: profile)
        } label: {
            Label("复制用量", systemImage: "doc.on.doc")
        }
        .disabled(!hasSavedQuota(profile))
        Button {
            Haptics.buttonTap()
            exportQuota(for: profile)
        } label: {
            Label("导出用量", systemImage: "square.and.arrow.up")
        }
        .disabled(!hasSavedQuota(profile))
        Button {
            Haptics.buttonTap()
            shareQuota(for: profile)
        } label: {
            Label("分享用量", systemImage: "square.and.arrow.up")
        }
        .disabled(!hasSavedQuota(profile))
        Button(role: .destructive) {
            Haptics.buttonTap()
            profileToClearQuota = profile
        } label: {
            Label("清除用量", systemImage: "eraser")
        }
        .disabled(!hasSavedQuota(profile))
        ProfileNoteMenuItems(
            profile: profile,
            hasSavedNote: hasSavedNote(profile),
            onExport: { note in
                notesExportDocument = VisitedPagesTextDocument(text: note)
                notesExportFilename = "\(sanitizedFilename(profile.name))-备注"
                isExportingNotes = true
            },
            onShare: { note in
                shareSummaryText = note
                isShowingShareSheet = true
            },
            onEdit: {
                editNoteText = profile.note
                profileToEditNote = profile
            },
            onClear: {
                profileToClearNote = profile
            }
        )
        ProfileVisitedPagesMenuItems(
            profileID: profile.id,
            onOpenNewest: { page in
                pendingVisitedAddress = PendingVisitedAddress(
                    profileID: profile.id,
                    address: page.address
                )
                navigationPath.append(profile.id)
            },
            onClear: {
                profileToClearVisitedPages = profile
            }
        )
        Button {
            Haptics.buttonTap()
            if PreviewHistoryStore.shared.count(for: profile.id) > 0 {
                profileForHistory = profile
            } else {
                batchFavoriteMessage = "这个账号还没有保存的消息记录"
            }
        } label: {
            Label("消息记录", systemImage: "clock.arrow.circlepath")
        }
        Button {
            Haptics.buttonTap()
            profileForCookieImport = profile
        } label: {
            Label("导入登录（Cookie）", systemImage: "key.horizontal")
        }
        ProfileSummaryMenuItems(
            profile: profile,
            summary: profileSummary(profile),
            onShare: {
                shareSummaryText = profileSummary(profile)
                isShowingShareSheet = true
            },
            onExport: {
                prepareBackupExport(for: profile)
            },
            onTogglePreviewHidden: {
                store.toggleMessagePreviewHidden(profile.id)
            }
        )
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
                            isQuotaExpanded: expandedQuotaIDs.contains(profile.id),
                            hasVisitedPages: hasSavedVisitedPages(profile),
                            hasDirectChat: hasSavedDirectChat(profile),
                            isCompact: usesCompactCards,
                            onTogglePreviewExpansion: { togglePreviewExpansion(profile) },
                            onToggleNoteExpansion: { toggleNoteExpansion(profile) },
                            onToggleQuotaExpansion: { toggleQuotaExpansion(profile) }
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
                        isQuotaExpanded: expandedQuotaIDs.contains(profile.id),
                        hasVisitedPages: hasSavedVisitedPages(profile),
                        hasDirectChat: hasSavedDirectChat(profile),
                        isCompact: usesCompactCards,
                        onTogglePreviewExpansion: { togglePreviewExpansion(profile) },
                        onToggleNoteExpansion: { toggleNoteExpansion(profile) },
                        onToggleQuotaExpansion: { toggleQuotaExpansion(profile) }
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
        .onLongPressGesture(minimumDuration: 0.55) {
            guard !isSelectingProfiles, !isSearching else { return }
            Haptics.buttonTap()
            beginSelection()
            toggleSelection(of: profile)
        }
        .padding(.vertical, usesCompactCards ? 2 : 4)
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

    /// Resets only the opened record of every selected account to never opened,
    /// leaving everything else, including the saved Muse sessions, as it is.
    private func clearOpenedRecordsForSelection() {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return }
        let count = selectedAccountsWithOpenedRecordCount
        guard count > 0 else { return }
        store.clearOpenedRecords(ids)
        endSelection()
        batchFavoriteMessage = "已清除 \(count) 个账号的打开记录"
    }

    /// Clears only the saved quota record of every selected account, leaving
    /// everything else, including the saved Muse sessions, as it is.
    private func clearQuotasForSelection() {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return }
        let count = selectedAccountsWithQuotaCount
        guard count > 0 else { return }
        store.clearQuotas(ids)
        endSelection()
        batchFavoriteMessage = "已清除 \(count) 个账号的用量"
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

    /// Clears only the direct chat messages saved locally for every selected
    /// account, leaving everything else, including its Muse session, as it is.
    private func clearDirectMessagesForSelection() {
        let ids = selectedProfileIDs
        guard !ids.isEmpty else { return }
        let count = selectedAccountsWithDirectMessagesCount
        guard count > 0 else { return }
        for id in ids {
            ChatHistoryDatabase.shared.clearDirectMessages(profileID: id)
        }
        endSelection()
        batchFavoriteMessage = "已清除 \(count) 个账号的直连对话"
    }

    /// Brings back the account list and settings saved in a backup on a fresh
    /// install, when this device has no accounts of its own yet. A local file
    /// that just could not be read yet is left alone until it can be read.
    private func restoreFromICloudIfNeeded() async {
        guard store.canRestoreFromCloud else { return }
        // Reading iCloud can wait on the network, so it stays off the main thread
        // and never holds up the first screen.
        let outcome = await Task.detached(priority: .utility) {
            ICloudBackup.loadOutcome()
        }.value
        var contents: ICloudBackup.Contents?
        switch outcome {
        case .decoded(let decoded):
            contents = decoded
        case .corrupt:
            // A backup exists but cannot be read; tell the user apart from "no backup".
            syncStatusMessage = "iCloud 备份文件无法读取，已尝试本机钥匙串备份"
        case .none:
            break
        }
        let keychain = await Task.detached(priority: .utility) {
            KeychainBackup.load()
        }.value
        if let keychain {
            if let cloud = contents {
                let cloudDate = cloud.savedAt ?? .distantPast
                let keychainDate = keychain.savedAt ?? .distantPast
                if keychainDate > cloudDate { contents = keychain }
            } else {
                contents = keychain
            }
        }
        guard let contents, !contents.profiles.isEmpty else { return }
        let restoredCount = store.restoreFromCloud(contents.profiles)
        guard restoredCount > 0 else { return }
        if let settings = contents.settings {
            applyImportedSettings(settings)
        }
        restoreCloudVisitedPages(contents, profiles: contents.profiles)
        batchFavoriteMessage = "已从备份恢复 \(restoredCount) 个账号"
    }

    /// Gives a backup's saved pages back to the accounts it restored. `targets`
    /// maps each backup account to the local account that actually received it,
    /// so pages are never written to a copy the restore skipped.
    private func restoreCloudVisitedPages(
        _ contents: ICloudBackup.Contents,
        profiles: [MuseProfile],
        targets: [UUID: UUID] = [:]
    ) {
        guard let visitedPages = contents.visitedPages else { return }
        for (original, restored) in zip(contents.profiles, profiles) {
            guard let target = restoreTarget(for: restored, in: targets),
                  let pages = visitedPages[original.id.uuidString] else { continue }
            VisitedPageStore.shared.restorePages(pages, for: target)
        }
    }

    /// The local account a restored profile ended up as: the mapping the import
    /// returned, the profile itself when it came back with its own ID, or the
    /// account already saved under the same name and workspace.
    private func restoreTarget(for profile: MuseProfile, in targets: [UUID: UUID]) -> UUID? {
        if let mapped = targets[profile.id] { return mapped }
        if store.profile(with: profile.id) != nil { return profile.id }
        let key = ProfileStore.importKey(for: profile)
        return store.profiles.first { ProfileStore.importKey(for: $0) == key }?.id
    }

    /// 找不到备份时也要说清是哪一种，而不是笼统一句“还没有备份”。
    private func backupMissingMessage() -> String {
        if ICloudBackup.isAvailable {
            return ICloudBackup.hasBackupFile
                ? "iCloud 备份存在但读不出来，钥匙串里也没有可用备份"
                : "iCloud 里还没有备份，钥匙串里也没有"
        }
        return "这台手机的 iCloud 不可用，钥匙串里也没有可用备份"
    }

    /// 恢复结果照实说：真正新增了几个、跳过几个，以及备份里有多少是已归档的。
    private func restoreFromBackupMessage(
        added: Int,
        skipped: Int,
        backupCount: Int,
        archivedCount: Int
    ) -> String {
        var message: String
        if added == 0 {
            message = "备份里的 \(backupCount) 个账号本机都已经有了，没有新增"
        } else {
            message = "已从备份恢复 \(added) 个账号"
        }
        if skipped > 0, added > 0 {
            message += "，跳过本机已有的 \(skipped) 个"
        }
        if archivedCount > 0, added > 0 {
            message += "；其中 \(archivedCount) 个是已归档，在「已归档」里"
        }
        return message
    }

    /// 日常改动后稍等片刻再备份，短时间内的多次改动合并成一次；编码与写盘都在后台。
    private func saveToICloud() {
        scheduleLocalBackup(afterMilliseconds: 200)
    }

    /// 离开前台时不等合并延迟，立刻把最新一份交给后台写。
    private func saveToICloudImmediately() {
        scheduleLocalBackup(afterMilliseconds: nil)
    }

    private func scheduleLocalBackup(afterMilliseconds delay: UInt64?) {
        guard !store.isLoadDeferred else { return }
        cloudBackupTask?.cancel()
        cloudBackupTask = Task { @MainActor in
            if let delay {
                try? await Task.sleep(nanoseconds: delay * 1_000_000)
                guard !Task.isCancelled else { return }
            }
            let outcome = await performLocalBackup()
            guard !Task.isCancelled else { return }
            cloudBackupTask = nil
            applyLocalBackupOutcome(outcome)
        }
    }

    /// 把账号资料、设置和最近访问一起编码后写到 iCloud（不可用时退回本机钥匙串）。
    /// 这些都在后台线程做，主线程只先取一份值类型快照。
    private func performLocalBackup() async -> (cloud: Bool, keychain: Bool) {
        guard !store.isLoadDeferred else { return (false, false) }
        // A list that could not be read yet is never backed up as empty over a
        // good copy, either in iCloud or in the keychain.
        let profiles = store.profiles
        let settings = currentAppSettingsBackup
        let visitedPages = VisitedPageStore.shared.pagesByProfileID(for: profiles)
        return await Task.detached(priority: .utility) { () -> (cloud: Bool, keychain: Bool) in
            let savedToCloud = ICloudBackup.save(
                profiles: profiles,
                settings: settings,
                visitedPages: visitedPages
            )
            if savedToCloud {
                return (cloud: true, keychain: false)
            }
            let savedToKeychain = KeychainBackup.save(
                profiles: profiles,
                settings: settings,
                visitedPages: visitedPages
            )
            return (cloud: false, keychain: savedToKeychain)
        }.value
    }

    private func applyLocalBackupOutcome(_ outcome: (cloud: Bool, keychain: Bool)) {
        if outcome.cloud {
            keychainBackupFailed = false
        } else {
            keychainBackupFailed = !outcome.keychain
        }
    }

    /// 用户点「备份」时立刻做一次，完成后按真实结果提示。
    private func backupToICloudNow() {
        guard !store.isLoadDeferred else {
            batchFavoriteMessage = "备份失败"
            return
        }
        cloudBackupTask?.cancel()
        cloudBackupTask = nil
        Task { @MainActor in
            let outcome = await performLocalBackup()
            applyLocalBackupOutcome(outcome)
            if outcome.cloud {
                batchFavoriteMessage = "已备份到 iCloud"
            } else if outcome.keychain {
                batchFavoriteMessage = "已备份到本机钥匙串"
            } else {
                batchFavoriteMessage = "备份失败"
            }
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
        var accounts = SyncScope.accounts(from: store.profiles)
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

    /// Looks at what a cloud restore would do. A user who just pressed 「从云端拉取」
    /// on the sync page gets the restore straight away: the confirmation alert
    /// hangs on the list underneath that sheet, so asking there left the button
    /// looking broken. An automatic restore still asks, and never uploads over
    /// the cloud.
    private func requestCloudRestore(isAutomatic: Bool) async -> String {
        guard SyncClient.storedToken() != nil else {
            syncStatusMessage = "未登录"
            return "请先登录云同步"
        }
        do {
            let remote = try await SyncClient.fetchRemoteData()
            guard let payload = remote.payload, !payload.accounts.isEmpty else {
                let message = remote.payload == nil ? "云端还没有备份" : "云端备份里没有账号"
                syncStatusMessage = message
                return message
            }
            if isAutomatic, lastSyncTimestamp > 0, let remoteDate = remote.updatedAt,
               remoteDate.timeIntervalSince1970 <= lastSyncTimestamp {
                let message = "云端没有比本地更新的备份"
                syncStatusMessage = message
                return message
            }
            if !isAutomatic {
                return applyCloudRestore(payload, updatedAt: remote.updatedAt)
            }
            pendingCloudRestore = payload
            pendingCloudRestoreUpdatedAt = remote.updatedAt
            cloudRestoreSummary = cloudRestoreSummaryText(for: payload)
            isShowingCloudRestoreConfirm = true
            syncStatusMessage = "请确认是否从云端恢复 \(payload.accounts.count) 个账号"
            return syncStatusMessage
        } catch {
            let message = syncFailureDescription(error)
            syncStatusMessage = message
            return message
        }
    }

    /// What replacing the local list with this cloud copy would cost.
    private func cloudRestoreSummaryText(for payload: SyncClient.Payload) -> String {
        if SyncScope.isLimited {
            let cloudIDs = Set(payload.accounts.map(\.id))
            let kept = store.profiles.filter { !cloudIDs.contains($0.id) }
            return "云端有 \(payload.accounts.count) 个账号（只同步了勾选的账号），本地有 \(store.profileCount) 个账号；没勾选同步的 \(kept.count) 个账号会保留在本机。"
        }
        let localOnly = store.profiles.filter { local in
            !payload.accounts.contains { $0.name == local.name && $0.group == local.group }
        }.count
        return "云端有 \(payload.accounts.count) 个账号，本地有 \(store.profileCount) 个账号；本地有而云端没有的 \(localOnly) 个账号会被替换掉。"
    }

    /// The restore itself. Says how many accounts came back and how many of
    /// them are archived, so a restore that lands in 「已归档」 is not a mystery.
    @discardableResult
    private func applyCloudRestore(_ payload: SyncClient.Payload, updatedAt: Date?) -> String {
        store.backUpBeforeRestore()
        // 只同步了部分账号时，没勾选的那些是本机独有的，恢复时不能一起丢掉。
        if SyncScope.isLimited {
            let cloudIDs = Set(payload.accounts.map(\.id))
            let localOnly = store.profiles.filter { !cloudIDs.contains($0.id) }
            store.replaceFromSync(localOnly + payload.accounts)
        } else {
            store.replaceFromSync(payload.accounts)
        }
        if let settings = payload.settings {
            applyImportedSettings(settings)
        }
        lastSyncTimestamp = updatedAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        lastKnownProfileCount = store.profileCount
        let archivedCount = store.profiles.filter(\.isArchived).count
        let message = archivedCount > 0
            ? "已从云端恢复 \(store.profileCount) 个账号，其中 \(archivedCount) 个在「已归档」里"
            : "已从云端恢复 \(store.profileCount) 个账号"
        syncStatusMessage = message
        return message
    }

    /// 实时通道收到对端的账号资料和设置：按现有同步范围直接应用，不改 Cookie、密码或登录状态。
    private func applyRealtimePayload(_ payload: SyncClient.Payload) {
        guard !store.isLoadDeferred else { return }
        if SyncScope.isLimited {
            let remoteIDs = Set(payload.accounts.map(\.id))
            let localOnly = store.profiles.filter { !remoteIDs.contains($0.id) }
            store.replaceFromSync(localOnly + payload.accounts)
        } else {
            store.replaceFromSync(payload.accounts)
        }
        if let settings = payload.settings {
            applyImportedSettings(settings)
        }
        lastSyncTimestamp = Date().timeIntervalSince1970
        lastKnownProfileCount = store.profileCount
        syncStatusMessage = "已实时同步 \(syncTimeText())"
    }

    /// Replaces the local accounts with the cloud backup after confirmation,
    /// keeping a copy of the current list first so it can be recovered by hand.
    private func confirmCloudRestore() {
        guard let payload = pendingCloudRestore else { return }
        pendingCloudRestore = nil
        _ = applyCloudRestore(payload, updatedAt: pendingCloudRestoreUpdatedAt)
    }

    private func downloadFromSync() async -> String {
        await requestCloudRestore(isAutomatic: false)
    }

    /// What to do with the cloud when the app starts: restore when the local
    /// list is empty, ask before uploading when the list suddenly shrank, and
    /// upload normally otherwise.
    private func automaticSyncOnLaunch() async {
        guard !store.isLoadDeferred else { return }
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

    /// Deletes every archived account along with its saved Muse session,
    /// leaving unarchived accounts and all settings exactly as they are.
    private func clearAllArchivedAccounts() {
        let archived = archivedProfiles
        guard !archived.isEmpty else { return }
        for profile in archived {
            store.delete(profile.id)
        }
        batchFavoriteMessage = "已删除 \(archived.count) 个已归档账号"
    }

    /// Resets every account's opened record to never opened, leaving names,
    /// notes, previews, visited pages and the saved Muse sessions as they are.
    private func clearAllOpenedRecords() {
        let count = store.profiles.filter { $0.hasBeenOpened || $0.lastOpenedAt != nil }.count
        guard count > 0 else { return }
        store.clearAllOpenedRecords()
        batchFavoriteMessage = "已清除 \(count) 个账号的打开记录"
    }

    /// Unpins every account at once, leaving each account's details, records,
    /// previews and saved Muse sessions as they are.
    private func clearAllPins() {
        let count = store.profiles.filter { $0.pinnedAt != nil }.count
        guard count > 0 else { return }
        store.clearAllPins()
        batchFavoriteMessage = "已取消 \(count) 个账号的置顶"
    }

    /// Clears the favorite mark on every account at once, leaving each account's
    /// details, records, previews and saved Muse sessions as they are.
    private func clearAllFavorites() {
        let count = store.profiles.filter(\.isFavorite).count
        guard count > 0 else { return }
        store.clearAllFavorites()
        batchFavoriteMessage = "已取消 \(count) 个账号的收藏"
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
        WorkspaceOrdering.sorted(
            Array(Set(pendingImportProfiles.map(\.group))),
            storedOrder: storedGroupOrder,
            unnamedLast: true
        )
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

    /// Restores the 全部最近访问 sheet's account filter by the account's name,
    /// falling back to all accounts when no account carries that name.
    private func restoreAllVisitedAccount(named name: String?) {
        guard let name, let match = store.profiles.first(where: { $0.name == name }) else {
            UserDefaults.standard.removeObject(forKey: AllVisitedPagesMemory.profileKey)
            return
        }
        UserDefaults.standard.set(match.id.uuidString, forKey: AllVisitedPagesMemory.profileKey)
    }

    /// The name of the account the 全部最近访问 sheet is narrowed to, when it
    /// still has saved pages to list.
    private var selectedAllVisitedAccountName: String? {
        guard let stored = UserDefaults.standard.string(forKey: AllVisitedPagesMemory.profileKey),
              let id = UUID(uuidString: stored),
              !visitedPageStore.pages(for: id).isEmpty else { return nil }
        return store.profiles.first { $0.id == id }?.name
    }

    /// The list settings saved alongside profiles, so a backup can restore them.
    private var currentAppSettingsBackup: AppSettingsBackup {
        let noteTemplates = NoteTemplateStore.shared.templates.map(\.text)
        let webdavFolder = WebDAVSettings.folder.trimmingCharacters(in: .whitespacesAndNewlines)
        let webdavUsername = WebDAVSettings.username.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppSettingsBackup(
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
            lastVisitedFilter: lastVisitedFilter.rawValue,
            noteTemplates: noteTemplates.isEmpty ? nil : noteTemplates,
            defaultNoteTemplate: DefaultNoteTemplate.current?.text,
            noteTemplateFilter: UserDefaults.standard.string(forKey: NoteTemplateUsageFilter.storageKey),
            noteTemplateSort: UserDefaults.standard.string(forKey: NoteTemplateSortOrder.storageKey),
            noteTemplateUsageScope: UserDefaults.standard.string(forKey: NoteTemplateUsageScope.storageKey),
            noteTemplateUsageSort: UserDefaults.standard.string(forKey: NoteTemplateUsageSort.storageKey),
            noteTemplateDetailSort: UserDefaults.standard.string(forKey: NoteTemplateDetailSort.storageKey),
            allVisitedSearch: UserDefaults.standard.string(forKey: AllVisitedPagesMemory.searchKey),
            allVisitedHost: UserDefaults.standard.string(forKey: AllVisitedPagesMemory.hostKey),
            allVisitedTimeRange: UserDefaults.standard.string(forKey: AllVisitedPagesMemory.timeRangeKey),
            allVisitedAccount: selectedAllVisitedAccountName,
            allVisitedGrouping: UserDefaults.standard.string(forKey: AllVisitedPagesGrouping.storageKey),
            directChatRetention: DirectHistoryRetention.current.rawValue,
            webdavFolderURL: webdavFolder.isEmpty ? nil : webdavFolder,
            webdavUsername: webdavUsername.isEmpty ? nil : webdavUsername,
            webdavFilename: webdavFolder.isEmpty ? nil : WebDAVSettings.filename,
            webdavAllowSelfSigned: WebDAVSettings.allowSelfSigned,
            webdavLastSyncAt: WebDAVSettings.lastSyncAt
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
        if let templates = settings.noteTemplates {
            NoteTemplateStore.shared.merge(templates)
        }
        DefaultNoteTemplate.restore(text: settings.defaultNoteTemplate)
        if let value = settings.noteTemplateFilter, NoteTemplateUsageFilter(rawValue: value) != nil {
            UserDefaults.standard.set(value, forKey: NoteTemplateUsageFilter.storageKey)
        }
        if let value = settings.noteTemplateSort, NoteTemplateSortOrder(rawValue: value) != nil {
            UserDefaults.standard.set(value, forKey: NoteTemplateSortOrder.storageKey)
        }
        if let value = settings.noteTemplateUsageScope, NoteTemplateUsageScope(rawValue: value) != nil {
            UserDefaults.standard.set(value, forKey: NoteTemplateUsageScope.storageKey)
        }
        if let value = settings.noteTemplateUsageSort, NoteTemplateUsageSort(rawValue: value) != nil {
            UserDefaults.standard.set(value, forKey: NoteTemplateUsageSort.storageKey)
        }
        if let value = settings.noteTemplateDetailSort, NoteTemplateDetailSort(rawValue: value) != nil {
            UserDefaults.standard.set(value, forKey: NoteTemplateDetailSort.storageKey)
        }
        if let value = settings.allVisitedSearch {
            UserDefaults.standard.set(value, forKey: AllVisitedPagesMemory.searchKey)
        }
        if let value = settings.allVisitedHost {
            UserDefaults.standard.set(value, forKey: AllVisitedPagesMemory.hostKey)
        }
        if let value = settings.allVisitedTimeRange, VisitedPageTimeRange(rawValue: value) != nil {
            UserDefaults.standard.set(value, forKey: AllVisitedPagesMemory.timeRangeKey)
        }
        restoreAllVisitedAccount(named: settings.allVisitedAccount)
        if let value = settings.allVisitedGrouping, AllVisitedPagesGrouping(rawValue: value) != nil {
            UserDefaults.standard.set(value, forKey: AllVisitedPagesGrouping.storageKey)
        }
        if let value = settings.directChatRetention,
           let retention = DirectHistoryRetention(rawValue: value) {
            UserDefaults.standard.set(retention.rawValue, forKey: DirectHistoryRetention.storageKey)
            if let limit = retention.limit {
                ChatHistoryDatabase.shared.trimDirectMessages(keeping: limit)
            }
        }
        if let value = settings.webdavFolderURL {
            WebDAVSettings.folder = value
        }
        if let value = settings.webdavUsername {
            WebDAVSettings.username = value
        }
        if let value = settings.webdavFilename {
            WebDAVSettings.filename = value
        }
        if let value = settings.webdavAllowSelfSigned {
            WebDAVSettings.allowSelfSigned = value
        }
        if let value = settings.webdavLastSyncAt {
            WebDAVSettings.lastSyncAt = value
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

    /// Accounts currently shown that hold a saved opened record.
    private var visibleAccountsWithOpenedRecordCount: Int {
        visibleProfiles.filter { $0.hasBeenOpened || $0.lastOpenedAt != nil }.count
    }

    /// Accounts currently shown that hold a saved quota／usage line.
    private var visibleAccountsWithQuotaCount: Int {
        visibleProfiles.filter { profile in
            let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !quota.isEmpty
        }.count
    }

    /// Every shown account's opened record, one line per account: the account
    /// name first, then whether it was opened and when. Shown accounts without
    /// a record are left out.
    private var visibleOpenedRecordsText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return visibleProfiles.compactMap { profile -> String? in
            guard profile.hasBeenOpened || profile.lastOpenedAt != nil else { return nil }
            let openedState = profile.hasBeenOpened ? "已打开过" : "未打开过"
            let openedAt = profile.lastOpenedAt.map { formatter.string(from: $0) } ?? "未知"
            return "\(profile.name)｜\(openedState)｜\(openedAt)"
        }
        .joined(separator: "\n")
    }

    /// Saves only the shown accounts' opened records as a plain-text file and
    /// leaves everything else, including the saved Muse sessions, as it is.
    private func prepareVisibleOpenedRecordsExport() {
        let text = visibleOpenedRecordsText
        guard !text.isEmpty else { return }
        notesExportDocument = VisitedPagesTextDocument(text: text)
        notesExportFilename = "Muse-Accounts-Visible-Opened-Records"
        isExportingNotes = true
    }

    /// Every shown account's saved quota／usage line and update time, one line per
    /// account: the account name first, then the quota and when it was updated.
    /// Line breaks are flattened, and accounts without a quota line are left out.
    private var visibleQuotaText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return visibleProfiles.compactMap { profile -> String? in
            let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !quota.isEmpty else { return nil }
            let flattened = quota
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            let updated = profile.quotaUpdatedAt.map { formatter.string(from: $0) } ?? "未知"
            return "\(profile.name)｜\(flattened)｜\(updated)"
        }
        .joined(separator: "\n")
    }

    /// Saves only the shown accounts' quota records as a plain-text file and
    /// leaves everything else, including the saved Muse sessions, as it is.
    private func prepareVisibleQuotasExport() {
        let text = visibleQuotaText
        guard !text.isEmpty else { return }
        notesExportDocument = VisitedPagesTextDocument(text: text)
        notesExportFilename = "Muse-Accounts-Visible-Quotas"
        isExportingNotes = true
    }

    /// Shares only the shown accounts' saved quota lines and update times as
    /// plain text, one line per account with a quota record; accounts without
    /// one are skipped and nothing else is changed.
    private func shareVisibleQuotas() {
        let text = visibleQuotaText
        guard !text.isEmpty else { return }
        shareSummaryText = text
        isShowingShareSheet = true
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

    /// Saves the accounts whose private note equals one saved template exactly as
    /// a plain-text file, one line per account with its name and note. When no
    /// account matches, no file is written and a short notice says so.
    private func prepareTemplateNotesExport(_ template: NoteTemplate) {
        let matching = store.profiles.filter {
            $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text
        }
        guard !matching.isEmpty else {
            templateExportNoticeTitle = "没有匹配的账号"
            templateExportNoticeMessage = "还没有账号的备注与「\(template.text)」完全相同，因此没有生成文件。账号、资料、设置和 Muse 会话都保持不变。"
            isShowingTemplateExportNotice = true
            return
        }
        let text = matching.map { profile in
            let note = profile.note
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(profile.name)｜\(note)"
        }
        .joined(separator: "\n")
        notesExportDocument = VisitedPagesTextDocument(text: text)
        notesExportFilename = "Muse-Accounts-Template-Notes"
        isExportingNotes = true
    }

    /// Saves the accounts opened on one chosen site as a plain-text file, one
    /// line per account with its name and workspace, skipping other sites.
    /// When no account uses the site, no file is written and a notice says so.
    private func prepareSiteAccountsExport(_ host: String) {
        let matching = store.profiles.filter { $0.siteHost == host }
        guard !matching.isEmpty else {
            siteExportNoticeTitle = "没有该网站的账号"
            siteExportNoticeMessage = "还没有账号在「\(host)」打开，因此没有生成文件。账号、资料、设置和 Muse 会话都保持不变。"
            isShowingSiteExportNotice = true
            return
        }
        let text = matching.map { profile in
            let workspace = profile.group
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(profile.name)｜\(workspace.isEmpty ? "未分组" : workspace)"
        }
        .joined(separator: "\n")
        notesExportDocument = VisitedPagesTextDocument(text: text)
        notesExportFilename = "Muse-Accounts-\(sanitizedFilename(host))"
        isExportingNotes = true
    }

    /// Shares the accounts opened on one chosen site as plain text, one line per
    /// account with its name and workspace, in the current list order. When no
    /// shown account uses the site, nothing is shared and a notice says so.
    private func shareSiteAccounts(_ host: String) {
        let matching = visibleProfiles.filter { $0.siteHost == host }
        guard !matching.isEmpty else {
            siteExportNoticeTitle = "没有该网站的账号"
            siteExportNoticeMessage = "当前列表里没有在「\(host)」打开的账号，因此没有可分享的内容。账号、资料、设置和 Muse 会话都保持不变。"
            isShowingSiteExportNotice = true
            return
        }
        shareSummaryText = matching.map { profile in
            let workspace = profile.group
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(profile.name)｜\(workspace.isEmpty ? "未分组" : workspace)"
        }
        .joined(separator: "\n")
        isShowingShareSheet = true
    }

    /// Shares the accounts whose private note equals one saved template exactly,
    /// as plain text with the account name and note on each line. When no account
    /// matches, a short notice says so and nothing is shared.
    private func shareAccounts(matching template: NoteTemplate) {
        let matching = store.profiles.filter {
            $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text
        }
        guard !matching.isEmpty else {
            templateExportNoticeTitle = "没有匹配的账号"
            templateExportNoticeMessage = "还没有账号的备注与「\(template.text)」完全相同，因此没有可分享的内容。账号、资料、设置和 Muse 会话都保持不变。"
            isShowingTemplateExportNotice = true
            return
        }
        shareSummaryText = matching.map { profile in
            let note = profile.note
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(profile.name)｜\(note)"
        }
        .joined(separator: "\n")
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
                // A file sealed with a password asks for it first; everything else goes
                // straight to the existing workspace picker.
                if EncryptedBackup.isEncrypted(data) {
                    pendingEncryptedImportData = data
                    DispatchQueue.main.async {
                        isShowingEncryptedImportPassword = true
                    }
                    return
                }
                try applyImportedBackupData(data)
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

private enum ProfileOpenedFilter: String, CaseIterable, Identifiable {
    case all
    case opened
    case neverOpened

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部"
        case .opened:
            return "已打开过"
        case .neverOpened:
            return "从未打开"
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

private enum ProfileDirectChatFilter: String, CaseIterable, Identifiable {
    case all
    case withDirectChat
    case withoutDirectChat

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部"
        case .withDirectChat:
            return "有直连对话记录"
        case .withoutDirectChat:
            return "无直连对话记录"
        }
    }
}

/// A saved visited page to open once its account page appears.
private struct PendingVisitedAddress: Equatable {
    let profileID: UUID
    let address: String
}

/// The saved note template an account's note is grouped under: all notes, one
/// template's text, or every other note.
private enum NoteTemplateFilter: Equatable {
    case all
    case template(String)
    case other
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

private enum ProfileQuotaFilter: String, CaseIterable, Identifiable {
    case all
    case withQuota
    case withoutQuota

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部账号"
        case .withQuota:
            return "有用量记录"
        case .withoutQuota:
            return "无用量记录"
        }
    }
}

private enum ProfileQuotaRangeFilter: String, CaseIterable, Identifiable {
    case all
    case below20
    case from20To50
    case from50To80
    case above80

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部"
        case .below20:
            return "低于 20%"
        case .from20To50:
            return "20–50%"
        case .from50To80:
            return "50–80%"
        case .above80:
            return "80% 及以上"
        }
    }
}

private enum ProfileQuotaUpdatedFilter: String, CaseIterable, Identifiable {
    case all
    case today
    case last7Days
    case last30Days
    case neverUpdated

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部"
        case .today:
            return "今天更新"
        case .last7Days:
            return "7 天内更新"
        case .last30Days:
            return "30 天内更新"
        case .neverUpdated:
            return "从未更新"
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
    case quotaFirst
    case quotaRecentlyUpdated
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
        case .quotaFirst:
            return "用量最高优先"
        case .quotaRecentlyUpdated:
            return "用量最近更新优先"
        case .recentlyOpened:
            return "最近打开"
        case .visitedPages:
            return "最近访问"
        case .manual:
            return "手动排序"
        }
    }
}

// MARK: - Extras

/// Everything added alongside the existing features lives here: one toolbar menu with its
/// own entries, so the account list, its settings and its sessions stay exactly as they were.
extension ContentView {
    var accountExtrasMenu: some View {
        Menu {
            Button {
                Haptics.buttonTap()
                openInboxTab()
            } label: {
                Label("消息", systemImage: "text.bubble")
            }
            Button {
                Haptics.buttonTap()
                isShowingSessionCheck = true
            } label: {
                Label("检查登录状态", systemImage: "checkmark.shield")
            }
            Divider()
            Button {
                Haptics.buttonTap()
                isShowingNotebook = true
            } label: {
                Label("笔记本", systemImage: "book.closed")
            }
            Button {
                Haptics.buttonTap()
                isShowingRoom = true
            } label: {
                Label("AI 群聊", systemImage: "person.3")
            }
            Button {
                Haptics.buttonTap()
                isShowingBrain = true
            } label: {
                Label("内置大脑", systemImage: "brain")
            }
            Button {
                Haptics.buttonTap()
                isShowingMCP = true
            } label: {
                Label("MCP 工具", systemImage: "wrench.and.screwdriver")
            }
            Button {
                Haptics.buttonTap()
                beginEncryptedBackupExport()
            } label: {
                Label("导出加密备份", systemImage: "lock.doc")
            }
            Button {
                Haptics.buttonTap()
                isShowingSyncQRCode = true
            } label: {
                Label("同步二维码", systemImage: "qrcode")
            }
            Button {
                Haptics.buttonTap()
                isShowingWebDAV = true
            } label: {
                Label("WebDAV 备份", systemImage: "externaldrive")
            }
            Button {
                Haptics.buttonTap()
                isShowingLocalTransfer = true
            } label: {
                Label("局域网直传", systemImage: "wifi.router")
            }
        } label: {
            Image(systemName: "sparkles")
        }
        .accessibilityLabel("更多功能")
    }

    /// Opens one account from anywhere — a deep link, Siri, or the inbox.
    func openAccount(_ profileID: UUID) {
        guard store.profile(with: profileID) != nil else { return }
        pendingVisitedAddress = nil
        if navigationPath.last != profileID {
            navigationPath.append(profileID)
        }
    }

    func handleDeepLink(_ action: AccountDeepLink.Action) {
        switch action {
        case .openAccount(let profileID):
            // The list may still be behind a locked first screen, so opening an account
            // waits until the lock is out of the way.
            if isLocked {
                authenticateForLockIfNeeded()
            }
            openAccount(profileID)
        case .addAccount:
            presentEditor(for: nil)
        case .showAccounts, .none:
            break
        }
    }

    /// 打开当前所有被标记为需重新登录的账号：每个账号用自己的网页会话各自加载，
    /// 账号资料、收藏、归档、预览、最近访问和已保存的会话都不动，只更新最近打开时间。
    private func openNeedsReLoginAccounts() {
        let profiles = store.profiles.filter { $0.needsReLogin && !$0.isArchived }
        guard !profiles.isEmpty else { return }
        Haptics.accountOpened()
        let ids = Set(profiles.map(\.id))
        openedNeedsReLoginIDs.formUnion(ids)
        // 一次打开多个页面，先钉住它们，免得刚打开的页面马上被换出。
        MusePagePool.shared.pin(ids)
        for profile in profiles {
            let page = MusePagePool.shared.page(for: profile)
            // 页面加载完就读一次它显示的额度／用量，读不到时保留原来的用量。
            page.refreshQuotaWhenLoaded()
            store.markOpened(profile.id)
        }
        batchFavoriteMessage = "已在各自会话中打开 \(profiles.count) 个需重新登录的账号"
    }

    /// 还在页面池里的、为需重新登录账号打开的页面。
    private var openNeedsReLoginPageIDs: Set<UUID> {
        openedNeedsReLoginIDs.filter { MusePagePool.shared.pageIfPresent(for: $0) != nil }
    }

    /// 关掉刚为需重新登录账号打开的页面并把它们占用的内存放掉；账号已保存的会话、
    /// 最近访问、备注、预览和其他资料都不动。
    private func closeNeedsReLoginPages() {
        let ids = openNeedsReLoginPageIDs
        openedNeedsReLoginIDs = []
        guard !ids.isEmpty else {
            batchFavoriteMessage = "没有打开的需登录页面"
            return
        }
        Haptics.buttonTap()
        MusePagePool.shared.unpin(ids)
        for profileID in ids {
            MusePagePool.shared.evict(profileID)
        }
        batchFavoriteMessage = "已关闭 \(ids.count) 个需登录页面"
    }

    /// 只重新检查当前被标记为需重新登录的账号：依次打开它们的起始页看看是否
    /// 仍停在登录页，检查时显示进度，并按结果更新标记、数量和提示。不清除任何
    /// 账号已保存的会话，也不改动账号资料、预览和最近访问。
    private func recheckNeedsReLoginAccounts() {
        guard !isRecheckingNeedsLogin else { return }
        let profiles = store.profiles.filter { $0.needsReLogin && !$0.isArchived }
        guard !profiles.isEmpty else { return }
        Haptics.buttonTap()
        isRecheckingNeedsLogin = true
        recheckLoginTotalCount = profiles.count
        recheckLoginDoneCount = 0
        Task { @MainActor in
            var stillNeeding = 0
            var cleared = 0
            for profile in profiles {
                let outcome = await SessionHealthChecker.shared.check(profile)
                recheckLoginDoneCount += 1
                guard let current = store.profile(with: profile.id) else { continue }
                if current.needsReLogin != outcome.needsReLogin {
                    store.setNeedsReLogin(
                        outcome.profileID,
                        outcome.needsReLogin,
                        loginPageAddress: outcome.loginPageAddress
                    )
                } else if outcome.needsReLogin,
                          let address = outcome.loginPageAddress,
                          current.loginPageAddress != address {
                    store.setNeedsReLogin(outcome.profileID, true, loginPageAddress: address)
                }
                if outcome.needsReLogin {
                    stillNeeding += 1
                } else {
                    cleared += 1
                }
            }
            isRecheckingNeedsLogin = false
            batchFavoriteMessage = cleared > 0
                ? "重新检查完成：\(stillNeeding) 个仍需重新登录，\(cleared) 个已正常"
                : "重新检查完成：\(stillNeeding) 个账号仍需重新登录"
        }
    }

    /// Marks the accounts the check found on a sign-in page, and clears the mark on the
    /// ones that are fine. Nothing else about an account changes.
    func finishSessionCheck(_ outcomes: [SessionCheckOutcome]) {
        var changed = 0
        for outcome in outcomes {
            guard let profile = store.profile(with: outcome.profileID) else { continue }
            if profile.needsReLogin != outcome.needsReLogin {
                store.setNeedsReLogin(
                    outcome.profileID,
                    outcome.needsReLogin,
                    loginPageAddress: outcome.loginPageAddress
                )
                changed += 1
            } else if let address = outcome.loginPageAddress,
                      profile.needsReLogin,
                      profile.loginPageAddress != address {
                store.setNeedsReLogin(outcome.profileID, true, loginPageAddress: address)
            }
        }
        let needing = outcomes.filter(\.needsReLogin).count
        if outcomes.isEmpty {
            batchFavoriteMessage = "没有可检查的账号"
        } else if changed > 0 {
            batchFavoriteMessage = needing == 0
                ? "所有账号都还登录着"
                : "\(needing) 个账号需要重新登录"
        }
    }

    /// Starts an encrypted export: the profiles are gathered now, the password comes next.
    func beginEncryptedBackupExport() {
        guard !store.profiles.isEmpty else {
            batchFavoriteMessage = "还没有账号可以导出"
            return
        }
        pendingEncryptedProfiles = store.profiles
        pendingEncryptedExportName = "Muse-Accounts-Backup-加密"
        isShowingEncryptedExportPassword = true
    }

    /// Seals the current accounts and settings with the chosen password and exports them.
    func writeEncryptedBackup(password: String) {
        let profiles = pendingEncryptedProfiles
        pendingEncryptedProfiles = []
        guard !profiles.isEmpty else { return }
        do {
            let plain = try ProfileBackupDocument(
                profiles: profiles,
                settings: currentAppSettingsBackup,
                visitedPages: VisitedPageStore.shared.pagesByProfileID(for: profiles)
            )
            let sealed = try EncryptedBackup.encrypt(
                plain.data,
                password: password,
                profileCount: profiles.count
            )
            backupDocument = ProfileBackupDocument(data: sealed)
            backupExportFilename = pendingEncryptedExportName
            isExportingBackup = true
            batchFavoriteMessage = "正在导出加密备份（\(profiles.count) 个账号）"
        } catch {
            presentBackupError(error)
        }
    }

    /// Opens an encrypted file after the password sheet, then reuses the normal import flow.
    func openEncryptedBackup(password: String) {
        guard let data = pendingEncryptedImportData else { return }
        do {
            let plain = try EncryptedBackup.decrypt(data, password: password)
            pendingEncryptedImportData = nil
            try applyImportedBackupData(plain)
        } catch {
            // Keep the data so the sheet can be opened again with another password.
            backupErrorMessage = error.localizedDescription
            isShowingBackupError = true
        }
    }

    /// Decodes a plain backup and hands it to the existing workspace picker.
    func applyImportedBackupData(_ data: Data) throws {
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
    }
}


/// 整屏左右滑动切到另一页，但不接管点按：手势挂在窗口上、不取消普通点击的传递，
/// 页面的按钮和滚动照常响应；有弹窗盖在界面时就先不切换。
private struct SwipePagerObserver: UIViewRepresentable {
    let onSwipeLeft: () -> Void
    let onSwipeRight: () -> Void
    let canSwipe: () -> Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onSwipeLeft = onSwipeLeft
        context.coordinator.onSwipeRight = onSwipeRight
        context.coordinator.canSwipe = canSwipe
        context.coordinator.attachIfNeeded(to: uiView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwipeLeft: onSwipeLeft, onSwipeRight: onSwipeRight, canSwipe: canSwipe)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onSwipeLeft: () -> Void
        var onSwipeRight: () -> Void
        var canSwipe: () -> Bool
        private weak var window: UIWindow?
        private var recognizer: UIPanGestureRecognizer?

        init(
            onSwipeLeft: @escaping () -> Void,
            onSwipeRight: @escaping () -> Void,
            canSwipe: @escaping () -> Bool
        ) {
            self.onSwipeLeft = onSwipeLeft
            self.onSwipeRight = onSwipeRight
            self.canSwipe = canSwipe
        }

        /// 视图还没挂到窗口上时先记下，等挂上以后再装手势；窗口换了就重新装一次。
        func attachIfNeeded(to view: UIView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, let window = view.window else { return }
                if self.recognizer != nil, self.window === window { return }
                if let recognizer = self.recognizer {
                    self.window?.removeGestureRecognizer(recognizer)
                }
                let pan = UIPanGestureRecognizer(target: self, action: #selector(self.handlePan(_:)))
                pan.cancelsTouchesInView = false
                pan.delegate = self
                window.addGestureRecognizer(pan)
                self.window = window
                self.recognizer = pan
            }
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            guard canSwipe() else { return }
            // 有弹窗盖在上面时，滑动留给弹窗自己。
            guard window?.rootViewController?.presentedViewController == nil else { return }
            let translation = gesture.translation(in: gesture.view)
            let dx = translation.x
            let dy = translation.y
            guard abs(dx) > 100, abs(dy) < 70, abs(dx) > abs(dy) * 2 else { return }
            if dx < 0 {
                onSwipeLeft()
            } else {
                onSwipeRight()
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            canSwipe()
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
