import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One page an account has visited, kept so it can be reopened without typing
/// its address again.
struct VisitedPage: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let address: String
    var title: String?
    let visitedAt: Date
    /// Set while the page is pinned above the rest of the list.
    var pinnedAt: Date? = nil

    var host: String {
        URL(string: address)?.host ?? address
    }

    /// The page's own title when it had one, and its address otherwise.
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return address
    }
}

/// A short per-account list of visited pages, newest first. It is kept beside the
/// account rather than inside its web session, and it goes when the session is
/// cleared; only addresses and page titles are ever stored, never form contents.
final class VisitedPageStore: ObservableObject {
    static let shared = VisitedPageStore()

    private let storageKey = "muse-accounts:ios:visited-pages:v1"
    /// Enough to find a page again without turning into a history browser.
    private let limit = 12
    /// A cap on the whole list so the saved file never grows without an end.
    private let globalLimit = 200

    private static let storageURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MuseAccounts", isDirectory: true)
            .appendingPathComponent("visited-pages.json")
    }()

    @Published private var pages: [String: [VisitedPage]] {
        didSet { revision &+= 1 }
    }
    /// 每次保存的页面有增删改都会加一，筛选后的账号列表缓存据此判断是否重算。
    private(set) var revision = 0
    private let saveQueue = DispatchQueue(
        label: "com.lunbatic.muse-accounts.visited-pages-persistence",
        qos: .utility
    )
    /// True when the saved file exists but could not be read yet, usually because
    /// the device is still locked after an update. Nothing is written over it
    /// until it can be read.
    private var isLoadDeferred = false

    private init() {
        pages = [:]
        load()
    }

    private func load() {
        var stored: [String: [VisitedPage]] = [:]
        var migrated = false
        let fileExists = FileManager.default.fileExists(atPath: Self.storageURL.path)
        if fileExists {
            guard let data = try? Data(contentsOf: Self.storageURL) else {
                // The file is there but could not be read right now; keep it
                // untouched and try again once the app is active.
                isLoadDeferred = true
                pages = stored
                return
            }
            if let decoded = try? JSONDecoder().decode([String: [VisitedPage]].self, from: data) {
                stored = decoded
            }
        } else if let data = UserDefaults.standard.data(forKey: storageKey),
                  let legacy = try? JSONDecoder().decode([String: [VisitedPage]].self, from: data) {
            // Moves the list saved by older versions out of UserDefaults once.
            stored = legacy
            migrated = true
        }
        pages = stored
        if migrated {
            save(removingLegacy: true)
        }
    }

    /// Reads the saved pages again once the device is unlocked after a deferred load.
    func reloadIfLoadDeferred() {
        guard isLoadDeferred else { return }
        isLoadDeferred = false
        load()
    }

    func pages(for profileID: UUID) -> [VisitedPage] {
        pages[profileID.uuidString] ?? []
    }

    /// How many accounts still have saved visited pages.
    var accountsWithPagesCount: Int {
        pages.values.filter { !$0.isEmpty }.count
    }

    /// How many visited pages are saved in total.
    var totalPagesCount: Int {
        pages.values.reduce(0) { $0 + $1.count }
    }

    /// How many different sites the saved visited pages come from.
    var savedPageSiteCount: Int {
        Set(pages.values.flatMap { $0 }.map(\.host)).count
    }

    /// How many of the given accounts still have saved visited pages.
    func accountsWithPagesCount(in profileIDs: Set<UUID>) -> Int {
        profileIDs.filter { !(pages[$0.uuidString] ?? []).isEmpty }.count
    }

    /// The saved pages of the given accounts, keyed by each account's ID.
    func pagesByProfileID(for profiles: [MuseProfile]) -> [String: [VisitedPage]] {
        var result: [String: [VisitedPage]] = [:]
        for profile in profiles {
            let entries = pages(for: profile.id)
            guard !entries.isEmpty else { continue }
            result[profile.id.uuidString] = entries
        }
        return result
    }

    /// Puts a backup's saved pages back on an account, keeping any pages it
    /// already has, then appending the backup's pages whose addresses are
    /// missing, in the backup's order, up to the same small cap.
    func restorePages(_ incoming: [VisitedPage], for profileID: UUID) {
        guard !incoming.isEmpty else { return }
        let key = profileID.uuidString
        var entries = pages[key] ?? []
        guard entries.count < limit else { return }
        var known = Set(entries.map(\.address))
        var didChange = false
        for page in incoming {
            guard entries.count < limit else { break }
            guard !known.contains(page.address) else { continue }
            known.insert(page.address)
            entries.append(
                VisitedPage(id: UUID(), address: page.address, title: page.title, visitedAt: page.visitedAt)
            )
            didChange = true
        }
        guard didChange else { return }
        pages[key] = entries
        save()
    }

    /// When the newest saved page of this account was visited, if any.
    func newestVisitedAt(for profileID: UUID) -> Date? {
        pages[profileID.uuidString]?.map(\.visitedAt).max()
    }

    /// Records a finished navigation. A page already in the list moves back to
    /// the top instead of appearing twice.
    func record(profileID: UUID, address: URL?, title: String?) {
        guard let address, let sanitized = Self.sanitizedAddress(address) else { return }
        let key = profileID.uuidString
        var entries = pages[key] ?? []
        entries.removeAll { $0.address == sanitized }
        entries.insert(
            VisitedPage(
                id: UUID(),
                address: sanitized,
                title: Self.cleanedTitle(title),
                visitedAt: Date()
            ),
            at: 0
        )
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
        pages[key] = entries
        save()
    }

    func clear(profileID: UUID) {
        guard pages.removeValue(forKey: profileID.uuidString) != nil else { return }
        save()
    }

    /// Removes only this account's saved pages from one site, keeping the
    /// account's other pages in their order.
    func clear(profileID: UUID, site host: String) {
        let key = profileID.uuidString
        guard let entries = pages[key] else { return }
        let kept = entries.filter { $0.host != host }
        guard kept.count != entries.count else { return }
        if kept.isEmpty {
            pages.removeValue(forKey: key)
        } else {
            pages[key] = kept
        }
        save()
    }

    /// Removes one site's saved pages from every account, keeping each
    /// account's other pages in their order.
    func clear(site host: String) {
        var didChange = false
        for (key, entries) in pages {
            let kept = entries.filter { $0.host != host }
            guard kept.count != entries.count else { continue }
            didChange = true
            if kept.isEmpty {
                pages.removeValue(forKey: key)
            } else {
                pages[key] = kept
            }
        }
        guard didChange else { return }
        save()
    }

    /// Removes one saved page, keeping the account's other pages in their order.
    func remove(profileID: UUID, pageID: UUID) {
        let key = profileID.uuidString
        guard var entries = pages[key] else { return }
        let before = entries.count
        entries.removeAll { $0.id == pageID }
        guard entries.count != before else { return }
        if entries.isEmpty {
            pages.removeValue(forKey: key)
        } else {
            pages[key] = entries
        }
        save()
    }

    /// Pins or unpins one saved page, persisting the choice locally.
    func setPinned(_ pinned: Bool, profileID: UUID, pageID: UUID) {
        let key = profileID.uuidString
        guard var entries = pages[key],
              let index = entries.firstIndex(where: { $0.id == pageID }) else { return }
        guard (entries[index].pinnedAt != nil) != pinned else { return }
        entries[index].pinnedAt = pinned ? Date() : nil
        pages[key] = entries
        save()
    }

    /// Renames one saved page's title, keeping the rest of the row as it is.
    func rename(profileID: UUID, pageID: UUID, title: String?) {
        let key = profileID.uuidString
        guard var entries = pages[key],
              let index = entries.firstIndex(where: { $0.id == pageID }) else { return }
        guard entries[index].title != title else { return }
        entries[index].title = title
        pages[key] = entries
        save()
    }

    /// Keeps this account's saved pages in the order the user arranged them.
    func reorder(profileID: UUID, to ordered: [VisitedPage]) {
        let key = profileID.uuidString
        guard let entries = pages[key],
              entries.count == ordered.count,
              Set(entries.map(\.id)) == Set(ordered.map(\.id)),
              entries.map(\.id) != ordered.map(\.id) else { return }
        pages[key] = ordered
        save()
    }

    /// Clears the saved visited pages of the given accounts only.
    func clear(profileIDs: Set<UUID>) {
        guard !profileIDs.isEmpty else { return }
        var didChange = false
        for id in profileIDs where pages.removeValue(forKey: id.uuidString) != nil {
            didChange = true
        }
        guard didChange else { return }
        save()
    }

    /// Clears the saved visited pages of every account.
    func clearAll() {
        guard !pages.isEmpty else { return }
        pages.removeAll()
        save()
    }

    /// How many saved pages were visited longer ago than the given date.
    func pagesCount(olderThan cutoff: Date) -> Int {
        pages.values.reduce(0) { count, entries in
            count + entries.filter { $0.visitedAt < cutoff }.count
        }
    }

    /// Removes only the saved pages visited longer ago than the given date,
    /// keeping the remaining pages in their order and skipping empty accounts.
    func clear(olderThan cutoff: Date) {
        var updated: [String: [VisitedPage]] = [:]
        var didChange = false
        for (key, entries) in pages {
            let kept = entries.filter { $0.visitedAt >= cutoff }
            if kept.count != entries.count {
                didChange = true
            }
            if !kept.isEmpty {
                updated[key] = kept
            }
        }
        guard didChange else { return }
        pages = updated
        save()
    }

    private func save(removingLegacy: Bool = false) {
        guard !isLoadDeferred else { return }
        let snapshot = pages
        let maxPages = globalLimit
        let legacyKey = storageKey
        // 编码和写盘放后台，网页导航回来时不再卡在主线程上。
        saveQueue.async {
            let trimmed = Self.trimmed(snapshot, to: maxPages)
            guard let data = try? JSONEncoder().encode(trimmed) else { return }
            let directory = Self.storageURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(
                to: Self.storageURL,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            if removingLegacy {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
        }
    }

    /// Drops the oldest saved pages once the whole list is over its cap.
    private static func trimmed(_ stored: [String: [VisitedPage]], to limit: Int) -> [String: [VisitedPage]] {
        let all = stored.values.flatMap { $0 }
        guard all.count > limit else { return stored }
        let cutoff = all.map(\.visitedAt).sorted(by: >)[limit - 1]
        var updated: [String: [VisitedPage]] = [:]
        for (key, entries) in stored {
            let kept = entries.filter { $0.visitedAt >= cutoff }
            if !kept.isEmpty {
                updated[key] = kept
            }
        }
        return updated
    }

    /// Only a plain web address is kept: any user name, password, page anchor and
    /// query value that looks like a credential is dropped before it is stored.
    private static func sanitizedAddress(_ url: URL) -> String? {
        let scheme = url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.user = nil
        components.password = nil
        components.fragment = nil
        if let items = components.queryItems {
            let kept = items.filter { !looksSensitive($0.name) }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        guard let address = components.url?.absoluteString, !address.isEmpty else { return nil }
        return address
    }

    private static func looksSensitive(_ name: String) -> Bool {
        let lowered = name.lowercased()
        let markers = [
            "token", "key", "password", "passwd", "secret", "session",
            "auth", "signature", "credential", "otp", "code"
        ]
        return markers.contains { lowered.contains($0) }
    }

    private static func cleanedTitle(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(120))
    }
}

/// A plain-text file of an account's visited pages, one page per line.
struct VisitedPagesTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }

    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        let data = configuration.file.regularFileContents ?? Data()
        text = String(data: data, encoding: .utf8) ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// How recently a saved page was visited, or every saved page.
