import SwiftUI

/// The text column of an account's row in the list: name, group, site, note,
/// latest-message preview and last-opened time.
struct ProfileRowContent: View {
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

                if let quotaText = profile.quotaText {
                    Label(quotaText, systemImage: "gauge.with.dots.needle.33percent")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel("额度：\(quotaText)")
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
