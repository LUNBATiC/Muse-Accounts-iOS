import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var store = ProfileStore()
    @StateObject private var backgroundStore = AccountListBackgroundStore()
    @State private var navigationPath: [UUID] = []
    @AppStorage("muse-accounts:ios:selected-workspace:v1") private var storedSelectedGroup = ""
    @AppStorage("muse-accounts:ios:sort-order:v1") private var storedSortOrder = ProfileSortOrder.name.rawValue
    @AppStorage("muse-accounts:ios:group-by-workspace:v1") private var isGroupingByWorkspace = false
    @AppStorage("muse-accounts:ios:message-preview-length:v1") private var storedMessagePreviewLength = MessagePreviewLength.standard.rawValue
    @AppStorage("muse-accounts:ios:privacy-lock:v1") private var isPrivacyLockEnabled = false
    @State private var isListUnlocked = false
    @State private var isAuthenticatingForLock = false
    @State private var favoriteFilter = ProfileFavoriteFilter.all
    @State private var searchText = ""
    @State private var isSearching = false
    @FocusState private var isSearchFieldFocused: Bool
    @State private var collapsedWorkspaceGroups: Set<String> = []
    @AppStorage("muse-accounts:ios:show-message-previews:v1") private var areMessagePreviewsRevealed = false
    @State private var isSelectingProfiles = false
    @State private var selectedProfileIDs: Set<UUID> = []
    @State private var draggedProfileID: UUID?
    @State private var backupDocument = ProfileBackupDocument()
    @State private var isExportingBackup = false
    @State private var isImportingBackup = false
    @State private var backupErrorMessage = ""
    @State private var isShowingBackupError = false
    @State private var editorProfile: MuseProfile?
    @State private var isShowingEditor = false
    @State private var isShowingWorkspaceManager = false
    @State private var isShowingSettings = false
    @State private var isShowingBackgroundSettings = false
    @State private var batchFavoriteMessage: String?
    @State private var profileToDelete: MuseProfile?
    @State private var isShowingDeleteConfirmation = false
    @State private var profileToClearSession: MuseProfile?
    @State private var pendingSessionClearIDs: Set<UUID> = []

    private var selectedGroup: String? {
        guard !storedSelectedGroup.isEmpty, groups.contains(storedSelectedGroup) else { return nil }
        return storedSelectedGroup
    }

    private var sortOrder: ProfileSortOrder {
        ProfileSortOrder(rawValue: storedSortOrder) ?? .name
    }

    private var groups: [String] {
        Array(Set(store.profiles.map(\.group).filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleProfiles: [MuseProfile] {
        let manualPositions = Dictionary(
            uniqueKeysWithValues: store.profiles.enumerated().map { ($0.element.id, $0.offset) }
        )
        let query = normalizedSearchText
        return store.profiles
            .filter { profile in
                (selectedGroup == nil || profile.group == selectedGroup)
                    && (favoriteFilter == .all || profile.isFavorite)
                    && (query.isEmpty || profile.matchesSearch(query))
            }
            .sorted { first, second in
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
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                case .workspace:
                    let firstGroup = first.group.trimmingCharacters(in: .whitespacesAndNewlines)
                    let secondGroup = second.group.trimmingCharacters(in: .whitespacesAndNewlines)
                    if firstGroup.isEmpty != secondGroup.isEmpty {
                        return !firstGroup.isEmpty
                    }
                    if !firstGroup.isEmpty {
                        let comparison = firstGroup.localizedStandardCompare(secondGroup)
                        if comparison != .orderedSame {
                            return comparison == .orderedAscending
                        }
                    }
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                case .recentlyOpened:
                    return first.name.localizedStandardCompare(second.name) == .orderedAscending
                case .manual:
                    return manualPositions[first.id, default: 0] < manualPositions[second.id, default: 0]
                }
            }
    }

    private var workspaceSections: [WorkspaceProfileSection] {
        let profilesByWorkspace = Dictionary(grouping: visibleProfiles) {
            $0.group.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return profilesByWorkspace.keys
            .sorted { first, second in
                if first.isEmpty != second.isEmpty {
                    return !first.isEmpty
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
            MusePagePool.shared.onPreviewCaptured = { profileID, text in
                store.updateLatestMessagePreview(profileID, text: text)
            }
            authenticateForLockIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            MusePagePool.shared.evictAllButActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            // Cover the list before iOS takes the app switcher snapshot.
            if isPrivacyLockEnabled {
                isListUnlocked = false
            }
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
                isListUnlocked = false
            } else {
                normalizeSelectedGroup()
                authenticateForLockIfNeeded()
            }
        }
    }

    private var isLocked: Bool {
        isPrivacyLockEnabled && !isListUnlocked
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
        VStack(spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)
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
            .disabled(!ProfilePrivacyLock.isAvailable)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private var accountList: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if store.profiles.isEmpty {
                    emptyState
                } else {
                    profileList
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) {
                if isSearching, !isSelectingProfiles {
                    searchBar
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelectingProfiles {
                    selectionActionsBar
                } else if let batchFavoriteMessage {
                    Text(batchFavoriteMessage)
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .toolbar {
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
                        workspaceFilter
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        searchToggleButton
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        favoriteFilterMenu
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        sortMenu
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        profileOptionsMenu
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            presentEditor(for: nil)
                        } label: {
                            Image(systemName: "plus")
                                .fontWeight(.semibold)
                        }
                        .accessibilityLabel("添加账号")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { profileID in
                if let profile = store.profile(with: profileID) {
                    MuseAccountView(
                        profile: profile,
                        onSessionViewClosed: { finishPendingSessionClear(profileID) }
                    )
                    .onAppear { store.markOpened(profileID) }
                } else {
                    ContentUnavailableView("账号不存在", systemImage: "person.crop.circle.badge.questionmark")
                }
            }
            .onAppear { normalizeSelectedGroup() }
            .onChange(of: groups) { _, _ in
                normalizeSelectedGroup()
            }
            .onChange(of: navigationPath) { previousPath, newPath in
                if !previousPath.isEmpty, newPath.isEmpty {
                    Haptics.accountClosed()
                }
                // Returning to the list re-locks it, so the lock is not bypassed by navigating back.
                guard isPrivacyLockEnabled else { return }
                if !previousPath.isEmpty, newPath.isEmpty {
                    isListUnlocked = false
                    authenticateForLockIfNeeded()
                }
            }
        }
        .sheet(isPresented: $isShowingEditor) {
            ProfileEditorView(profile: editorProfile) { name, note, group, avatarData in
                if let editorProfile {
                    store.update(editorProfile.id, name: name, note: note, group: group, avatarData: avatarData)
                } else {
                    store.add(name: name, note: note, group: group, avatarData: avatarData)
                }
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            AccountListSettingsView(
                isGroupingByWorkspace: $isGroupingByWorkspace,
                areMessagePreviewsRevealed: $areMessagePreviewsRevealed,
                storedMessagePreviewLength: $storedMessagePreviewLength,
                isPrivacyLockEnabled: $isPrivacyLockEnabled,
                isPrivacyLockAvailable: ProfilePrivacyLock.isAvailable
            )
        }
        .sheet(isPresented: $isShowingWorkspaceManager) {
            WorkspaceManagerView(store: store)
        }
        .sheet(isPresented: $isShowingBackgroundSettings) {
            AccountListBackgroundSettingsView(store: backgroundStore)
        }
        .confirmationDialog(
            "删除账号？",
            isPresented: $isShowingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除账号", role: .destructive) {
                if let profileToDelete {
                    store.delete(profileToDelete.id)
                }
                profileToDelete = nil
            }
            Button("取消", role: .cancel) {
                profileToDelete = nil
            }
        } message: {
            Text("这也会清除该账号独立保存的 Muse 登录会话。")
        }
        .fileExporter(
            isPresented: $isExportingBackup,
            document: backupDocument,
            contentType: .json,
            defaultFilename: "Muse-Accounts-Backup"
        ) { result in
            if case let .failure(error) = result, !isUserCancellation(error) {
                presentBackupError(error)
            }
        }
        .fileImporter(
            isPresented: $isImportingBackup,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false,
            onCompletion: importBackup
        )
        .alert("资料备份失败", isPresented: $isShowingBackupError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(backupErrorMessage)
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
                            DisclosureGroup(isExpanded: workspaceExpansionBinding(for: section.workspace)) {
                                VStack(spacing: 12) {
                                    ForEach(section.profiles, id: \.id) { profile in
                                        profileCard(profile)
                                    }
                                }
                                .padding(.top, 12)
                            } label: {
                                HStack {
                                    Label(
                                        section.title,
                                        systemImage: section.workspace.isEmpty ? "tray" : "folder"
                                    )
                                    Spacer()
                                    Text("\(section.profiles.count)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .font(.headline)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.top, 12)
                } else {
                    VStack(spacing: 12) {
                        ForEach(visibleProfiles, id: \.id) { profile in
                            profileCard(profile)
                        }
                    }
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
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .overlay(Color(uiColor: .systemBackground).opacity(0.46))
            }
            .ignoresSafeArea()
        } else {
            Color(uiColor: .systemBackground)
        }
    }

    private func profileCard(_ profile: MuseProfile) -> some View {
        profileRow(profile)
            .padding(.vertical, 10)
            .glassSurface()
            .padding(.horizontal, 16)
    }

    private var emptyListTitle: String {
        if !normalizedSearchText.isEmpty {
            return "没有匹配的账号"
        }
        return favoriteFilter == .favorites
            ? (selectedGroup == nil ? "暂无收藏账号" : "当前工作区暂无收藏账号")
            : "当前工作区暂无账号"
    }

    private var emptyListDescription: String {
        if !normalizedSearchText.isEmpty {
            return "换一个名称或备注里的词试试。"
        }
        return favoriteFilter == .favorites
            ? "收藏的账号会显示在这里。"
            : "添加账号或切换工作区。"
    }

    private func workspaceExpansionBinding(for workspace: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedWorkspaceGroups.contains(workspace) },
            set: { isExpanded in
                if isExpanded {
                    collapsedWorkspaceGroups.remove(workspace)
                } else {
                    collapsedWorkspaceGroups.insert(workspace)
                }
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
        }
    }

    private var workspaceFilter: some View {
        Menu {
            Button {
                storedSelectedGroup = ""
            } label: {
                if selectedGroup == nil {
                    Label("全部工作区", systemImage: "checkmark")
                } else {
                    Text("全部工作区")
                }
            }

            if !groups.isEmpty {
                Divider()
                ForEach(groups, id: \.self) { group in
                    Button {
                        storedSelectedGroup = group
                    } label: {
                        if selectedGroup == group {
                            Label(group, systemImage: "checkmark")
                        } else {
                            Text(group)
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

    /// The search field lives behind a toolbar button rather than taking over the home
    /// screen, so the account list keeps its full height until search is actually used.
    private var searchToggleButton: some View {
        Button {
            if isSearching {
                closeSearch()
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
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
                    .foregroundStyle(.secondary)
                TextField("搜索名称或备注", text: $searchText)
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())

            if !normalizedSearchText.isEmpty {
                Text("\(visibleProfiles.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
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
        withAnimation(.easeOut(duration: 0.2)) {
            isSearching = false
        }
    }

    private var favoriteFilterMenu: some View {
        Menu {
            ForEach(ProfileFavoriteFilter.allCases) { filter in
                Button {
                    favoriteFilter = filter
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

    private var sortMenu: some View {
        Menu {
            ForEach(ProfileSortOrder.allCases) { order in
                Button {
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
                isShowingSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            Divider()
            Button {
                beginSelection()
            } label: {
                Label("多选账号", systemImage: "checkmark.circle")
            }
            Divider()
            Button {
                isShowingBackgroundSettings = true
            } label: {
                Label("列表背景", systemImage: "photo")
            }
            Divider()
            Button {
                prepareBackupExport()
            } label: {
                Label("导出资料", systemImage: "square.and.arrow.up")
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

    private var selectionActionsBar: some View {
        HStack(spacing: 12) {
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
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func beginSelection() {
        selectedProfileIDs = []
        isSelectingProfiles = true
    }

    private func endSelection() {
        isSelectingProfiles = false
        selectedProfileIDs = []
    }

    private func applyBatchFavorite(_ isFavorite: Bool) {
        let count = selectedProfileIDs.count
        guard count > 0 else { return }
        store.setFavorite(selectedProfileIDs, isFavorite: isFavorite)
        endSelection()
        batchFavoriteMessage = isFavorite ? "已将 \(count) 个账号设为收藏" : "已取消 \(count) 个账号的收藏"
    }

    private func toggleSelection(of profile: MuseProfile) {
        if selectedProfileIDs.contains(profile.id) {
            selectedProfileIDs.remove(profile.id)
        } else {
            selectedProfileIDs.insert(profile.id)
        }
    }

    @ViewBuilder
    private func profileActionMenuItems(_ profile: MuseProfile) -> some View {
        Button {
            store.toggleFavorite(profile.id)
        } label: {
            Label(
                profile.isFavorite ? "取消收藏" : "收藏账号",
                systemImage: profile.isFavorite ? "star.slash" : "star"
            )
        }
        Button {
            presentEditor(for: profile)
        } label: {
            Label("编辑资料", systemImage: "pencil")
        }
        Button {
            if let preview = profile.latestMessagePreview {
                UIPasteboard.general.string = preview
            }
        } label: {
            Label("复制最近消息", systemImage: "doc.on.doc")
        }
        .disabled(profile.latestMessagePreview == nil)
        Button {
            store.toggleMessagePreviewHidden(profile.id)
        } label: {
            Label(
                profile.isMessagePreviewHidden ? "在此账号显示消息预览" : "在此账号隐藏消息预览",
                systemImage: profile.isMessagePreviewHidden ? "eye" : "eye.slash"
            )
        }
        Button {
            store.duplicate(profile.id)
        } label: {
            Label("复制账号", systemImage: "plus.square.on.square")
        }
        Button(role: .destructive) {
            profileToClearSession = profile
        } label: {
            Label("清除会话", systemImage: "eraser")
        }
        Button(role: .destructive) {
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
                            areMessagePreviewsRevealed: areMessagePreviewsRevealed
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(profile.name)，\(selectedProfileIDs.contains(profile.id) ? "已选择" : "未选择")")
                .accessibilityAddTraits(selectedProfileIDs.contains(profile.id) ? .isSelected : [])
            } else {
                Button {
                    Haptics.accountOpened()
                    navigationPath.append(profile.id)
                } label: {
                    ProfileRowContent(
                        profile: profile,
                        isOpen: navigationPath.last == profile.id,
                        areMessagePreviewsRevealed: areMessagePreviewsRevealed
                    )
                }
                .buttonStyle(.plain)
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
        .confirmationDialog(
            "清除 \(profile.name) 的 Muse 会话？",
            isPresented: Binding(
                get: { profileToClearSession?.id == profile.id },
                set: { isPresented in
                    if !isPresented, profileToClearSession?.id == profile.id {
                        profileToClearSession = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("清除会话", role: .destructive) {
                clearSession(for: profile)
            }
            Button("取消", role: .cancel) {
                profileToClearSession = nil
            }
        } message: {
            Text("只会清除该账号保存的 Muse 网站数据，名称、备注、工作区和收藏状态都会保留。")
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
    }

    private func normalizeSelectedGroup() {
        guard !storedSelectedGroup.isEmpty, !groups.contains(storedSelectedGroup) else { return }
        storedSelectedGroup = ""
    }

    private func prepareBackupExport() {
        do {
            backupDocument = try ProfileBackupDocument(profiles: store.profiles)
            isExportingBackup = true
        } catch {
            presentBackupError(error)
        }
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
                let importedProfiles = try ProfileBackupDocument.decodeProfiles(from: data)
                store.appendImportedProfiles(importedProfiles)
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

    private var displayedMessagePreview: String {
        guard profile.latestMessagePreview != nil else { return "打开账号后同步最近消息" }
        if profile.isMessagePreviewHidden { return "最近消息已隐藏" }
        return areMessagePreviewsRevealed ? profile.latestMessagePreview ?? "" : "••••••••••••"
    }

    private var messagePreviewAccessibilityLabel: String {
        guard let preview = profile.latestMessagePreview else { return "打开账号后同步最近消息" }
        if profile.isMessagePreviewHidden { return "最近消息已隐藏" }
        return areMessagePreviewsRevealed ? "最近消息：\(preview)" : "最近消息已隐藏"
    }

    var body: some View {
        HStack(spacing: 12) {
            ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 44)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(profile.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if profile.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("已收藏")
                    }
                }

                if !profile.group.isEmpty {
                    Label(profile.group, systemImage: "folder")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }

                Text(profile.note.isEmpty ? "暂无备注" : profile.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Label(displayedMessagePreview, systemImage: profile.isMessagePreviewHidden ? "eye.slash" : "text.bubble")
                    .font(.caption)
                    .foregroundStyle(profile.latestMessagePreview == nil ? .tertiary : .secondary)
                    .lineLimit(2)
                    .accessibilityLabel(messagePreviewAccessibilityLabel)

                if let updatedAt = profile.latestMessagePreviewUpdatedAt {
                    Text("预览更新时间：\(updatedAt, style: .relative)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else if profile.latestMessagePreview != nil {
                    Text("预览更新时间未知")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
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

private enum ProfileSortOrder: String, CaseIterable, Identifiable {
    case name
    case workspace
    case recentlyOpened
    case manual

    var id: Self { self }

    var title: String {
        switch self {
        case .name:
            return "名称 A–Z"
        case .workspace:
            return "工作区 A–Z"
        case .recentlyOpened:
            return "最近打开"
        case .manual:
            return "手动排序"
        }
    }
}