enum VisitedPageTimeRange: String, CaseIterable, Identifiable {
    case all
    case last7Days
    case last30Days

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "全部时间"
        case .last7Days:
            return "最近 7 天"
        case .last30Days:
            return "最近 30 天"
        }
    }

    /// Days before now that still count, or nil when every page counts.
    private var days: Int? {
        switch self {
        case .all:
            return nil
        case .last7Days:
            return 7
        case .last30Days:
            return 30
        }
    }

    /// Whether a page visited at this time is still listed.
    func includes(_ visitedAt: Date) -> Bool {
        guard let days else { return true }
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return true }
        return visitedAt >= cutoff
    }
}

/// One site the saved pages use, with how many pages belong to it.
private struct VisitedPageSite: Identifiable {
    let host: String
    let count: Int
    var id: String { host }
}

/// One saved page in the overview of every account's visited pages.
private struct AllVisitedPageEntry: Identifiable {
    let profileID: UUID
    let accountName: String
    let page: VisitedPage
    var id: String { "\(profileID.uuidString)-\(page.id.uuidString)" }
}

/// Saved pages of every account that share one site.
private struct AllVisitedSiteGroup: Identifiable {
    let host: String
    let entries: [AllVisitedPageEntry]
    var id: String { host }
}

/// One site the saved pages use, with how many pages belong to it.
private struct AllVisitedPageSite: Identifiable {
    let host: String
    let count: Int
    var id: String { host }
}

/// One account that has saved pages, with how many pages belong to it.
private struct AllVisitedPageAccount: Identifiable {
    let profileID: UUID
    let name: String
    let count: Int
    var id: UUID { profileID }
}

/// How the 全部最近访问 sheet arranges its saved pages: grouped under each
/// site, or every page together newest first.
enum AllVisitedPagesGrouping: String, CaseIterable, Identifiable {
    case bySite
    case newestFirst

