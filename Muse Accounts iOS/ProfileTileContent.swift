import SwiftUI

/// One account's tile in the two-column grid: the large avatar with its
/// favorite star, in-use dot and note / visited-pages / re-login markers, the
/// name, note line, site and latest-message preview, plus the tile's own pin
/// and edit-note buttons and long-press actions menu.
struct ProfileTileContent<MenuContent: View>: View {
    let profile: MuseProfile
    let isSelectingProfiles: Bool
    let isSelected: Bool
    let isInUse: Bool
    let areMessagePreviewsRevealed: Bool
    let isNoteExpanded: Bool
    let isPreviewExpanded: Bool
    var isQuotaExpanded: Bool = false
    let hasVisitedPages: Bool
    var hasDirectChat: Bool = false
    let hasNote: Bool
    var onToggleQuotaExpansion: () -> Void = {}
    let onTap: () -> Void
    let onToggleFavorite: () -> Void
    let onTogglePin: () -> Void
    let onEditNote: () -> Void
    let onToggleNoteExpansion: () -> Void
    let onTogglePreviewExpansion: () -> Void
    let menuContent: () -> MenuContent
    @ObservedObject private var directRefresh = DirectRefreshCenter.shared

    init(
        profile: MuseProfile,
        isSelectingProfiles: Bool,
        isSelected: Bool,
        isInUse: Bool,
        areMessagePreviewsRevealed: Bool,
        isNoteExpanded: Bool,
        isPreviewExpanded: Bool,
        hasVisitedPages: Bool,
        hasDirectChat: Bool = false,
        hasNote: Bool,
        onTap: @escaping () -> Void,
        onToggleFavorite: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onEditNote: @escaping () -> Void,
        onToggleNoteExpansion: @escaping () -> Void,
        onTogglePreviewExpansion: @escaping () -> Void,
        isQuotaExpanded: Bool = false,
        onToggleQuotaExpansion: @escaping () -> Void = {},
        @ViewBuilder menuContent: @escaping () -> MenuContent
    ) {
        self.profile = profile
        self.isSelectingProfiles = isSelectingProfiles
        self.isSelected = isSelected
        self.isInUse = isInUse
        self.areMessagePreviewsRevealed = areMessagePreviewsRevealed
        self.isNoteExpanded = isNoteExpanded
        self.isPreviewExpanded = isPreviewExpanded
        self.isQuotaExpanded = isQuotaExpanded
        self.hasVisitedPages = hasVisitedPages
        self.hasDirectChat = hasDirectChat
        self.hasNote = hasNote
        self.onTap = onTap
        self.onToggleFavorite = onToggleFavorite
        self.onTogglePin = onTogglePin
        self.onEditNote = onEditNote
        self.onToggleNoteExpansion = onToggleNoteExpansion
        self.onTogglePreviewExpansion = onTogglePreviewExpansion
        self.onToggleQuotaExpansion = onToggleQuotaExpansion
        self.menuContent = menuContent
    }

    private var refreshFailureLabel: String {
        if let message = directRefresh.failureMessage(for: profile.id), !message.isEmpty {
            return "刷新失败：\(message)"
        }
        return "刷新失败"
    }

    private func toggleQuotaExpansion() {
        Haptics.buttonTap()
        withAnimation(.easeInOut(duration: 0.18)) {
            onToggleQuotaExpansion()
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Button(action: onTap) {
                VStack(spacing: 10) {
                    ZStack(alignment: .topTrailing) {
                        ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 96)
                        if !isSelectingProfiles {
                            Button(action: onToggleFavorite) {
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
                        if isInUse {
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
                        } else if hasVisitedPages {
                            Image(systemName: "clock")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(4)
                                .floatingCircle()
                                .accessibilityLabel("有最近访问页面")
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if !isSelectingProfiles, hasNote || hasDirectChat {
                            HStack(spacing: 4) {
                                if hasNote {
                                    Image(systemName: "note.text")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(4)
                                        .floatingCircle()
                                        .accessibilityLabel("有备注")
                                }
                                if hasDirectChat {
                                    Image(systemName: "bubble.left.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(4)
                                        .floatingCircle()
                                        .accessibilityLabel("有直连对话记录")
                                }
                            }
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

                    if !profile.hasBeenOpened {
                        Text("未打开")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                            .accessibilityLabel("未打开")
                    }

                    ProfileTileNoteLine(
                        profile: profile,
                        isExpanded: isNoteExpanded,
                        onToggleExpansion: onToggleNoteExpansion,
                        alignment: .center
                    )

                    if let loginHost = profile.loginPageHost {
                        Label(loginHost, systemImage: "key")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.center)
                            .accessibilityLabel("停在登录页：\(loginHost)")
                    }

                    if directRefresh.showsFailureMark(profile.id) {
                        Label("刷新失败", systemImage: "exclamationmark.triangle")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .multilineTextAlignment(.center)
                            .accessibilityLabel(refreshFailureLabel)
                    }

                    if !profile.isMuseSite && !profile.isHarkSite && !profile.isCueSite
                        && !profile.isDotSite && !profile.isDoubaoSite {
                        Label(profile.siteHost, systemImage: "globe")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityLabel("网站：\(profile.siteHost)")
                    }

                    if let quotaText = profile.quotaText {
                        VStack(spacing: 4) {
                            HStack(spacing: 4) {
                                Label(quotaText, systemImage: "gauge.with.dots.needle.33percent")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .accessibilityLabel("额度：\(quotaText)")
                                if let updatedAt = profile.quotaUpdatedAt,
                                   !quotaText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text("更新 \(updatedAt, style: .relative)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                Image(systemName: isQuotaExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { toggleQuotaExpansion() }
                            .onLongPressGesture(minimumDuration: 0.35) { toggleQuotaExpansion() }
                            .accessibilityElement(children: .combine)
                            .accessibilityHint(isQuotaExpanded ? "收起用量详情" : "展开用量详情")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { toggleQuotaExpansion() }

                            if isQuotaExpanded {
                                QuotaDetailView(profile: profile)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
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
                Button(action: onTogglePin) {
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
                    Button(action: onEditNote) {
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
                menuContent()
            }
        }
    }
}
