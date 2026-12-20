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

    @State private var searchText = ""
    @State private var showsUnreadOnly = false
    @AppStorage("muse-accounts:ios:inbox-seen:v1") private var inboxSeenTimestamp = 0.0

    private func isUnread(_ entry: (profile: MuseProfile, text: String, updatedAt: Date?)) -> Bool {
        guard let updatedAt = entry.updatedAt else { return false }
        return updatedAt > Date(timeIntervalSince1970: inboxSeenTimestamp)
    }

    private var unreadCount: Int {
        entries.filter { isUnread($0) }.count
    }

    private var entries: [(profile: MuseProfile, text: String, updatedAt: Date?)] {
        profiles
            .compactMap { profile -> (MuseProfile, String, Date?)? in
                guard let preview = profile.latestMessagePreview else { return nil }
                guard !profile.isMessagePreviewHidden else { return nil }
                return (profile, preview, profile.latestMessagePreviewUpdatedAt)
            }
            .sorted { first, second in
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

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("还没有消息", systemImage: "text.bubble")
                    } description: {
                        Text("打开账号收到消息后，这里会按时间列出每个账号的最新一条。")
                    } actions: {
                        if !isEmbedded {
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
                            .tint(Color.accentColor)
                        }
                        Section {
                            ForEach(visibleEntries, id: \.profile.id) { entry in
                                Button {
                                    onOpenAccount(entry.profile.id)
                                    if !isEmbedded {
                                        dismiss()
                                    }
                                } label: {
                                    row(entry)
                                }
                                .buttonStyle(.plain)
                            }
                        } footer: {
                            Text(areMessagePreviewsRevealed
                                ? "只显示已缓存的消息预览，不会主动刷新其他账号。"
                                : "消息预览当前是隐藏的，可在账号列表选项中打开显示。")
                        }
                    }
                    .searchable(text: $searchText, prompt: "搜索账号或消息")
                    .contentMargins(.bottom, 96, for: .scrollContent)
                }
            }
            .navigationTitle("消息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("\(visibleEntries.count) 个账号")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !isEmbedded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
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
                    Text(entry.profile.name)
                        .font(.subheadline.weight(unread ? .bold : .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !entry.profile.group.isEmpty {
                        Text(entry.profile.group)
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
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
        .accessibilityLabel(unread ? "未读，\(entry.profile.name)" : entry.profile.name)
    }
}