    static let storageKey = "muse-accounts:ios:all-visited-grouping:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bySite:
            return "按网站分组"
        case .newestFirst:
            return "最新优先"
        }
    }
}

/// Remembers what the 全部最近访问 sheet was narrowed by, so it opens the
/// same way next time and leaving it all behind shows every saved page again.
enum AllVisitedPagesMemory {
    static let searchKey = "muse-accounts:ios:all-visited-search:v1"
    static let hostKey = "muse-accounts:ios:all-visited-host:v1"
    static let timeRangeKey = "muse-accounts:ios:all-visited-time-range:v1"
    static let profileKey = "muse-accounts:ios:all-visited-account:v1"
}

/// Whether the 全部最近访问 sheet lists every saved page or only the pages
/// pinned in their accounts.
enum AllVisitedPagesPinnedFilter: String, CaseIterable, Identifiable {
    case all
    case pinned

    static let storageKey = "muse-accounts:ios:all-visited-pinned-filter:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "全部页面"
        case .pinned:
            return "已置顶"
        }
    }
}

/// Every account's saved pages, grouped by site and searchable, so one can be
/// opened or copied without changing any account or its saved data.
struct AllVisitedPagesSheet: View {
    let profiles: [MuseProfile]
    let onOpen: (UUID, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var visitedPageStore = VisitedPageStore.shared
    @AppStorage(AllVisitedPagesMemory.searchKey) private var searchText = ""
    /// The site the list is narrowed to, or empty for all sites.
    @AppStorage(AllVisitedPagesMemory.hostKey) private var storedHost = ""
    /// How recently a page was visited, or all times.
    @AppStorage(AllVisitedPagesMemory.timeRangeKey) private var storedTimeRange = VisitedPageTimeRange.all.rawValue
    /// Whether the list is grouped by site, or lists every page newest first.
    @AppStorage(AllVisitedPagesGrouping.storageKey) private var storedGrouping = AllVisitedPagesGrouping.bySite.rawValue
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var isExporting = false
    @State private var shareText = ""
    @State private var isShowingShareSheet = false
    /// The account the list is narrowed to, or empty for all accounts.
    @AppStorage(AllVisitedPagesMemory.profileKey) private var storedProfileID = ""
    /// Whether the list shows every page or only the pinned ones.
    @AppStorage(AllVisitedPagesPinnedFilter.storageKey) private var storedPinnedFilter =
        AllVisitedPagesPinnedFilter.all.rawValue
    /// The saved page about to be removed after confirmation.
    @State private var entryToRemove: AllVisitedPageEntry?
    @State private var isShowingRemoveConfirmation = false
    /// The site whose saved pages about to be cleared.
    @State private var siteToClear: String?
    @State private var isShowingClearSiteConfirmation = false
    /// The account whose saved pages are about to be cleared.
    @State private var accountToClear: UUID?
    @State private var isShowingClearAccountConfirmation = false
    /// The plain-text pages of one account being shared.
    @State private var sharedAccountPages = ""
    @State private var isShowingAccountShareSheet = false
    /// The plain-text pages of one site being shared.
    @State private var sharedSitePages = ""
    @State private var isShowingSiteShareSheet = false
    /// The plain-text pages of one account being exported.
    @State private var accountExportDocument = VisitedPagesTextDocument()
    @State private var isExportingAccountPages = false
    @State private var accountExportProfileID: UUID?
    /// The plain-text pages of one site being exported.
    @State private var siteExportDocument = VisitedPagesTextDocument()
    @State private var isExportingSitePages = false
    @State private var siteExportHost: String?

    /// The site the list is narrowed to, or nil for all sites.
    private var selectedHost: String? {
        get { storedHost.isEmpty ? nil : storedHost }
        nonmutating set { storedHost = newValue ?? "" }
    }

    /// The saved time range, restored when the sheet opens again.
    private var selectedTimeRange: VisitedPageTimeRange {
        get { VisitedPageTimeRange(rawValue: storedTimeRange) ?? .all }
        nonmutating set { storedTimeRange = newValue.rawValue }
    }

    /// The account the list is narrowed to, or nil for all accounts.
    private var selectedProfileID: UUID? {
        get { UUID(uuidString: storedProfileID) }
        nonmutating set { storedProfileID = newValue?.uuidString ?? "" }
    }

    /// The grouping choice, restored when the sheet opens again.
    private var grouping: AllVisitedPagesGrouping {
        AllVisitedPagesGrouping(rawValue: storedGrouping) ?? .bySite
    }

    private var groupingBinding: Binding<AllVisitedPagesGrouping> {
        Binding(
            get: { grouping },
            set: { storedGrouping = $0.rawValue }
        )
    }

    /// The pinned filter, restored to every page when nothing valid was saved.
    private var pinnedFilter: AllVisitedPagesPinnedFilter {
        AllVisitedPagesPinnedFilter(rawValue: storedPinnedFilter) ?? .all
    }

    private var pinnedFilterBinding: Binding<AllVisitedPagesPinnedFilter> {
        Binding(
            get: { pinnedFilter },
            set: { storedPinnedFilter = $0.rawValue }
        )
    }

    /// Every saved page of every account, with the account's name beside it.
    private var allEntries: [AllVisitedPageEntry] {
        profiles.flatMap { profile in
            visitedPageStore.pages(for: profile.id).map { page in
                AllVisitedPageEntry(profileID: profile.id, accountName: profile.name, page: page)
            }
        }
    }

    /// Every shown page as one plain-text line with its account and title.
    private var exportText: String {
        filteredEntries
            .map { "\($0.accountName)｜\($0.page.displayTitle)｜\($0.page.address)" }
            .joined(separator: "\n")
    }

    /// Each site the saved pages use, with how many pages belong to it.
    private var siteOptions: [AllVisitedPageSite] {
        var counts: [String: Int] = [:]
        for entry in allEntries {
            counts[entry.page.host, default: 0] += 1
        }
        return counts
            .map { AllVisitedPageSite(host: $0.key, count: $0.value) }
            .sorted { $0.host.localizedStandardCompare($1.host) == .orderedAscending }
    }

    /// Only a site that saved pages still use actually filters the list.
    private var activeSelectedHost: String? {
        guard let selectedHost, siteOptions.contains(where: { $0.host == selectedHost }) else { return nil }
        return selectedHost
    }

    /// Each account that has saved pages, with how many pages belong to it.
    private var accountOptions: [AllVisitedPageAccount] {
        profiles.compactMap { profile in
            let count = visitedPageStore.pages(for: profile.id).count
            guard count > 0 else { return nil }
            return AllVisitedPageAccount(profileID: profile.id, name: profile.name, count: count)
        }
    }

    /// Only an account that still has saved pages actually filters the list.
    private var activeSelectedProfileID: UUID? {
        guard let selectedProfileID,
              accountOptions.contains(where: { $0.profileID == selectedProfileID }) else { return nil }
        return selectedProfileID
    }

    /// True while the search field, site filter or time filter narrows the list.
    private var isNarrowing: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || activeSelectedHost != nil
            || selectedTimeRange != .all
    }

