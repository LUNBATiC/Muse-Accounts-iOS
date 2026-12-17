import SwiftUI

struct ContentView: View {
    @StateObject private var store = ProfileStore()
    @State private var navigationPath: [UUID] = []
    @State private var searchText = ""
    @State private var selectedGroup: String?
    @State private var editorProfile: MuseProfile?
    @State private var isShowingEditor = false
    @State private var profileToDelete: MuseProfile?
    @State private var isShowingDeleteConfirmation = false

    private var groups: [String] {
        Array(Set(store.profiles.map(\.group).filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var visibleProfiles: [MuseProfile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.profiles
            .filter { profile in
                (selectedGroup == nil || profile.group == selectedGroup) &&
                    (query.isEmpty || profile.name.localizedCaseInsensitiveContains(query) ||
                     profile.note.localizedCaseInsensitiveContains(query) ||
                     profile.group.localizedCaseInsensitiveContains(query))
            }
            .sorted { first, second in
                if first.isFavorite != second.isFavorite {
                    return first.isFavorite
                }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if store.profiles.isEmpty {
                    emptyState
                } else {
                    profileList
                }
            }
            .navigationTitle("Muse 账号")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    workspaceFilter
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
            .searchable(text: $searchText, prompt: "搜索名称、备注或工作区")
            .navigationDestination(for: UUID.self) { profileID in
                if let profile = store.profile(with: profileID) {
                    MuseAccountView(profile: profile)
                        .onAppear { store.markOpened(profileID) }
                } else {
                    ContentUnavailableView("账号不存在", systemImage: "person.crop.circle.badge.questionmark")
                }
            }
            .onChange(of: groups) { _, currentGroups in
                if let selectedGroup, !currentGroups.contains(selectedGroup) {
                    self.selectedGroup = nil
                }
            }
        }
        .sheet(isPresented: $isShowingEditor) {
            ProfileEditorView(profile: editorProfile) { name, note, group in
                if let editorProfile {
                    store.update(editorProfile.id, name: name, note: note, group: group)
                } else {
                    store.add(name: name, note: note, group: group)
                }
            }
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
    }

    private var profileList: some View {
        List {
            if visibleProfiles.isEmpty {
                ContentUnavailableView(
                    "没有匹配的账号",
                    systemImage: "magnifyingglass",
                    description: Text("试试其他搜索词或工作区。")
                )
                .listRowSeparator(.hidden)
            } else {
                ForEach(visibleProfiles) { profile in
                    profileRow(profile)
                }
            }
        }
        .listStyle(.insetGrouped)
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
                selectedGroup = nil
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
                        selectedGroup = group
                    } label: {
                        if selectedGroup == group {
                            Label(group, systemImage: "checkmark")
                        } else {
                            Text(group)
                        }
                    }
                }
            }
        } label: {
            Label(selectedGroup ?? "工作区", systemImage: "folder")
        }
        .accessibilityLabel("按工作区筛选")
    }

    private func profileRow(_ profile: MuseProfile) -> some View {
        HStack(spacing: 8) {
            Button {
                navigationPath.append(profile.id)
            } label: {
                ProfileRowContent(profile: profile, isOpen: navigationPath.last == profile.id)
            }
            .buttonStyle(.plain)
            .accessibilityHint("在此账号独立的 Muse 会话中打开")

            Menu {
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
                Button(role: .destructive) {
                    profileToDelete = profile
                    isShowingDeleteConfirmation = true
                } label: {
                    Label("删除账号", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(profile.name) 的操作")
        }
        .padding(.vertical, 4)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
    }

    private func presentEditor(for profile: MuseProfile?) {
        editorProfile = profile
        isShowingEditor = true
    }
}

private struct ProfileRowContent: View {
    let profile: MuseProfile
    let isOpen: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 44, height: 44)
                Text(String(profile.name.prefix(1)).uppercased())
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .accessibilityHidden(true)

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

                Label(
                    isOpen ? "正在使用" : (profile.hasBeenOpened ? "已打开过" : "未打开"),
                    systemImage: isOpen ? "globe" : (profile.hasBeenOpened ? "checkmark.circle" : "circle")
                )
                .font(.caption2)
                .foregroundStyle(isOpen ? .green : .secondary)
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
