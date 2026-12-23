import SwiftUI

/// Every account that holds a cached message, newest first — the one screen that says
/// which account has something new. It reads only what the app already captured, and
/// obeys the same masking and expiring rules as the cards.
struct MessageInboxView: View {
    @Environment(\.dismiss) private var dismiss

    let profiles: [MuseProfile]
    let areMessagePreviewsRevealed: Bool
    var isEmbedded = false
    let onOpenAccount: (UUID) -> Void
    /// 消息页自己打开账号时调用：记下已读并更新最近访问。
    var onOpenInPlace: (UUID) -> Void = { _ in }
    /// 不打开网页，直接进入这个账号的直连对话。
    var onOpenDirectChat: (UUID) -> Void = { _ in }
    /// 是否正停在某个账号的 Muse 页面里，外壳据此收起底部导航。
    var isShowingAccount: Binding<Bool> = .constant(false)
    /// 打开账号时留在消息页里，不跳回账号列表。
    var opensInPlace = false

    @State private var searchText = ""
    @State private var showsUnreadOnly = false
    @AppStorage("muse-accounts:ios:inbox-seen:v1") private var inboxSeenTimestamp = 0.0
    @AppStorage("muse-accounts:ios:inbox-groups:v1") private var storedInboxGroups = "[]"
    @AppStorage(WorkspaceOrdering.storageKey) private var storedGroupOrder = "[]"
    /// 置顶的账号只记在这台手机上，按账号 uuid 保存。
    @AppStorage("muse-accounts:ios:inbox-pinned-profiles:v1") private var storedPinnedProfiles = "[]"
    /// 单个账号标为已读的时间只记在这台手机上，按账号 uuid 保存。
    @AppStorage("muse-accounts:ios:inbox-read-profiles:v1") private var storedReadProfiles = "{}"

    /// 允许进入消息列表的编组；空集合表示全部编组都进来。
    private var inboxGroups: Set<String> {
        Set(WorkspaceOrdering.decode(storedInboxGroups))
    }

    private var pinnedProfileIDs: Set<String> {
        Set(WorkspaceOrdering.decode(storedPinnedProfiles))
    }

    private func isPinned(_ profile: MuseProfile) -> Bool {
        pinnedProfileIDs.contains(profile.id.uuidString)
    }

    private func togglePin(_ id: UUID) {
        var pinned = pinnedProfileIDs
        let key = id.uuidString
        if pinned.contains(key) {
            pinned.remove(key)
        } else {
            pinned.insert(key)
        }
        storedPinnedProfiles = WorkspaceOrdering.encode(pinned.sorted()) ?? "[]"
    }

    private var groups: [String] {
        WorkspaceOrdering.names(from: profiles, storedOrder: storedGroupOrder)
    }

    private func isUnread(_ entry: (profile: MuseProfile, text: String, updatedAt: Date?)) -> Bool {
        guard let updatedAt = entry.updatedAt else { return false }
        let readAt = max(inboxSeenTimestamp, readProfileTimestamps[entry.profile.id.uuidString] ?? 0)
        return updatedAt > Date(timeIntervalSince1970: readAt)
    }

    /// 每个账号自己标为已读的时间，按账号 uuid 保存。
    private var readProfileTimestamps: [String: Double] {
        guard let data = storedReadProfiles.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Double].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func markRead(_ profileID: UUID) {
        var timestamps = readProfileTimestamps
        timestamps[profileID.uuidString] = Date().timeIntervalSince1970
        guard let data = try? JSONEncoder().encode(timestamps),
              let text = String(data: data, encoding: .utf8) else { return }
        storedReadProfiles = text
    }

    private var unreadCount: Int {
        entries.filter { isUnread($0) }.count
    }

    private var entries: [(profile: MuseProfile, text: String, updatedAt: Date?)] {
        let allowed = inboxGroups
        return profiles
            .compactMap { profile -> (MuseProfile, String, Date?)? in
                guard let preview = profile.latestMessagePreview else { return nil }
                guard !profile.isMessagePreviewHidden else { return nil }
                guard allowed.isEmpty || allowed.contains(profile.group) else { return nil }
                return (profile, preview, profile.latestMessagePreviewUpdatedAt)
            }
            .sorted { first, second in
                let firstPinned = isPinned(first.0)
                let secondPinned = isPinned(second.0)
                if firstPinned != secondPinned { return firstPinned }
                let firstDate = first.2 ?? .distantPast
                let secondDate = second.2 ?? .distantPast
                if firstDate != secondDate { return firstDate > secondDate }
                return first.0.name.localizedStandardCompare(second.0.name) == .orderedAscending
            }
    }