    /// Clears the search text, site filter and time filter at once, so every
    /// saved page is listed again.
    private func resetFilters() {
        searchText = ""
        selectedHost = nil
        selectedTimeRange = .all
    }

    /// The saved pages the account, site and time filters and the search field
    /// let through by account, title, address or site.
    private var filteredEntries: [AllVisitedPageEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return allEntries.filter { entry in
            guard activeSelectedProfileID == nil || entry.profileID == activeSelectedProfileID else { return false }
            guard activeSelectedHost == nil || entry.page.host == activeSelectedHost else { return false }
            guard selectedTimeRange.includes(entry.page.visitedAt) else { return false }
            guard pinnedFilter == .all || entry.page.pinnedAt != nil else { return false }
            guard !query.isEmpty else { return true }
            return entry.accountName.range(of: query, options: options) != nil
                || entry.page.displayTitle.range(of: query, options: options) != nil
                || entry.page.host.range(of: query, options: options) != nil
                || entry.page.address.range(of: query, options: options) != nil
        }
    }

    /// The filtered pages grouped under each site, sites A–Z.
    private var siteGroups: [AllVisitedSiteGroup] {
        var grouped: [String: [AllVisitedPageEntry]] = [:]
        for entry in filteredEntries {
            grouped[entry.page.host, default: []].append(entry)
        }
        return grouped
            .map { host, entries in
                AllVisitedSiteGroup(
                    host: host,
                    entries: entries.sorted { first, second in
                        let firstPinned = first.page.pinnedAt != nil
                        let secondPinned = second.page.pinnedAt != nil
                        if firstPinned != secondPinned { return firstPinned }
                        if first.page.visitedAt != second.page.visitedAt {
                            return first.page.visitedAt > second.page.visitedAt
                        }
                        return first.accountName.localizedStandardCompare(second.accountName) == .orderedAscending
                    }
                )
            }
            .sorted { $0.host.localizedStandardCompare($1.host) == .orderedAscending }
    }

    /// Every filtered page together, pinned pages first, then newest first,
    /// without any site sections.
    private var newestEntries: [AllVisitedPageEntry] {
        filteredEntries.sorted { first, second in
            let firstPinned = first.page.pinnedAt != nil
            let secondPinned = second.page.pinnedAt != nil
            if firstPinned != secondPinned { return firstPinned }
            if first.page.visitedAt != second.page.visitedAt {
                return first.page.visitedAt > second.page.visitedAt
            }
            return first.accountName.localizedStandardCompare(second.accountName) == .orderedAscending
        }
    }

