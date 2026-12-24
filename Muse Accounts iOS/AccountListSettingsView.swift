import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AccountListSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var isGroupingByWorkspace: Bool
    @Binding var areMessagePreviewsRevealed: Bool
    @Binding var storedMessagePreviewLength: Int
    @Binding var isPrivacyLockEnabled: Bool

    let isPrivacyLockAvailable: Bool
    let isICloudAvailable: Bool
    let keychainBackupFailed: Bool
    /// Accounts that currently hold a cached latest message.
    let accountsWithPreviewCount: Int
    /// When the newest cached latest message arrived, across every account.
    let newestPreviewAt: Date?
    /// When a quota／usage line was last read or refreshed, across every account.
    let newestQuotaAt: Date?
    /// Every saved account, so all of their visited pages can be exported at once.
    let accountProfiles: [MuseProfile]
    /// Clears every account's saved private note from the store.
    let onClearAllNotes: () -> Void
    /// Clears every account's saved quota／usage record from the store.
    let onClearAllQuotas: () -> Void
    /// Deletes every archived account and its saved Muse session.
    let onClearArchivedAccounts: () -> Void
    /// Resets every account's opened record to never opened.
    let onClearAllOpenedRecords: () -> Void
    /// Unpins every account at once.
    let onClearAllPins: () -> Void
    /// Clears every account's favorite mark at once.
    let onClearAllFavorites: () -> Void
    /// Clears every account's cached latest message preview from the store.
    let onClearAllPreviews: () -> Void
    /// Applies imported note lines to matching accounts, returning updated and skipped counts.
    let onImportNotes: ([(name: String, note: String)]) -> (updated: Int, skipped: Int)
    /// Opens one saved page in its account from the overview sheet.
    let onOpenVisitedPage: (UUID, String) -> Void
    /// Opens one account from the note template detail sheet.
    let onOpenAccount: (UUID) -> Void

    @AppStorage("muse-accounts:ios:privacy-lock-delay:v1")
    private var storedAutoLockDelay = PrivacyAutoLockDelay.immediate.rawValue

    @AppStorage("muse-accounts:ios:preview-expiry:v1")
    private var storedPreviewExpiry = PreviewExpiry.never.rawValue

    @AppStorage(DirectHistoryRetention.storageKey)
    private var storedDirectHistoryRetention = DirectHistoryRetention.all.rawValue

    @AppStorage(DefaultNoteTemplate.storageKey)
    private var storedDefaultTemplateID = ""

    @ObservedObject private var noteTemplates = NoteTemplateStore.shared
    @ObservedObject private var proxyPools = ProfileProxyPoolStore.shared
    @ObservedObject private var lockBackgroundStore = LockBackgroundStore.shared
    @State private var lockBackgroundPhoto: PhotosPickerItem?
    @State private var switcherBackgroundPhoto: PhotosPickerItem?
    @State private var sharedBackgroundPhoto: PhotosPickerItem?
    @State private var isLoadingLockBackground = false
    @State private var isShowingLockBackgroundError = false

    @ObservedObject private var visitedPageStore = VisitedPageStore.shared
    @State private var directChatPresenceRevision = 0
    @AppStorage("muse-accounts:ios:compact-cards:v1") private var usesCompactCards = false
    @AppStorage("muse-accounts:ios:background-intensity:v1") private var backgroundIntensity = 0.5
    @State private var isShowingClearPreviewsConfirmation = false
    @State private var isShowingClearVisitedPagesConfirmation = false
    @State private var isShowingAllVisitedPages = false
    @State private var isShowingClearOlderPagesConfirmation = false
    @State private var olderPagesDays = 7
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var exportFilename = "Muse-Accounts-全部最近访问"
    @State private var isExporting = false
    @State private var openedRecordsExportDocument = VisitedPagesTextDocument()
    @State private var openedRecordsExportFilename = "Muse-Accounts-全部账号打开记录"
    @State private var isExportingOpenedRecords = false
    @State private var directChatExportDocument = VisitedPagesTextDocument()
    @State private var directChatExportFilename = "Muse-Accounts-全部账号直连对话"
    @State private var isExportingDirectChat = false
    @State private var openedRecordsAlertMessage = ""
    @State private var isShowingOpenedRecordsAlert = false
    @State private var isShowingClearAllNotesConfirmation = false
    @State private var isShowingClearAllQuotasConfirmation = false
    @State private var isShowingClearArchivedAccountsConfirmation = false
    @State private var isShowingClearAllOpenedRecordsConfirmation = false
    @State private var isShowingClearAllPinsConfirmation = false
    @State private var isShowingClearAllFavoritesConfirmation = false
    @State private var isShowingNoteTemplates = false
    @State private var isShowingProxyPools = false
    @State private var isShowingSiteAdapters = false
    @State private var isCheckingUpdate = false
    @State private var updateMessage = ""
    @State private var isShowingUpdateAlert = false
    @State private var isShowingClearPreviewHistoryConfirmation = false
    @State private var isShowingClearDirectChatConfirmation = false
    @State private var noticesEnabled = LocalNotices.isEnabled
    @State private var isShowingNoticePermissionAlert = false

    @ObservedObject private var previewHistory = PreviewHistoryStore.shared
    @State private var isShowingNotesShareSheet = false
    @State private var isShowingArchivedShareSheet = false
    @State private var isShowingAllSiteAddressesShareSheet = false
    @State private var isShowingAllQuotasShareSheet = false
    @State private var isImportingNotes = false
    @State private var notesImportAlertTitle = "导入完成"
    @State private var notesImportMessage = ""
    @State private var isShowingNotesImportAlert = false
    @State private var pendingImportNotes: [(name: String, note: String)] = []
    @State private var pendingImportNotesMatchedCount = 0
    @State private var pendingImportNotesSkippedCount = 0
    @State private var isShowingNotesImportConfirmation = false

    /// One screen's lock background: its own picture or the default dark one,
    /// with the buttons to choose, replace or remove it.
    @ViewBuilder
    private func lockBackgroundRow(slot: LockBackgroundSlot, photo: Binding<PhotosPickerItem?>) -> some View {
        let hasImage = lockBackgroundStore.imageData(for: slot) != nil
        VStack(alignment: .leading, spacing: 8) {
            Text(slot.title)
                .font(.subheadline.weight(.semibold))
            PhotosPicker(selection: photo, matching: .images) {
                Label(hasImage ? "更换图片" : "选择图片", systemImage: "photo")
            }
            .disabled(isLoadingLockBackground)
            if hasImage {
                Button(role: .destructive) {
                    lockBackgroundStore.removeImage(for: slot)
                } label: {
                    Label("移除图片", systemImage: "trash")
                }
            }
            lockBackgroundPreview(for: slot)
        }
        .padding(.vertical, 4)
    }

    /// A small preview of one screen's lock backdrop: the chosen picture, or the default dark one.
    @ViewBuilder
    private func lockBackgroundPreview(for slot: LockBackgroundSlot) -> some View {
        if let data = lockBackgroundStore.imageData(for: slot), let image = UIImage(data: data) {
            VStack(alignment: .leading, spacing: 6) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(.primary.opacity(0.1), lineWidth: 1)
                    }
                Text("当前锁定背景")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(red: 0.045, green: 0.045, blue: 0.055))
                VStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                    Text("默认深色背景")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 120)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.primary.opacity(0.1), lineWidth: 1)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The chosen default template, falling back to 不套用 when it was deleted.
    private var defaultTemplateBinding: Binding<String> {
        Binding(
            get: {
                noteTemplates.templates.contains { $0.id.uuidString == storedDefaultTemplateID }
                    ? storedDefaultTemplateID
                    : ""
            },
            set: { storedDefaultTemplateID = $0 }
        )
    }

    /// Every saved page of every account that has any, one line per page.
    private var allVisitedPagesText: String {
        accountProfiles.flatMap { profile in
            visitedPageStore.pages(for: profile.id).map { page in
                "\(profile.name)｜\(page.displayTitle)｜\(page.address)"
            }
        }
        .joined(separator: "\n")
    }

    /// Accounts that currently have a saved private note.
    private var accountsWithNoteCount: Int {
        accountProfiles.filter { profile in
            !profile.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    /// Every account's private note, one line per account, line breaks flattened.
    private var allNotesText: String {
        accountProfiles.compactMap { profile -> String? in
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

    /// Every account's website address, one line per account: the account name
    /// first, then the address it is set to open.
    private var allSiteAddressesText: String {
        accountProfiles.map { profile in
            "\(profile.name)｜\(profile.siteAddress)"
        }
        .joined(separator: "\n")
    }

    /// Accounts that currently have a saved quota／usage line.
    private var accountsWithQuotaCount: Int {
        accountProfiles.filter { profile in
            let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !quota.isEmpty
        }.count
    }

    /// Every account's saved quota／usage line and update time, one line per account:
    /// the account name first, then the quota and when it was updated. Line breaks
    /// are flattened, and accounts without a quota line are left out.
    private var allQuotaText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return accountProfiles.compactMap { profile -> String? in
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

    /// Accounts that currently hold a cached latest message, across every saved account.
    private var accountsWithCachedPreview: Int {
        accountProfiles.filter { $0.latestMessagePreview != nil }.count
    }

    /// Every account's cached latest message, one line per account.
    private var allMessagePreviewsText: String {
        accountProfiles.compactMap { profile -> String? in
            guard let preview = profile.latestMessagePreview else { return nil }
            let flattened = preview
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(profile.name)｜\(flattened)"
        }
        .joined(separator: "\n")
    }

    /// How many saved accounts are currently archived.
    private var archivedAccountCount: Int {
        accountProfiles.filter(\.isArchived).count
    }

    /// Accounts that have been opened or carry a last-opened time.
    private var accountsWithOpenedRecord: [MuseProfile] {
        accountProfiles.filter { $0.hasBeenOpened || $0.lastOpenedAt != nil }
    }

    /// How many saved accounts are currently marked as favorites.
    private var favoriteAccountCount: Int {
        accountProfiles.filter(\.isFavorite).count
    }

    /// How many saved accounts are currently pinned.
    private var pinnedAccountCount: Int {
        accountProfiles.filter { $0.pinnedAt != nil }.count
    }

    /// How many saved accounts have been opened at least once.
    private var openedAccountCount: Int {
        accountProfiles.filter(\.hasBeenOpened).count
    }

    /// How many saved accounts have never been opened.
    private var neverOpenedAccountCount: Int {
        accountProfiles.filter { !$0.hasBeenOpened }.count
    }

    /// Every opened record, one line per account: the account name, whether it
    /// was opened and when. Accounts with no record are skipped.
    private var allOpenedRecordsText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return accountsWithOpenedRecord.map { profile in
            let openedState = profile.hasBeenOpened ? "已打开过" : "未打开过"
            let openedAt = profile.lastOpenedAt.map { formatter.string(from: $0) } ?? "未知"
            return "\(profile.name)｜\(openedState)｜\(openedAt)"
        }
        .joined(separator: "\n")
    }

    /// Accounts that currently have local direct-chat messages, in list order.
    private var accountsWithDirectChat: [MuseProfile] {
        _ = directChatPresenceRevision
        return accountProfiles.filter {
            ChatHistoryDatabase.shared.hasDirectMessages(profileID: $0.id)
        }
    }

    /// Every account's local direct-chat messages, one block per account: the
    /// account name first, then one line per message giving the sender and the
    /// message text in order. Line breaks inside a message are flattened, empty
    /// replies are left out, and accounts with no saved messages are skipped.
    private var allDirectChatText: String {
        accountsWithDirectChat.compactMap { profile -> String? in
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
        .joined(separator: "\n\n")
    }

    /// How many sites the saved accounts are spread across, and the sites that
    /// hold the most accounts, busiest first, for the settings footer.
    private var siteAccountSummaryLine: String {
        let counts = Dictionary(grouping: accountProfiles, by: \.siteHost)
            .mapValues { $0.count }
        guard !counts.isEmpty else { return "还没有账号，暂无各网站的账号数。" }
        let topSites = counts
            .sorted { first, second in
                if first.value != second.value { return first.value > second.value }
                return first.key.localizedStandardCompare(second.key) == .orderedAscending
            }
            .prefix(3)
            .map { "\($0.key)（\($0.value) 个）" }
            .joined(separator: "、")
        return "现在有 \(accountProfiles.count) 个账号分布在 \(counts.count) 个网站，账号最多的是 \(topSites)。"
    }

    /// Every archived account's outline, one line per account: the account name
    /// first, then its workspace and site.
    private var archivedAccountsText: String {
        accountProfiles.filter(\.isArchived).map { profile in
            let workspace = profile.group.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(profile.name)｜工作区：\(workspace.isEmpty ? "未分组" : workspace)｜网站：\(profile.siteHost)"
        }
        .joined(separator: "\n")
    }

    /// How many saved note templates at least one account's note uses.
    private var inUseNoteTemplateCount: Int {
        let used = Set(accountProfiles.map { $0.note.trimmingCharacters(in: .whitespacesAndNewlines) })
        return noteTemplates.templates.filter { used.contains($0.text) }.count
    }

    /// Accounts that currently have saved visited pages.
    private var visitedPagesAccountCount: Int {
        visitedPageStore.accountsWithPagesCount
    }

    /// How many visited pages are saved in total.
    private var visitedPagesTotalCount: Int {
        visitedPageStore.totalPagesCount
    }

    /// How many different sites the saved visited pages come from.
    private var visitedPagesSiteCount: Int {
        visitedPageStore.savedPageSiteCount
    }

    /// How many saved pages were visited more than the given number of days ago.
    private func olderPagesCount(days: Int) -> Int {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return 0 }
        return visitedPageStore.pagesCount(olderThan: cutoff)
    }

    /// Asks first, then clears only the saved pages older than the chosen age.
    private func requestClearOlderPages(days: Int) {
        olderPagesDays = days
        isShowingClearOlderPagesConfirmation = true
    }

    var body: some View {
        formWithSharing
    }

    /// 设置页本身的表单、标题和完成按钮。拆开是为了让类型检查不被一整个巨大表达式卡住。
    private var settingsForm: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $isGroupingByWorkspace) {
                        Label("按工作区分组", systemImage: "folder")
                    }
                    lockBackgroundRow(slot: .lock, photo: $lockBackgroundPhoto)
                    lockBackgroundRow(slot: .switcher, photo: $switcherBackgroundPhoto)
                    PhotosPicker(selection: $sharedBackgroundPhoto, matching: .images) {
                        Label("两处共用同一张图片", systemImage: "photo.on.rectangle")
                    }
                    .disabled(isLoadingLockBackground)
                    Toggle(isOn: $usesCompactCards) {
                        Label("紧凑卡片", systemImage: "rectangle.compress.vertical")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Label("背景强度", systemImage: "circle.lefthalf.filled")
                        Slider(value: $backgroundIntensity, in: 0...1)
                            .tint(Color.accentColor)
                    }
                } header: {
                    Text("外观")
                } footer: {
                    CollapsibleFooterText(text: "「锁定背景」的隐私锁界面和切换器遮挡画面可以各自选择图片或保持默认的深色背景，也可以两处共用同一张图片。它们只改变背景显示，不会改动账号、资料、设置、预览、会话或解锁方式。")
                }

                Section {
                    Button {
                        Haptics.buttonTap()
                        UIPasteboard.general.string = allNotesText
                    } label: {
                        Label("复制全部账号备注", systemImage: "doc.on.doc")
                    }
                    .disabled(accountsWithNoteCount == 0)
                    Button {
                        Haptics.buttonTap()
                        isShowingNotesShareSheet = true
                    } label: {
                        Label("分享全部账号备注", systemImage: "square.and.arrow.up")
                    }
                    .disabled(accountsWithNoteCount == 0)
                    Button {
                        exportDocument = VisitedPagesTextDocument(text: allNotesText)
                        exportFilename = "Muse-Accounts-全部账号备注"
                        isExporting = true
                    } label: {
                        Label("导出全部账号备注", systemImage: "square.and.arrow.up")
                    }
                    .disabled(accountsWithNoteCount == 0)
                    Button {
                        Haptics.buttonTap()
                        exportDocument = VisitedPagesTextDocument(text: allQuotaText)
                        exportFilename = "Muse-Accounts-全部账号用量"
                        isExporting = true
                    } label: {
                        Label("导出全部账号用量", systemImage: "square.and.arrow.up")
                    }
                    .disabled(accountsWithQuotaCount == 0)
                    Button {
                        Haptics.buttonTap()
                        UIPasteboard.general.string = allQuotaText
                    } label: {
                        Label("复制全部账号用量", systemImage: "doc.on.doc")
                    }
                    .disabled(accountsWithQuotaCount == 0)
                    Button {
                        Haptics.buttonTap()
                        isShowingAllQuotasShareSheet = true
                    } label: {
                        Label("分享全部账号用量记录", systemImage: "square.and.arrow.up")
                    }
                    .disabled(accountsWithQuotaCount == 0)
                    Button {
                        Haptics.buttonTap()
                        UIPasteboard.general.string = allSiteAddressesText
                    } label: {
                        Label("复制全部账号网站地址", systemImage: "doc.on.doc")
                    }
                    .disabled(accountProfiles.isEmpty)
                    Button {
                        Haptics.buttonTap()
                        exportDocument = VisitedPagesTextDocument(text: allSiteAddressesText)
                        exportFilename = "Muse-Accounts-全部账号网站地址"
                        isExporting = true
                    } label: {
                        Label("导出全部账号网站地址", systemImage: "square.and.arrow.up")
                    }
                    .disabled(accountProfiles.isEmpty)
                    Button {
                        Haptics.buttonTap()
                        isShowingAllSiteAddressesShareSheet = true
                    } label: {
                        Label("分享全部账号网站地址", systemImage: "square.and.arrow.up")
                    }
                    .disabled(accountProfiles.isEmpty)
                    Button {
                        Haptics.buttonTap()
                        openedRecordsExportDocument = VisitedPagesTextDocument(text: allOpenedRecordsText)
                        openedRecordsExportFilename = "Muse-Accounts-全部账号打开记录"
                        isExportingOpenedRecords = true
                    } label: {
                        Label("导出全部账号打开记录", systemImage: "square.and.arrow.up")
                    }
                    .disabled(accountsWithOpenedRecord.isEmpty)
                    Button {
                        Haptics.buttonTap()
                        isImportingNotes = true
                    } label: {
                        Label("导入账号备注", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        Haptics.buttonTap()
                        isShowingNoteTemplates = true
                    } label: {
                        Label("备注模板", systemImage: "note.text.badge.plus")
                    }
                    Picker(selection: defaultTemplateBinding) {
                        Text("不套用").tag("")
                        ForEach(noteTemplates.templates) { template in
                            Text(template.text).tag(template.id.uuidString)
                        }
                    } label: {
                        Label("新建账号默认模板", systemImage: "note.text")
                    }
                    .disabled(noteTemplates.templates.isEmpty)
                    Button(role: .destructive) {
                        isShowingClearAllNotesConfirmation = true
                    } label: {
                        Label("清除全部账号备注", systemImage: "eraser")
                    }
                    .disabled(accountsWithNoteCount == 0)
                    Button(role: .destructive) {
                        isShowingClearAllQuotasConfirmation = true
                    } label: {
                        Label("清除全部账号用量", systemImage: "eraser")
                    }
                    .disabled(accountsWithQuotaCount == 0)
                    Button(role: .destructive) {
                        isShowingClearAllOpenedRecordsConfirmation = true
                    } label: {
                        Label("清除全部打开记录", systemImage: "eraser")
                    }
                    .disabled(accountsWithOpenedRecord.isEmpty)
                    Button(role: .destructive) {
                        isShowingClearAllPinsConfirmation = true
                    } label: {
                        Label("取消全部置顶", systemImage: "pin.slash")
                    }
                    .disabled(pinnedAccountCount == 0)
                    Button(role: .destructive) {
                        isShowingClearAllFavoritesConfirmation = true
                    } label: {
                        Label("取消全部收藏", systemImage: "star.slash")
                    }
                    .disabled(favoriteAccountCount == 0)
                    Button(role: .destructive) {
                        isShowingClearArchivedAccountsConfirmation = true
                    } label: {
                        Label("清空已归档账号", systemImage: "archivebox")
                    }
                    .disabled(archivedAccountCount == 0)
                    Button {
                        Haptics.buttonTap()
                        isShowingArchivedShareSheet = true
                    } label: {
                        Label("分享已归档账号", systemImage: "square.and.arrow.up")
                    }
                    .disabled(archivedAccountCount == 0)
                } header: {
                    Text("账号")
                } footer: {
                    Text(siteAccountSummaryLine)
                    Text("现在有 \(accountsWithNoteCount) 个账号保存了备注。")
                    Text("现在有 \(archivedAccountCount) 个账号已归档。")
                    Text("现在有 \(openedAccountCount) 个账号已打开过。")
                    Text("现在有 \(neverOpenedAccountCount) 个账号从未打开过。")
                    Text("现在有 \(accountsWithQuotaCount) 个账号保存了用量记录。")
                    if let newestQuotaAt {
                        Text("最近一次读入或刷新用量是在 \(newestQuotaAt, style: .relative)。")
                    } else {
                        Text("尚未更新用量。")
                    }
                    Text("已保存 \(noteTemplates.templates.count) 条备注模板，其中 \(inUseNoteTemplateCount) 条正被账号备注使用。")
                    Text("「新建账号默认模板」会在新建账号时把所选模板的文字预填到备注输入框；确认保存前不会写入任何账号，模板和已有账号的备注都不会改变。")
                }

                Section {
                    Button {
                        Haptics.buttonTap()
                        isShowingProxyPools = true
                    } label: {
                        Label("管理代理池", systemImage: "server.rack")
                    }
                    LabeledContent("已保存") {
                        Text("\(proxyPools.pools.count) 个代理池 · \(proxyPools.totalNodeCount) 个节点")
                    }
                } header: {
                    Text("代理池")
                } footer: {
                    Text("给账号指定代理池后可固定节点或轮换使用；节点连续失败 2 次会冷却 30 秒并换下一个，全部不可用时会明确报错，不会直连。")
                }

                messagePreviewSections
                visitedPagesSection
                directChatSection

                Section {
                    Button(role: .destructive) {
                        isShowingClearPreviewsConfirmation = true
                    } label: {
                        Label("清除全部消息预览", systemImage: "eraser")
                    }
                    .disabled(accountsWithPreviewCount == 0)
                    Button {
                        Haptics.buttonTap()
                        isShowingNoteTemplates = true
                    } label: {
                        Label("备注模板", systemImage: "note.text.badge.plus")
                    }
                } header: {
                    Text("数据管理")
                } footer: {
                    CollapsibleFooterText(text: "清除全部消息预览前会先确认；只有已缓存的最新消息和更新时间会被清除，账号、备注和登录会话都会保留。")
                }

                Section {
                    Toggle(isOn: privacyLockBinding) {
                        Label("隐私锁", systemImage: "lock.shield")
                    }
                    .disabled(!isPrivacyLockAvailable)
                    Picker(selection: $storedAutoLockDelay) {
                        ForEach(PrivacyAutoLockDelay.allCases) { delay in
                            Text(delay.title).tag(delay.rawValue)
                        }
                    } label: {
                        Label("自动上锁", systemImage: "timer")
                    }
                    .disabled(!isPrivacyLockEnabled || !isPrivacyLockAvailable)
                } header: {
                    Text("隐私")
                } footer: {
                    if isPrivacyLockAvailable {
                        CollapsibleFooterText(text: "打开后会要求使用 Face ID 或设备密码解锁账号列表，关闭时同样需要验证。离开 App 后按「自动上锁」的时间重新上锁；它只遮挡界面，不会加密或删除任何已保存的账号资料。")
                    } else {
                        Text("此设备尚未设置 Face ID 或密码，无法使用隐私锁。")
                    }
                }

                Section {
                    LabeledContent("iCloud 备份") {
                        Text(isICloudAvailable ? "可用" : "当前不可用")
                    }
                    if keychainBackupFailed {
                        Label("本机钥匙串备份失败，请检查设备钥匙串是否可用。", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    Button {
                        Haptics.buttonTap()
                        isShowingSiteAdapters = true
                    } label: {
                        Label("站点适配", systemImage: "square.grid.2x2")
                    }
                    Button {
                        checkForUpdate()
                    } label: {
                        Label(isCheckingUpdate ? "正在检查更新…" : "检查更新", systemImage: "arrow.down.circle")
                    }
                    .disabled(isCheckingUpdate)
                    LabeledContent("版本") {
                        Text(appVersion)
                    }
                } header: {
                    Text("关于")
                } footer: {
                    Text("站点适配决定每个网站的消息从哪里读取；网站改版导致读不到预览时，可以在这里改选择器，不用等新版本。")
                }
            }
            .navigationTitle("设置")
            .presentationBackground(.ultraThinMaterial)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }

    /// 锁定背景与直连保留条数的监听。单独拆出来，避免修饰符链太深导致栈溢出。
    private var formWithSettingsObservers: some View {
        AnyView(settingsForm)
            .onChange(of: lockBackgroundPhoto) { _, photo in
                guard let photo else { return }
                loadLockBackgroundPhoto(photo) { data in
                    lockBackgroundStore.setImage(from: data, for: .lock)
                }
            }
            .onChange(of: switcherBackgroundPhoto) { _, photo in
                guard let photo else { return }
                loadLockBackgroundPhoto(photo) { data in
                    lockBackgroundStore.setImage(from: data, for: .switcher)
                }
            }
            .onChange(of: sharedBackgroundPhoto) { _, photo in
                guard let photo else { return }
                loadLockBackgroundPhoto(photo) { data in
                    lockBackgroundStore.setBothImages(from: data)
                }
            }
            .onChange(of: storedDirectHistoryRetention) { _, newValue in
                guard let retention = DirectHistoryRetention(rawValue: newValue),
                      let limit = retention.limit else { return }
                ChatHistoryDatabase.shared.trimDirectMessages(keeping: limit)
            }
            .onReceive(NotificationCenter.default.publisher(for: .directChatPresenceChanged)) { _ in
                directChatPresenceRevision &+= 1
            }
            .alert("无法设置锁定背景", isPresented: $isShowingLockBackgroundError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请尝试选择另一张图片。")
            }
    }

    /// Loads the chosen photo and hands its data to the store, reporting a failure.
    private func loadLockBackgroundPhoto(_ photo: PhotosPickerItem, apply: @escaping (Data) -> Bool) {
        isLoadingLockBackground = true
        Task {
            defer {
                isLoadingLockBackground = false
                lockBackgroundPhoto = nil
                switcherBackgroundPhoto = nil
                sharedBackgroundPhoto = nil
            }
            guard let data = try? await photo.loadTransferable(type: Data.self),
                  apply(data) else {
                isShowingLockBackgroundError = true
                return
            }
        }
    }

    /// 清除类的确认框与三个子页面。分成几段，避免修饰符链太深导致栈溢出。
    private var formWithConfirmations: some View {
        AnyView(formWithClearGroup)
    }

    /// 清除类的确认框（一）。
    private var formWithClearGroup: some View {
        AnyView(formWithPreviewGroup)
            .confirmationDialog(
                "清除全部账号的备注？",
                isPresented: $isShowingClearAllNotesConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除备注", role: .destructive) {
                    onClearAllNotes()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会清除每个账号保存的私有备注；名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
            }
            .confirmationDialog(
                "清除 \(accountsWithQuotaCount) 个账号的用量记录？",
                isPresented: $isShowingClearAllQuotasConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除用量记录", role: .destructive) {
                    onClearAllQuotas()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会清除每个账号已保存的用量文字和更新时间；名称、备注、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
            }
            .confirmationDialog(
                "清除 \(accountsWithOpenedRecord.count) 个账号的打开记录？",
                isPresented: $isShowingClearAllOpenedRecordsConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除打开记录", role: .destructive) {
                    onClearAllOpenedRecords()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会清空全部账号的打开状态与上次打开时间；名称、备注、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、已保存的 Muse 会话和所有设置都会保留。")
            }
            .confirmationDialog(
                "取消全部 \(pinnedAccountCount) 个账号的置顶？",
                isPresented: $isShowingClearAllPinsConfirmation,
                titleVisibility: .visible
            ) {
                Button("取消全部置顶", role: .destructive) {
                    onClearAllPins()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会取消每个账号的置顶，让列表恢复正常排序；名称、备注、工作区、收藏、头像、归档状态、消息预览、最近访问页面、打开记录、用量文字和 Muse 会话都会保留。")
            }
            .confirmationDialog(
                "取消全部 \(favoriteAccountCount) 个账号的收藏？",
                isPresented: $isShowingClearAllFavoritesConfirmation,
                titleVisibility: .visible
            ) {
                Button("取消全部收藏", role: .destructive) {
                    onClearAllFavorites()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会取消每个账号的收藏，让列表恢复正常排序；名称、备注、工作区、头像、置顶和归档状态、消息预览、最近访问页面、打开记录、用量文字和 Muse 会话都会保留。")
            }
    }

    /// 清除类的确认框（二）。
    private var formWithPreviewGroup: some View {
        AnyView(formWithSubSheetsGroup)
            .confirmationDialog(
                "清空全部 \(archivedAccountCount) 个已归档账号？",
                isPresented: $isShowingClearArchivedAccountsConfirmation,
                titleVisibility: .visible
            ) {
                Button("删除已归档账号", role: .destructive) {
                    onClearArchivedAccounts()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这会删除全部已归档的账号及其保存的 Muse 会话；未归档的账号、名称、备注、工作区、收藏、头像、置顶状态、预览、最近访问、最近打开时间和所有设置都会保留。")
            }
            .confirmationDialog(
                "清除 \(accountsWithPreviewCount) 个账号的消息预览？",
                isPresented: $isShowingClearPreviewsConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除 \(accountsWithPreviewCount) 个账号的消息预览", role: .destructive) {
                    onClearAllPreviews()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会清除已缓存的最新消息和更新时间；账号名称、备注、工作区和收藏都会保留，Muse 登录会话也不会被清除。")
            }
            .confirmationDialog(
                "清除 \(visitedPagesAccountCount) 个账号的最近访问？",
                isPresented: $isShowingClearVisitedPagesConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除最近访问", role: .destructive) {
                    VisitedPageStore.shared.clearAll()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会清除每个账号保存的最近访问页面；账号名称、备注、工作区、收藏、头像、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
            }
            .confirmationDialog(
                "清除 \(olderPagesDays) 天前的 \(olderPagesCount(days: olderPagesDays)) 个页面？",
                isPresented: $isShowingClearOlderPagesConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除较旧页面", role: .destructive) {
                    if let cutoff = Calendar.current.date(byAdding: .day, value: -olderPagesDays, to: Date()) {
                        visitedPageStore.clear(olderThan: cutoff)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会移除访问时间早于 \(olderPagesDays) 天前的最近访问页面；较新的页面及其顺序，以及账号名称、备注、工作区、收藏、头像、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
            }
            .sheet(isPresented: $isShowingAllVisitedPages) {
                AllVisitedPagesSheet(profiles: accountProfiles, onOpen: onOpenVisitedPage)
            }
            .sheet(isPresented: $isShowingNoteTemplates) {
                NoteTemplatesView(profiles: accountProfiles, onOpenAccount: onOpenAccount)
            }
    }

    /// 清除类的确认框与代理池、站点适配子页面。
    private var formWithSubSheetsGroup: some View {
        AnyView(formWithSettingsObservers)
            .sheet(isPresented: $isShowingProxyPools) {
                ProfileProxyPoolView()
            }
            .sheet(isPresented: $isShowingSiteAdapters) {
                SiteAdapterSettingsView()
            }
            .confirmationDialog(
                "清除全部 \(previewHistory.entries.count) 条消息记录？",
                isPresented: $isShowingClearPreviewHistoryConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除记录", role: .destructive) {
                    previewHistory.clearAll()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除本机保存的历史文字；账号、备注、资料、设置、缓存的消息预览和 Muse 会话都会保留。")
            }
            .confirmationDialog(
                "清除全部 \(ChatHistoryDatabase.shared.directMessageAccountCount) 个账号的直连对话？",
                isPresented: $isShowingClearDirectChatConfirmation,
                titleVisibility: .visible
            ) {
                Button("清除直连对话", role: .destructive) {
                    ChatHistoryDatabase.shared.clearAllDirectMessages()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会清除每个账号在本机保存的直连对话消息；名称、备注、工作区、收藏、头像、置顶和归档状态、消息预览、最近访问页面、已保存的附件文件、账号资料、设置和 Muse 会话都会保留。")
            }
    }

    /// 整页的入口：在这里擦除类型，修饰符链保持短浅。
    private var formWithSharing: some View {
        AnyView(formWithShareGroup)
    }

    /// 提示与分享。
    private var formWithShareGroup: some View {
        AnyView(formWithImportGroup)
            .alert("检查更新", isPresented: $isShowingUpdateAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(updateMessage)
            }
            .alert("需要通知权限", isPresented: $isShowingNoticePermissionAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("系统还没有允许通知，请在「设置 → 通知 → Turbo」里打开权限后重试。")
            }
            .sheet(isPresented: $isShowingNotesShareSheet) {
                ActivityShareSheet(items: [allNotesText])
            }
            .sheet(isPresented: $isShowingArchivedShareSheet) {
                ActivityShareSheet(items: [archivedAccountsText])
            }
            .sheet(isPresented: $isShowingAllSiteAddressesShareSheet) {
                ActivityShareSheet(items: [allSiteAddressesText])
            }
            .sheet(isPresented: $isShowingAllQuotasShareSheet) {
                ActivityShareSheet(items: [allQuotaText])
            }
    }

    /// 导入备注与导出文件。
    private var formWithImportGroup: some View {
        AnyView(formWithExportGroup)
            .fileImporter(
                isPresented: $isImportingNotes,
                allowedContentTypes: [.plainText],
                allowsMultipleSelection: false,
                onCompletion: importNotes
            )
            .alert(notesImportAlertTitle, isPresented: $isShowingNotesImportAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(notesImportMessage)
            }
            .confirmationDialog(
                "导入账号备注？",
                isPresented: $isShowingNotesImportConfirmation,
                titleVisibility: .visible
            ) {
                Button("应用备注") {
                    let entries = pendingImportNotes
                    let skippedBefore = pendingImportNotesSkippedCount
                    pendingImportNotes = []
                    let summary = onImportNotes(entries)
                    notesImportAlertTitle = "导入完成"
                    notesImportMessage = "已更新 \(summary.updated) 个账号的备注，跳过 \(skippedBefore + summary.skipped) 行。"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        isShowingNotesImportAlert = true
                    }
                }
                Button("取消", role: .cancel) {
                    pendingImportNotes = []
                    pendingImportNotesMatchedCount = 0
                    pendingImportNotesSkippedCount = 0
                }
            } message: {
                Text("有 \(pendingImportNotesMatchedCount) 行匹配到账号，跳过 \(pendingImportNotesSkippedCount) 行。确认后只会把这些备注设置到同名账号；账号名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: exportFilename
            ) { _ in }
            .fileExporter(
                isPresented: $isExportingOpenedRecords,
                document: openedRecordsExportDocument,
                contentType: .plainText,
                defaultFilename: openedRecordsExportFilename
            ) { result in
                switch result {
                case .success:
                    let written = accountsWithOpenedRecord.count
                    let skipped = accountProfiles.count - written
                    openedRecordsAlertMessage = skipped > 0
                        ? "已写出 \(written) 个账号的打开记录，跳过 \(skipped) 个没有记录的账号。"
                        : "已写出 \(written) 个账号的打开记录。"
                case .failure:
                    openedRecordsAlertMessage = "导出打开记录失败，请稍后再试。"
                }
                isShowingOpenedRecordsAlert = true
            }
            .alert("导出打开记录", isPresented: $isShowingOpenedRecordsAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(openedRecordsAlertMessage)
            }
    }

    /// 直连对话导出。
    private var formWithExportGroup: some View {
        AnyView(formWithConfirmations)
            .fileExporter(
                isPresented: $isExportingDirectChat,
                document: directChatExportDocument,
                contentType: .plainText,
                defaultFilename: directChatExportFilename
            ) { _ in }
    }

    /// Reads "账号名｜备注" lines from the chosen text file, shows how many lines
    /// match an account and how many are skipped, and waits for confirmation
    /// before applying any note.
    private func importNotes(_ result: Result<[URL], Error>) {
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
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                var entries: [(name: String, note: String)] = []
                var skipped = 0
                for line in text.split(whereSeparator: \.isNewline) {
                    let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedLine.isEmpty else { continue }
                    guard let separatorIndex = trimmedLine.firstIndex(of: "｜") else {
                        skipped += 1
                        continue
                    }
                    let name = String(trimmedLine[..<separatorIndex])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let note = String(trimmedLine[trimmedLine.index(after: separatorIndex)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, !note.isEmpty else {
                        skipped += 1
                        continue
                    }
                    entries.append((name: name, note: note))
                }
                let matchedEntries = entries.filter { entry in
                    accountProfiles.contains { $0.name == entry.name }
                }
                pendingImportNotes = matchedEntries
                pendingImportNotesMatchedCount = matchedEntries.count
                pendingImportNotesSkippedCount = skipped + entries.count - matchedEntries.count
                isShowingNotesImportConfirmation = true
            } catch {
                notesImportAlertTitle = "导入失败"
                notesImportMessage = "无法读取所选文件。"
                isShowingNotesImportAlert = true
            }
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            notesImportAlertTitle = "导入失败"
            notesImportMessage = "无法读取所选文件。"
            isShowingNotesImportAlert = true
        }
    }

    /// Asks GitHub for the newest release and says what it found.
    private func checkForUpdate() {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        Task {
            defer { isCheckingUpdate = false }
            do {
                let info = try await UpdateChecker.check()
                if info.isNewer {
                    updateMessage = "有新版本 \(info.latestVersion)，当前是 \(info.currentVersion)。\n\n可在 GitHub 的 Releases 页面下载后自签安装。"
                } else {
                    updateMessage = "已经是最新版本（\(info.currentVersion)）。"
                }
            } catch {
                updateMessage = error.localizedDescription
            }
            isShowingUpdateAlert = true
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version)（build \(build)）"
    }

    /// 消息预览与消息记录两段，单独拆出来，免得整个设置页的表达式太大。
    private var messagePreviewSections: some View {
        Group {
            Section {
                Toggle(isOn: $areMessagePreviewsRevealed) {
                    Label("显示消息预览", systemImage: "eye")
                }
                Picker(selection: $storedMessagePreviewLength) {
                    ForEach(MessagePreviewLength.allCases) { length in
                        Text(length.title).tag(length.rawValue)
                    }
                } label: {
                    Label("消息预览长度", systemImage: "text.alignleft")
                }
                Picker(selection: $storedPreviewExpiry) {
                    ForEach(PreviewExpiry.allCases) { expiry in
                        Text(expiry.title).tag(expiry.rawValue)
                    }
                } label: {
                    Label("预览过期", systemImage: "hourglass")
                }
                Button {
                    exportDocument = VisitedPagesTextDocument(text: allMessagePreviewsText)
                    exportFilename = "Muse-Accounts-全部消息预览"
                    isExporting = true
                } label: {
                    Label("导出全部消息预览", systemImage: "square.and.arrow.up")
                }
                .disabled(accountsWithCachedPreview == 0)
                Toggle(isOn: localNoticesBinding) {
                    Label("新消息通知", systemImage: "bell.badge")
                }
            } header: {
                Text("消息预览")
            } footer: {
                messagePreviewFooter
            }

            Section {
                Button(role: .destructive) {
                    isShowingClearPreviewHistoryConfirmation = true
                } label: {
                    Label("清除全部消息记录", systemImage: "eraser")
                }
                .disabled(previewHistory.entries.isEmpty)
            } header: {
                Text("消息记录")
            } footer: {
                Text("消息记录是每次预览变化时留下的历史文字，只保存在本机，最多为每个账号保留 40 条。清除它不会改动账号、会话或当前缓存的预览。")
            }
        }
    }

    @ViewBuilder
    private var messagePreviewFooter: some View {
        Text("长度设置只影响之后同步到的消息，已有预览保持不变。预览超过所选时间后，会在下次打开 App 时自动清除。")
        Text("现在有 \(accountsWithPreviewCount) 个账号保存了消息预览。")
        if let newestPreviewAt {
            Text("最新一条预览是在 \(newestPreviewAt, style: .relative) 到达的。")
        } else {
            Text("还没有捕获到任何消息预览。")
        }
        Text("已为 \(previewHistory.accountCount) 个账号保存了 \(previewHistory.entries.count) 条消息记录。")
        Text("「新消息通知」在 App 还在运行时（包括切到后台或锁屏）用系统通知提醒其他账号收到的消息；App 被完全关掉后不会提醒。")
    }

    /// 最近访问的导出与清理。
    private var visitedPagesSection: some View {
        Section {
            Button {
                isShowingAllVisitedPages = true
            } label: {
                Label("查看全部最近访问", systemImage: "list.bullet")
            }
            .disabled(visitedPagesTotalCount == 0)
            Button {
                exportDocument = VisitedPagesTextDocument(text: allVisitedPagesText)
                exportFilename = "Muse-Accounts-全部最近访问"
                isExporting = true
            } label: {
                Label("导出全部最近访问", systemImage: "square.and.arrow.up")
            }
            .disabled(visitedPagesAccountCount == 0)
            Menu {
                Button("清除 7 天前的页面") {
                    requestClearOlderPages(days: 7)
                }
                .disabled(olderPagesCount(days: 7) == 0)
                Button("清除 30 天前的页面") {
                    requestClearOlderPages(days: 30)
                }
                .disabled(olderPagesCount(days: 30) == 0)
            } label: {
                Label("清除较旧的最近访问", systemImage: "clock.badge.xmark")
            }
            .disabled(visitedPagesTotalCount == 0)
            Button(role: .destructive) {
                isShowingClearVisitedPagesConfirmation = true
            } label: {
                Label("清除全部最近访问", systemImage: "eraser")
            }
            .disabled(visitedPagesAccountCount == 0)
        } header: {
            Text("最近访问")
        } footer: {
            Text("清除每个账号保存的最近访问页面，账号名称、备注、工作区、收藏、头像、置顶状态、消息预览、最近打开时间和 Muse 会话都会保留。")
            Text("现在有 \(visitedPagesAccountCount) 个账号保存了最近访问页面，一共保存了 \(visitedPagesTotalCount) 个页面。")
            Text("这些页面来自 \(visitedPagesSiteCount) 个网站。")
        }
    }

    /// 直连对话本地记录的保留条数。
    private var directChatSection: some View {
        Section {
            Picker(selection: $storedDirectHistoryRetention) {
                ForEach(DirectHistoryRetention.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            } label: {
                Label("保留条数", systemImage: "bubble.left.and.bubble.right")
            }
            Button {
                Haptics.buttonTap()
                directChatExportDocument = VisitedPagesTextDocument(text: allDirectChatText)
                directChatExportFilename = "Muse-Accounts-全部账号直连对话"
                isExportingDirectChat = true
            } label: {
                Label("导出全部账号直连对话", systemImage: "square.and.arrow.up")
            }
            .disabled(accountsWithDirectChat.isEmpty)
            Button(role: .destructive) {
                isShowingClearDirectChatConfirmation = true
            } label: {
                Label("清除全部直连对话", systemImage: "eraser")
            }
            .disabled(ChatHistoryDatabase.shared.directMessageAccountCount == 0)
        } header: {
            Text("直连对话")
        } footer: {
            Text("选择后只清理每个账号较早的多余本地对话记录，保留最近的消息、已保存的附件文件、账号资料与 Muse 会话；没有记录时不会改动。")
            Text("本机一共保存了 \(ChatHistoryDatabase.shared.totalDirectMessageCount) 条直连对话消息，有 \(ChatHistoryDatabase.shared.directMessageAccountCount) 个账号保存了记录。")
        }
    }

    /// 打开时向系统申请一次通知权限；被拒绝了就把开关退回并说明去哪里打开。
    private var localNoticesBinding: Binding<Bool> {
        Binding(
            get: { noticesEnabled },
            set: { isEnabled in
                guard isEnabled != noticesEnabled else { return }
                noticesEnabled = isEnabled
                LocalNotices.isEnabled = isEnabled
                guard isEnabled else { return }
                Task {
                    guard await LocalNotices.shared.requestAuthorization() else {
                        LocalNotices.isEnabled = false
                        noticesEnabled = false
                        isShowingNoticePermissionAlert = true
                        return
                    }
                }
            }
        )
    }

    /// Enabling and disabling both verify the device owner, so the lock cannot simply be
    /// switched off by whoever happens to be holding an unlocked phone.
    private var privacyLockBinding: Binding<Bool> {
        Binding(
            get: { isPrivacyLockEnabled },
            set: { isEnabled in
                guard isEnabled != isPrivacyLockEnabled else { return }
                Task {
                    guard await ProfilePrivacyLock.authenticate() else { return }
                    isPrivacyLockEnabled = isEnabled
                }
            }
        )
    }
}