    private var visibleEntries: [(profile: MuseProfile, text: String, updatedAt: Date?)] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            guard !showsUnreadOnly || isUnread(entry) else { return false }
            guard !query.isEmpty else { return true }
            return entry.profile.name.localizedCaseInsensitiveContains(query)
                || entry.profile.group.localizedCaseInsensitiveContains(query)
                || entry.text.localizedCaseInsensitiveContains(query)
        }
    }

    private var inboxGroupsLabel: String {
        let count = inboxGroups.count
        return count == 0 ? "全部编组" : "已选 \(count) 个"
    }

    private func toggleInboxGroup(_ group: String) {
        var selected = inboxGroups
        if selected.contains(group) {
            selected.remove(group)
        } else {
            selected.insert(group)
        }
        storedInboxGroups = WorkspaceOrdering.encode(groups.filter { selected.contains($0) }) ?? "[]"
    }

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("还没有消息", systemImage: "text.bubble")
                    } description: {
                        Text(inboxGroups.isEmpty
                            ? "打开账号收到消息后，这里会按时间列出每个账号的最新一条。"
                            : "已选编组里还没有缓存到消息，可以调宽编组范围。")
                    } actions: {
                        if !inboxGroups.isEmpty {
                            Button("查看全部编组") { storedInboxGroups = "[]" }
                                .buttonStyle(.bordered)
                        } else if !isEmbedded || opensInPlace {
                            Button("完成") { dismiss() }
                                .buttonStyle(.bordered)
                        }
                    }
                } else if visibleEntries.isEmpty {
                    ContentUnavailableView {
                        Label("没有匹配的消息", systemImage: "magnifyingglass")
                    } description: {
                        Text(showsUnreadOnly ? "没有未读消息，关闭「只看未读」可看全部。" : "换一个词试试。")
                    } actions: {
                        if showsUnreadOnly {
                            Button("查看全部消息") { showsUnreadOnly = false }
                                .buttonStyle(.bordered)
                        }
                    }
                } else {
                    List {
                        Section {
                            Toggle(isOn: $showsUnreadOnly) {
                                Label("只看未读（\(unreadCount)）", systemImage: "circle.badge.exclamationmark")
                            }
                            .tint(AppTint.activeColor)
                            .glassPanelRow()

                            Menu {
                                Button {
                                    storedInboxGroups = "[]"
                                } label: {
                                    Label("全部编组", systemImage: inboxGroups.isEmpty ? "checkmark" : "folder")
                                }
                                if !groups.isEmpty {
                                    Divider()
                                    ForEach(groups, id: \.self) { group in
                                        Button {
                                            toggleInboxGroup(group)
                                        } label: {
                                            Label(
                                                "\(group)（\(workspaceCount(group))）",
                                                systemImage: inboxGroups.contains(group) ? "checkmark" : "folder"
                                            )
                                        }
                                    }
                                }
                            } label: {
                                HStack {
                                    Label("进入消息的编组", systemImage: "folder.badge.gearshape")
                                    Spacer(minLength: 8)
                                    Text(inboxGroupsLabel)
                                        .foregroundStyle(.secondary)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .glassPanelRow()
                        }
                        Section {
                            ForEach(visibleEntries, id: \.profile.id) { entry in
                                Button {
                                    Haptics.buttonTap()
                                    onOpenDirectChat(entry.profile.id)
                                } label: {
                                    HStack(alignment: .center, spacing: 8) {
                                        row(entry)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "bubble.left.and.bubble.right")
                                            .font(.body)
                                            .foregroundStyle(AppTint.activeColor)
                                            .frame(width: 34, height: 44)
                                            .accessibilityHidden(true)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .glassPanelRow()
                                .contentShape(Rectangle())
                                .accessibilityHint("打开直连对话")
                                .swipeActions(edge: .leading) {
                                    let pinned = isPinned(entry.profile)
                                    Button {
                                        togglePin(entry.profile.id)
                                    } label: {
                                        Label(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin")
                                    }
                                    .tint(.orange)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    let unread = isUnread(entry)
                                    Button {
                                        guard unread else { return }
                                        Haptics.buttonTap()
                                        markRead(entry.profile.id)
                                    } label: {
                                        Label("标为已读", systemImage: "envelope.open")
                                    }
                                    .tint(AppTint.activeColor)
                                    .disabled(!unread)
                                }
                            }
                        } footer: {
                            Text(areMessagePreviewsRevealed
                                ? "只显示已缓存的消息预览，不会主动刷新其他账号。"
                                : "消息预览当前是隐藏的，可在账号列表选项中打开显示。")
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(AppPageBackdrop())
                    .searchable(
                        text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索账号或消息"
                    )
                    .contentMargins(.bottom, 96, for: .scrollContent)
                }
            }
            .navigationTitle("信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("\(visibleEntries.count) 个账号")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !isEmbedded || opensInPlace {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
    }

    private func workspaceCount(_ group: String) -> Int {
        profiles.filter { $0.group == group }.count
    }

    private func row(_ entry: (profile: MuseProfile, text: String, updatedAt: Date?)) -> some View {
        let unread = isUnread(entry)
        return HStack(alignment: .top, spacing: 12) {
            ProfileAvatarView(name: entry.profile.name, imageData: entry.profile.avatarData, size: 42)
                .overlay(alignment: .topTrailing) {
                    if unread {
                        Circle()
                            .fill(.red)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                            .offset(x: 2, y: -2)
                            .accessibilityHidden(true)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isPinned(entry.profile) {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    Text(entry.profile.name)
                        .font(.subheadline.weight(unread ? .bold : .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !entry.profile.group.isEmpty {
                        Text(entry.profile.group)
                            .font(.caption2)
                            .foregroundStyle(AppTint.activeColor)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if let updatedAt = entry.updatedAt {
                        Text(updatedAt, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(areMessagePreviewsRevealed ? entry.text : "消息预览已隐藏")
                    .font(.footnote)
                    .foregroundStyle(areMessagePreviewsRevealed ? Color.primary.opacity(0.86) : Color.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel((isPinned(entry.profile) ? "已置顶，" : "") + (unread ? "未读，\(entry.profile.name)" : entry.profile.name))
    }
}