    /// One saved page: opens it, pins it above the account's pages, and offers
    /// copying its address.
    private func entryRow(_ entry: AllVisitedPageEntry) -> some View {
        HStack(spacing: 8) {
            Button {
                onOpen(entry.profileID, entry.page.address)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "globe")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.accountName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text(entry.page.displayTitle)
                                .font(.subheadline)
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                            if entry.page.pinnedAt != nil {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("已置顶")
                            }
                        }
                        Text(entry.page.host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Haptics.selectionChanged()
                visitedPageStore.setPinned(
                    entry.page.pinnedAt == nil,
                    profileID: entry.profileID,
                    pageID: entry.page.id
                )
            } label: {
                Image(systemName: entry.page.pinnedAt == nil ? "pin" : "pin.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(entry.page.pinnedAt == nil ? Color.secondary : Color.accentColor)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.page.pinnedAt == nil ? "置顶此页面" : "取消置顶此页面")

            Button {
                UIPasteboard.general.string = entry.page.address
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制网址：\(entry.page.host)")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                entryToRemove = entry
                isShowingRemoveConfirmation = true
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if allEntries.isEmpty {
                    ContentUnavailableView(
                        "还没有最近访问",
                        systemImage: "clock",
                        description: Text("账号里打开过的页面会出现在这里。")
                    )
                } else if filteredEntries.isEmpty {
                    ContentUnavailableView(
                        "没有匹配的页面",
                        systemImage: "magnifyingglass",
                        description: Text("换一个账号、页面标题、网址或网站里的词试试。")
                    )
                } else {
                    List {
                        Section {
                            Picker("分组方式", selection: groupingBinding) {
                                ForEach(AllVisitedPagesGrouping.allCases) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            Picker("置顶筛选", selection: pinnedFilterBinding) {
                                ForEach(AllVisitedPagesPinnedFilter.allCases) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                        } footer: {
                            Text("按网站分组把页面列在各自网站下；最新优先把所有已保存页面按访问时间从新到旧排列，不分段显示。「已置顶」只显示在各账号里被置顶的页面。分组与筛选只影响列表显示，账号、资料、设置、预览和会话不会改变。")
                        }

                        Section {
                            Text("\(filteredEntries.count) 个匹配页面")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if grouping == .bySite {
                            ForEach(siteGroups) { group in
                                Section(group.host) {
                                    ForEach(group.entries) { entry in
                                        entryRow(entry)
                                    }
                                }
                            }
                        } else {
                            Section {
                                ForEach(newestEntries) { entry in
                                    entryRow(entry)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("全部最近访问")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索账号、页面标题、网址或网站"
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            selectedProfileID = nil
                        } label: {
                            Label(
                                "全部账号（\(allEntries.count)）",
                                systemImage: activeSelectedProfileID == nil ? "checkmark" : "person.crop.circle"
                            )
                        }
                        ForEach(accountOptions) { account in
                            Button {
                                selectedProfileID = account.profileID
                            } label: {
                                Label(
                                    "\(account.name)（\(account.count)）",
                                    systemImage: activeSelectedProfileID == account.profileID
                                        ? "checkmark" : "person.crop.circle"
                                )
                            }
                        }
                        if let activeSelectedProfileID {
                            Divider()
                            Button {
                                UIPasteboard.general.string = displayedAccountEntries(activeSelectedProfileID)
                                    .map { $0.page.address }
                                    .joined(separator: "\n")
                            } label: {
                                Label(
                                    "复制此账号的 \(displayedAccountEntries(activeSelectedProfileID).count) 个页面地址",
                                    systemImage: "doc.on.doc"
                                )
                            }
                            .disabled(displayedAccountEntries(activeSelectedProfileID).isEmpty)
                            Button {
                                accountExportProfileID = activeSelectedProfileID
                                accountExportDocument = VisitedPagesTextDocument(
                                    text: displayedAccountText(activeSelectedProfileID)
                                )
                                isExportingAccountPages = true
                            } label: {
                                Label(
                                    "导出此账号的 \(displayedAccountEntries(activeSelectedProfileID).count) 个页面",
                                    systemImage: "square.and.arrow.down"
                                )
                            }
                            .disabled(displayedAccountEntries(activeSelectedProfileID).isEmpty)
                            Button {
                                sharedAccountPages = accountShareText(activeSelectedProfileID)
                                isShowingAccountShareSheet = true
                            } label: {
                                Label(
                                    "分享此账号的 \(accountPageCount(activeSelectedProfileID)) 个页面",
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                            .disabled(accountPageCount(activeSelectedProfileID) == 0)
                            Button(role: .destructive) {
                                accountToClear = activeSelectedProfileID
                                isShowingClearAccountConfirmation = true
                            } label: {
                                Label(
                                    "清除此账号的 \(accountPageCount(activeSelectedProfileID)) 个页面",
                                    systemImage: "eraser"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "person.crop.circle")
                            .foregroundStyle(activeSelectedProfileID == nil ? Color.primary : Color.accentColor)
                    }
                    .disabled(allEntries.isEmpty)
                    .accessibilityLabel(
                        activeSelectedProfileID
                            .flatMap { id in accountOptions.first { $0.profileID == id }?.name }
                            .map { "筛选账号：\($0)" } ?? "筛选账号"
                    )
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            selectedHost = nil
                        } label: {
                            Label(
                                "全部网站（\(allEntries.count)）",
                                systemImage: activeSelectedHost == nil ? "checkmark" : "globe"
                            )
                        }
                        ForEach(siteOptions) { site in
                            Button {
                                selectedHost = site.host
                            } label: {
                                Label(
                                    "\(site.host)（\(site.count)）",
                                    systemImage: activeSelectedHost == site.host ? "checkmark" : "globe"
                                )
                            }
                        }
                        if let activeSelectedHost {
                            Divider()
                            Button {
                                sharedSitePages = displayedSiteEntries(activeSelectedHost)
                                    .map { "\($0.accountName)｜\($0.page.displayTitle)｜\($0.page.address)" }
                                    .joined(separator: "\n")
                                isShowingSiteShareSheet = true
                            } label: {
                                Label(
                                    "分享此网站的 \(displayedSiteEntries(activeSelectedHost).count) 个页面",
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                            .disabled(displayedSiteEntries(activeSelectedHost).isEmpty)
                            Button {
                                UIPasteboard.general.string = displayedSiteEntries(activeSelectedHost)
                                    .map { $0.page.address }
                                    .joined(separator: "\n")
                            } label: {
                                Label(
                                    "复制此网站的 \(displayedSiteEntries(activeSelectedHost).count) 个页面地址",
                                    systemImage: "doc.on.doc"
                                )
                            }
                            .disabled(displayedSiteEntries(activeSelectedHost).isEmpty)
                            Button {
                                siteExportHost = activeSelectedHost
                                siteExportDocument = VisitedPagesTextDocument(
                                    text: displayedSiteText(activeSelectedHost)
                                )
                                isExportingSitePages = true
                            } label: {
                                Label(
                                    "导出此网站的 \(displayedSiteEntries(activeSelectedHost).count) 个页面",
                                    systemImage: "square.and.arrow.down"
                                )
                            }
                            .disabled(displayedSiteEntries(activeSelectedHost).isEmpty)
                            Button(role: .destructive) {
                                siteToClear = activeSelectedHost
                                isShowingClearSiteConfirmation = true
                            } label: {
                                Label(
                                    "清除此网站的 \(allEntries.filter { $0.page.host == activeSelectedHost }.count) 个页面",
                                    systemImage: "eraser"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "globe")
                            .foregroundStyle(activeSelectedHost == nil ? Color.primary : Color.accentColor)
                    }
                    .disabled(allEntries.isEmpty)
                    .accessibilityLabel(activeSelectedHost.map { "筛选网站：\($0)" } ?? "筛选网站")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(VisitedPageTimeRange.allCases) { range in
                            Button {
                                selectedTimeRange = range
                            } label: {
                                Label(
                                    range.title,
                                    systemImage: selectedTimeRange == range ? "checkmark" : "hourglass"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "hourglass")
                            .foregroundStyle(selectedTimeRange == .all ? Color.primary : Color.accentColor)
                    }
                    .disabled(allEntries.isEmpty)
                    .accessibilityLabel("筛选访问时间：\(selectedTimeRange.title)")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        resetFilters()
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .disabled(!isNarrowing)
                    .accessibilityLabel("清除搜索与筛选")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        shareText = exportText
                        isShowingShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(filteredEntries.isEmpty)
                    .accessibilityLabel("分享当前显示的页面")
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("复制当前结果") {
                        UIPasteboard.general.string = filteredEntries
                            .map { $0.page.address }
                            .joined(separator: "\n")
                    }
                    .disabled(filteredEntries.isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("导出当前结果") {
                        exportDocument = VisitedPagesTextDocument(text: exportText)
                        isExporting = true
                    }
                    .disabled(filteredEntries.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $isShowingShareSheet) {
            ActivityShareSheet(items: [shareText])
        }
        .sheet(isPresented: $isShowingAccountShareSheet) {
            ActivityShareSheet(items: [sharedAccountPages])
        }
        .sheet(isPresented: $isShowingSiteShareSheet) {
            ActivityShareSheet(items: [sharedSitePages])
        }
        .fileExporter(
            isPresented: $isExportingAccountPages,
            document: accountExportDocument,
            contentType: .plainText,
            defaultFilename: accountExportFilename(accountExportProfileID)
        ) { _ in }
        .fileExporter(
            isPresented: $isExportingSitePages,
            document: siteExportDocument,
            contentType: .plainText,
            defaultFilename: siteExportFilename(siteExportHost)
        ) { _ in }
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: .plainText,
            defaultFilename: "Muse-Accounts-全部最近访问"
        ) { _ in }
        .confirmationDialog(
            "删除 \(entryToRemove?.accountName ?? "") 的「\(entryToRemove?.page.displayTitle ?? "")」？",
            isPresented: $isShowingRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除页面", role: .destructive) {
                removeEntryToConfirm()
            }
            Button("取消", role: .cancel) {
                entryToRemove = nil
            }
        } message: {
            Text("只会移除这个账号保存的这个页面；其他页面及其顺序，以及账号资料、备注、工作区、收藏、头像、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
        }
        .confirmationDialog(
            "清除 \(siteToClear ?? "") 的页面？",
            isPresented: $isShowingClearSiteConfirmation,
            titleVisibility: .visible
        ) {
            Button(clearSiteButtonTitle, role: .destructive) {
                clearSiteToConfirm()
            }
            Button("取消", role: .cancel) {
                siteToClear = nil
            }
        } message: {
            Text(clearSiteConfirmMessage)
        }
        .confirmationDialog(
            "清除 \(accountName(for: accountToClear)) 的页面？",
            isPresented: $isShowingClearAccountConfirmation,
            titleVisibility: .visible
        ) {
            Button(clearAccountButtonTitle, role: .destructive) {
                clearAccountToConfirm()
            }
            Button("取消", role: .cancel) {
                accountToClear = nil
            }
        } message: {
            Text(clearAccountConfirmMessage)
        }
        .presentationDetents([.medium, .large])
    }

    /// The name of the account with this id, when it still exists.
    private func accountName(for profileID: UUID?) -> String {
        guard let profileID else { return "" }
        return profiles.first { $0.id == profileID }?.name ?? ""
    }

    /// How many saved pages this account has across every site.
    private func accountPageCount(_ profileID: UUID) -> Int {
        visitedPageStore.pages(for: profileID).count
    }

    /// This account's saved pages in the order the list shows them.
    private func accountEntries(_ profileID: UUID) -> [AllVisitedPageEntry] {
        let entries = allEntries.filter { $0.profileID == profileID }
        if grouping == .bySite {
            return entries.sorted { first, second in
                let hostOrder = first.page.host.localizedStandardCompare(second.page.host)
                if hostOrder != .orderedSame {
                    return hostOrder == .orderedAscending
                }
                if first.page.visitedAt != second.page.visitedAt {
                    return first.page.visitedAt > second.page.visitedAt
                }
                return first.accountName.localizedStandardCompare(second.accountName) == .orderedAscending
            }
        }
        return entries.sorted { first, second in
            if first.page.visitedAt != second.page.visitedAt {
                return first.page.visitedAt > second.page.visitedAt
            }
            return first.accountName.localizedStandardCompare(second.accountName) == .orderedAscending
        }
    }

    /// One plain-text line per saved page of this account: title and address.
    private func accountShareText(_ profileID: UUID) -> String {
        accountEntries(profileID)
            .map { "\($0.page.displayTitle)｜\($0.page.address)" }
            .joined(separator: "\n")
    }

    /// The pages the list currently shows for this account, in display order.
    private func displayedAccountEntries(_ profileID: UUID) -> [AllVisitedPageEntry] {
        let ordered: [AllVisitedPageEntry]
        if grouping == .bySite {
            ordered = siteGroups.flatMap { $0.entries }
        } else {
            ordered = newestEntries
        }
        return ordered.filter { $0.profileID == profileID }
    }

    /// The pages the list currently shows for this site, in display order.
    private func displayedSiteEntries(_ host: String) -> [AllVisitedPageEntry] {
        let ordered: [AllVisitedPageEntry]
        if grouping == .bySite {
            ordered = siteGroups.flatMap { $0.entries }
        } else {
            ordered = newestEntries
        }
        return ordered.filter { $0.page.host == host }
    }

    /// One plain-text line per shown page of this account: title and address.
    private func displayedAccountText(_ profileID: UUID) -> String {
        displayedAccountEntries(profileID)
            .map { "\($0.page.displayTitle)｜\($0.page.address)" }
            .joined(separator: "\n")
    }

    /// One plain-text line per shown page of this site: account, title and address.
    private func displayedSiteText(_ host: String) -> String {
        displayedSiteEntries(host)
            .map { "\($0.accountName)｜\($0.page.displayTitle)｜\($0.page.address)" }
            .joined(separator: "\n")
    }

    /// The site name, kept safe as a suggested file name.
    private func siteExportFilename(_ host: String?) -> String {
        let cleaned = (host ?? "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cleaned.isEmpty ? "Muse-Accounts" : cleaned)-最近访问"
    }

    /// The account name, kept safe as a suggested file name.
    private func accountExportFilename(_ profileID: UUID?) -> String {
        let cleaned = accountName(for: profileID)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cleaned.isEmpty ? "Muse-Accounts" : cleaned)-最近访问"
    }

    private var clearAccountButtonTitle: String {
        "清除 \(accountToClear.map { accountPageCount($0) } ?? 0) 个页面"
    }

    private var clearAccountConfirmMessage: String {
        guard let profileID = accountToClear else { return "" }
        let count = accountPageCount(profileID)
        let name = accountName(for: profileID)
        return "将从所有网站里移除「\(name)」的 \(count) 个已保存页面；其他账号的页面及其顺序保持不变，账号本身、资料、设置、预览、会话和其他账号的已保存页面都不会改变。"
    }

    /// Clears only this account's saved pages, leaving every other account as it is.
    private func clearAccountToConfirm() {
        guard let profileID = accountToClear else { return }
        visitedPageStore.clear(profileID: profileID)
        accountToClear = nil
        if selectedProfileID == profileID {
            selectedProfileID = nil
        }
    }

    /// How many pages this site has saved across every account.
    private func sitePageCount(_ host: String) -> Int {
        allEntries.filter { $0.page.host == host }.count
    }

    private var clearSiteButtonTitle: String {
        "清除 \(sitePageCount(siteToClear ?? "")) 个页面"
    }

    private var clearSiteConfirmMessage: String {
        guard let host = siteToClear else { return "" }
        let count = sitePageCount(host)
        return "将从所有账号里移除 \(host) 的 \(count) 个已保存页面；其他网站的页面及其顺序保持不变，账号、资料、设置、预览、会话和已保存页面的其他操作都不会改变。"
    }

    /// Clears only this site's saved pages across every account.
    private func clearSiteToConfirm() {
        guard let host = siteToClear else { return }
        visitedPageStore.clear(site: host)
        siteToClear = nil
        if selectedHost == host {
            selectedHost = nil
        }
    }

    /// Removes only the confirmed account's saved page, leaving the rest as they are.
    private func removeEntryToConfirm() {
        guard let entry = entryToRemove else { return }
        VisitedPageStore.shared.remove(profileID: entry.profileID, pageID: entry.page.id)
        entryToRemove = nil
    }
}

/// The pages one account has visited, so one can be reopened in a tap.
struct VisitedPagesSheet: View {
    let profile: MuseProfile
    let onOpen: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pages: [VisitedPage] = []
    @State private var searchText = ""
    /// The site the list is narrowed to, or nil for all sites.
    @State private var selectedHost: String?
    /// How recently a page was visited, or all times.
    @State private var selectedTimeRange = VisitedPageTimeRange.all
    /// True when the rows are grouped by site instead of newest first.
    @State private var isSortingBySite = false
    /// The site whose saved pages are about to be cleared.
    @State private var siteToClear: String?
    @State private var isShowingClearSiteConfirmation = false
    /// The page whose title is being edited.
    @State private var pageToRename: VisitedPage?
    @State private var renameTitleText = ""
    @State private var isShowingRenamePrompt = false
    /// Set for a moment after an address is copied, so the tap has a visible result.
    @State private var copyNotice: String?
    @State private var shareText = ""
    @State private var isShowingShareSheet = false
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var isExporting = false

    /// Each site the saved pages use, with how many pages belong to it.
    private var siteCounts: [VisitedPageSite] {
        var counts: [String: Int] = [:]
        for page in pages {
            counts[page.host, default: 0] += 1
        }
        return counts
            .map { VisitedPageSite(host: $0.key, count: $0.value) }
            .sorted { $0.host.localizedCaseInsensitiveCompare($1.host) == .orderedAscending }
    }

    /// True while the search field, site filter or time filter narrows the saved pages.
    private var isNarrowingVisitedPages: Bool {
        selectedHost != nil
            || selectedTimeRange != .all
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The pages the site, time and search filters let through, in the chosen
    /// order: newest first, or grouped by site keeping newest first.
    private var filteredPages: [VisitedPage] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let matching = pages.filter { page in
            guard selectedHost == nil || page.host == selectedHost else { return false }
            guard selectedTimeRange.includes(page.visitedAt) else { return false }
            guard !query.isEmpty else { return true }
            return page.displayTitle.range(of: query, options: options) != nil
                || page.host.range(of: query, options: options) != nil
                || page.address.range(of: query, options: options) != nil
        }
        let ordered: [VisitedPage]
        if isSortingBySite {
            ordered = matching.enumerated().sorted { first, second in
                let order = first.element.host.localizedStandardCompare(second.element.host)
                if order != .orderedSame {
                    return order == .orderedAscending
                }
                if first.element.visitedAt != second.element.visitedAt {
                    return first.element.visitedAt > second.element.visitedAt
                }
                return first.offset < second.offset
            }.map(\.element)
        } else {
            ordered = matching
        }
        return ordered.filter { $0.pinnedAt != nil } + ordered.filter { $0.pinnedAt == nil }
    }

    var body: some View {
        NavigationStack {
            Group {
                if pages.isEmpty {
                    ContentUnavailableView(
                        "还没有最近访问",
                        systemImage: "clock",
                        description: Text("在这个账号里打开过的页面会出现在这里。")
                    )
                } else if filteredPages.isEmpty {
                    ContentUnavailableView(
                        "没有匹配的页面",
                        systemImage: "magnifyingglass",
                        description: Text("换一个时间范围、页面标题或网址里的词试试。")
                    )
                } else {
                    List {
                        Section {
                            Picker("访问时间", selection: $selectedTimeRange) {
                                ForEach(VisitedPageTimeRange.allCases) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                        } footer: {
                            Text("按页面访问时间筛选；与搜索框和网站筛选结合，只影响列表显示，账号、资料、设置、预览和会话不会改变。")
                        }
                        ForEach(filteredPages) { page in
                            HStack(spacing: 12) {
                                Button {
                                    onOpen(page.address)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "globe")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 4) {
                                                Text(page.displayTitle)
                                                    .font(.subheadline)
                                                    .lineLimit(2)
                                                    .foregroundStyle(.primary)
                                                if page.pinnedAt != nil {
                                                    Image(systemName: "pin.fill")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                        .accessibilityLabel("已置顶")
                                                }
                                            }
                                            Text(page.host)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Text(page.visitedAt, style: .relative)
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    UIPasteboard.general.string = page.address
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        copyNotice = "已复制网址"
                                    }
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.6))
                                        withAnimation(.easeOut(duration: 0.25)) {
                                            copyNotice = nil
                                        }
                                    }
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("复制网址：\(page.host)")

                                Button {
                                    togglePin(page)
                                } label: {
                                    Image(systemName: page.pinnedAt == nil ? "pin" : "pin.fill")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(page.pinnedAt == nil ? Color.secondary : Color.accentColor)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(page.pinnedAt == nil ? "置顶此页面" : "取消置顶此页面")
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    remove(page)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button {
                                    startRenaming(page)
                                } label: {
                                    Label("重命名", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                            .draggable(page.id.uuidString)
                            .dropDestination(for: String.self) { items, _ in
                                guard let dragged = items
                                    .compactMap({ UUID(uuidString: $0) })
                                    .first else { return false }
                                return movePage(dragged, onto: page.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("最近访问")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索页面标题或网址")
            .overlay(alignment: .top) {
                if isNarrowingVisitedPages {
                    VStack(spacing: 2) {
                        Text("\(filteredPages.count) / \(pages.count) 个页面")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("显示 \(filteredPages.count) 个，共 \(pages.count) 个页面")
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("\(filteredPages.count) 个匹配")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .alert("重命名页面", isPresented: $isShowingRenamePrompt) {
                TextField("页面标题", text: $renameTitleText)
                Button("保存") {
                    renamePage()
                }
                Button("取消", role: .cancel) {
                    pageToRename = nil
                }
            } message: {
                Text("只会改动这个页面的标题；页面地址、其他页面及其顺序，以及账号名称、备注、工作区、收藏、头像、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
            }
            .onDisappear {
                searchText = ""
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            selectHost(nil)
                        } label: {
                            Label(
                                "全部网站（\(pages.count)）",
                                systemImage: selectedHost == nil ? "checkmark" : "globe"
                            )
                        }
                        ForEach(siteCounts) { site in
                            Button {
                                selectHost(site.host)
                            } label: {
                                Label(
                                    "\(site.host)（\(site.count)）",
                                    systemImage: selectedHost == site.host ? "checkmark" : "globe"
                                )
                            }
                        }
                        if let selectedHost {
                            Divider()
                            Button(role: .destructive) {
                                siteToClear = selectedHost
                                isShowingClearSiteConfirmation = true
                            } label: {
                                Label(
                                    "清除此网站的 \(pages.filter { $0.host == selectedHost }.count) 个页面",
                                    systemImage: "eraser"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "globe")
                    }
                    .disabled(pages.isEmpty)
                    .accessibilityLabel(selectedHost.map { "筛选网站：\($0)" } ?? "筛选网站")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("分享") {
                        shareText = pages
                            .map { "\($0.displayTitle)｜\($0.address)" }
                            .joined(separator: "\n")
                        isShowingShareSheet = true
                    }
                    .disabled(pages.isEmpty)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("清除") {
                        VisitedPageStore.shared.clear(profileID: profile.id)
                        pages = []
                        selectHost(nil)
                    }
                    .disabled(pages.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("复制全部地址") {
                        UIPasteboard.general.string = pages.map(\.address).joined(separator: "\n")
                    }
                    .disabled(pages.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            selectSortBySite(false)
                        } label: {
                            if isSortingBySite {
                                Text("最新优先")
                            } else {
                                Label("最新优先", systemImage: "checkmark")
                            }
                        }
                        Button {
                            selectSortBySite(true)
                        } label: {
                            if isSortingBySite {
                                Label("网站 A–Z", systemImage: "checkmark")
                            } else {
                                Text("网站 A–Z")
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .foregroundStyle(isSortingBySite ? Color.accentColor : Color.primary)
                    }
                    .disabled(pages.isEmpty)
                    .accessibilityLabel("排序：\(isSortingBySite ? "网站 A–Z" : "最新优先")")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomActionsBar
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $isShowingShareSheet) {
            ActivityShareSheet(items: [shareText])
        }
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: .plainText,
            defaultFilename: exportFilename
        ) { _ in }
        .confirmationDialog(
            "清除 \(siteToClear.map { host in pages.filter { $0.host == host }.count } ?? 0) 个页面？",
            isPresented: $isShowingClearSiteConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除此网站的页面", role: .destructive) {
                clearSelectedSite()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会移除 \(siteToClear ?? "这个网站") 的已保存页面；其他网站的页面及其顺序，以及账号名称、备注、工作区、收藏、头像、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
        }
        .onAppear {
            pages = VisitedPageStore.shared.pages(for: profile.id)
            restoreSavedHost()
            restoreSavedSort()
        }
    }

    /// Where this account's chosen sort order is kept between openings.
    private var savedSortBySiteKey: String {
        "muse-accounts:ios:visited-pages-sort-by-site:v1:\(profile.id.uuidString)"
    }

    /// Sets the sort order and remembers it for this account.
    private func selectSortBySite(_ bySite: Bool) {
        isSortingBySite = bySite
        UserDefaults.standard.set(bySite, forKey: savedSortBySiteKey)
    }

    /// Restores the saved sort order for this account.
    private func restoreSavedSort() {
        isSortingBySite = UserDefaults.standard.bool(forKey: savedSortBySiteKey)
    }

    /// Removes only the saved pages of the chosen site, leaving other sites as they are.
    private func clearSelectedSite() {
        guard let host = siteToClear else { return }
        VisitedPageStore.shared.clear(profileID: profile.id, site: host)
        withAnimation {
            pages.removeAll { $0.host == host }
            if selectedHost == host {
                selectHost(nil)
            }
        }
        siteToClear = nil
    }

    /// The sheet's bottom actions, laid out in one straight, swipeable row so
    /// none of them is pushed off screen or left unreachable.
    private var bottomActionsBar: some View {
        VStack(spacing: 8) {
            if let copyNotice {
                Text(copyNotice)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .transition(.opacity)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    bottomActionButton("导出", isDisabled: pages.isEmpty) {
                        exportDocument = VisitedPagesTextDocument(
                            text: pages
                                .map { "\($0.displayTitle)｜\($0.address)" }
                                .joined(separator: "\n")
                        )
                        isExporting = true
                    }
                    bottomActionButton("导出当前结果", isDisabled: filteredPages.isEmpty) {
                        exportDocument = VisitedPagesTextDocument(
                            text: filteredPages
                                .map { "\($0.displayTitle)｜\($0.address)" }
                                .joined(separator: "\n")
                        )
                        isExporting = true
                    }
                    bottomActionButton("分享当前结果", isDisabled: filteredPages.isEmpty) {
                        shareText = filteredPages
                            .map { "\($0.displayTitle)｜\($0.address)" }
                            .joined(separator: "\n")
                        isShowingShareSheet = true
                    }
                    bottomActionButton("复制当前结果", isDisabled: filteredPages.isEmpty) {
                        UIPasteboard.general.string = filteredPages
                            .map(\.address)
                            .joined(separator: "\n")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity)
        .background(.bar, ignoresSafeAreaEdges: .bottom)
    }

    private func bottomActionButton(
        _ title: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .opacity(isDisabled ? 0.45 : 1)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Where this account's chosen site filter is kept between openings.
    private var savedSiteFilterKey: String {
        "muse-accounts:ios:visited-pages-site-filter:v1:\(profile.id.uuidString)"
    }

    /// Sets the site filter and remembers it for this account.
    private func selectHost(_ host: String?) {
        selectedHost = host
        if let host {
            UserDefaults.standard.set(host, forKey: savedSiteFilterKey)
        } else {
            UserDefaults.standard.removeObject(forKey: savedSiteFilterKey)
        }
    }

    /// Restores the saved site filter, falling back to all sites when the
    /// account no longer has a saved page from it.
    private func restoreSavedHost() {
        guard let saved = UserDefaults.standard.string(forKey: savedSiteFilterKey) else {
            selectedHost = nil
            return
        }
        if pages.contains(where: { $0.host == saved }) {
            selectedHost = saved
        } else {
            selectedHost = nil
            UserDefaults.standard.removeObject(forKey: savedSiteFilterKey)
        }
    }

    /// The account name, kept safe as a suggested file name.
    private var exportFilename: String {
        let cleaned = profile.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cleaned.isEmpty ? "Muse-Accounts" : cleaned)-最近访问"
    }

    /// Pins or unpins one saved page and keeps the shown rows in step.
    private func togglePin(_ page: VisitedPage) {
        let pinned = page.pinnedAt == nil
        VisitedPageStore.shared.setPinned(pinned, profileID: profile.id, pageID: page.id)
        withAnimation {
            if let index = pages.firstIndex(where: { $0.id == page.id }) {
                pages[index].pinnedAt = pinned ? Date() : nil
            }
        }
    }

    /// Opens the rename prompt for one saved page, starting from its title.
    private func startRenaming(_ page: VisitedPage) {
        pageToRename = page
        renameTitleText = page.title ?? ""
        isShowingRenamePrompt = true
    }

    /// Saves the new title for the chosen page and keeps the shown rows in step.
    private func renamePage() {
        guard let page = pageToRename else { return }
        let trimmed = renameTitleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle: String? = trimmed.isEmpty ? nil : String(trimmed.prefix(120))
        VisitedPageStore.shared.rename(profileID: profile.id, pageID: page.id, title: newTitle)
        withAnimation {
            if let index = pages.firstIndex(where: { $0.id == page.id }) {
                pages[index].title = newTitle
            }
        }
        pageToRename = nil
    }

    /// Removes one saved page, leaving the account and its other pages as they are.
    private func remove(_ page: VisitedPage) {
        VisitedPageStore.shared.remove(profileID: profile.id, pageID: page.id)
        withAnimation {
            pages.removeAll { $0.id == page.id }
            if let selectedHost, !pages.contains(where: { $0.host == selectedHost }) {
                selectHost(nil)
            }
        }
    }

    /// Moves one saved page to where another one sits, so the row list,
    /// search, copy, share and export all follow the arranged order.
    private func movePage(_ draggedID: UUID, onto targetID: UUID) -> Bool {
        guard draggedID != targetID,
              let draggedIndex = pages.firstIndex(where: { $0.id == draggedID }),
              let targetIndex = pages.firstIndex(where: { $0.id == targetID }) else {
            return false
        }
        var ordered = pages
        ordered.move(
            fromOffsets: IndexSet(integer: draggedIndex),
            toOffset: targetIndex > draggedIndex ? targetIndex + 1 : targetIndex
        )
        withAnimation {
            pages = ordered
        }
        VisitedPageStore.shared.reorder(profileID: profile.id, to: ordered)
        return true
    }
}
