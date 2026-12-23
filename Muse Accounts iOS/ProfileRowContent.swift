import SwiftUI

/// The text column of an account's row in the list: name, subtitle, latest
/// message preview and one combined time line. The group is shown by its section
/// heading, so the card itself stays short.
struct ProfileRowContent: View {
    let profile: MuseProfile
    let isOpen: Bool
    let areMessagePreviewsRevealed: Bool
    let isPreviewExpanded: Bool
    let isNoteExpanded: Bool
    var isQuotaExpanded: Bool = false
    let hasVisitedPages: Bool
    var hasDirectChat: Bool = false
    var isCompact: Bool = false
    let onTogglePreviewExpansion: () -> Void
    let onToggleNoteExpansion: () -> Void
    var onToggleQuotaExpansion: () -> Void = {}
    @ObservedObject private var directRefresh = DirectRefreshCenter.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 56)
                .overlay(alignment: .topLeading) {
                    if profile.pinnedAt != nil {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(Circle().fill(Color.orange))
                            .offset(x: -3, y: -3)
                            .accessibilityHidden(true)
                    }
                }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(profile.name)
                        .font(.system(size: AppDesignTokens.cardTitleSize, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if profile.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("已收藏")
                    }
                    if profile.needsReLogin {
                        Image(systemName: "person.crop.circle.badge.exclamationmark")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("需重新登录")
                    }
                    if !profile.hasBeenOpened {
                        Text("未打开")
                            .font(.system(size: AppDesignTokens.captionSize, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityLabel("未打开")
                    }
                    if hasDirectChat {
                        Image(systemName: "bubble.left.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("有直连对话记录")
                    }
                    Spacer(minLength: 4)
                    if let percent = quotaPercent {
                        quotaRing(percent)
                    }
                }

                if let subtitleText {
                    Text(subtitleText)
                        .font(.system(size: AppDesignTokens.captionSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel(profile.note.isEmpty ? "网站：\(profile.siteHost)" : "备注：\(profile.note)")
                }

                if let loginHost = profile.loginPageHost {
                    Label(loginHost, systemImage: "key")
                        .font(.system(size: AppDesignTokens.captionSize))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityLabel("停在登录页：\(loginHost)")
                }

                if directRefresh.showsFailureMark(profile.id) {
                    Label("刷新失败", systemImage: "exclamationmark.triangle")
                        .font(.system(size: AppDesignTokens.captionSize))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .accessibilityLabel(refreshFailureLabel)
                }

                if let quotaText = profile.quotaText, !isCompact {
                    quotaBar(quotaText)
                    if isQuotaExpanded {
                        QuotaDetailView(profile: profile)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }

                if isOpen {
                    Label("正在使用", systemImage: "globe")
                        .font(.system(size: AppDesignTokens.captionSize))
                        .foregroundStyle(.green)
                }

                ProfilePreviewLine(
                    profile: profile,
                    areMessagePreviewsRevealed: areMessagePreviewsRevealed,
                    isExpanded: isPreviewExpanded,
                    onToggleExpansion: onTogglePreviewExpansion
                )

                if let time = timeLine {
                    Text(time)
                        .font(.system(size: AppDesignTokens.timestampSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel(time)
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

    // MARK: 副标题

    private var refreshFailureLabel: String {
        if let message = directRefresh.failureMessage(for: profile.id), !message.isEmpty {
            return "刷新失败：\(message)"
        }
        return "刷新失败"
    }

    /// 有备注显示备注，没有备注时显示域名（自定义网站才显示），都没有就不占这一行。
    private var subtitleText: String? {
        let trimmedNote = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isCompact, !trimmedNote.isEmpty {
            return trimmedNote
        }
        if !profile.isMuseSite && !profile.isHarkSite && !profile.isCueSite
            && !profile.isDotSite && !profile.isDoubaoSite {
            return profile.siteHost
        }
        return nil
    }

    // MARK: 用量

    /// Reads the percentage out of the quota line, e.g. 「已使用 42%」 -> 0.42.
    private var quotaPercent: Double? {
        profile.quotaPercent
    }

    /// 用量颜色：0% 绿色，过半转黄，75% 转橙，满额深红，中间平滑过渡。
    private static let quotaColorStops: [(position: Double, red: Double, green: Double, blue: Double)] = [
        (0.00, 0.20, 0.78, 0.35),
        (0.50, 0.98, 0.82, 0.20),
        (0.75, 0.97, 0.55, 0.16),
        (1.00, 0.78, 0.12, 0.12)
    ]

    private func quotaColor(_ percent: Double) -> Color {
        let value = min(max(percent, 0), 1)
        let stops = Self.quotaColorStops
        for index in 0..<(stops.count - 1) {
            let start = stops[index]
            let end = stops[index + 1]
            if value <= end.position {
                let span = max(end.position - start.position, 0.001)
                let progress = (value - start.position) / span
                return Color(
                    red: start.red + (end.red - start.red) * progress,
                    green: start.green + (end.green - start.green) * progress,
                    blue: start.blue + (end.blue - start.blue) * progress
                )
            }
        }
        return Color(red: 0.78, green: 0.12, blue: 0.12)
    }

    private func quotaRing(_ percent: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.16), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0.02, percent))
                .stroke(quotaColor(percent), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 20, height: 20)
        .accessibilityLabel("用量 \(Int(percent * 100))%")
    }

    private func quotaBar(_ text: String) -> some View {
        let percent = quotaPercent ?? 0
        return VStack(alignment: .leading, spacing: 3) {
            Capsule()
                .fill(Color.white.opacity(0.12))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(quotaColor(percent))
                        .scaleEffect(
                            x: max(0.02, min(max(percent, 0), 1)),
                            anchor: .leading
                        )
                }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(text)
                    .font(.system(size: AppDesignTokens.timestampSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .accessibilityLabel("额度：\(text)")
                if let updated = quotaUpdatedTime {
                    Text("更新 \(updated)")
                        .font(.system(size: AppDesignTokens.timestampSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("用量更新：\(updated)")
                }
                Image(systemName: isQuotaExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { toggleQuotaExpansion() }
        .onLongPressGesture(minimumDuration: 0.35) { toggleQuotaExpansion() }
        .accessibilityElement(children: .combine)
        .accessibilityHint(isQuotaExpanded ? "收起用量详情" : "展开用量详情")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggleQuotaExpansion() }
    }

    private func toggleQuotaExpansion() {
        Haptics.buttonTap()
        withAnimation(.easeInOut(duration: 0.18)) {
            onToggleQuotaExpansion()
        }
    }

    /// 用量行旁的更新时间，只在同时有用量文字和更新时间时显示。
    private var quotaUpdatedTime: String? {
        guard let text = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              let updatedAt = profile.quotaUpdatedAt else { return nil }
        return AppTimeFormat.relativeShort.localizedString(for: updatedAt, relativeTo: Date())
    }

    // MARK: 时间行

    private var lastOpenedText: String? {
        guard let lastOpenedAt = profile.lastOpenedAt else { return nil }
        let calendar = Calendar.current
        let time = AppTimeFormat.clock.string(from: lastOpenedAt)
        if calendar.isDateInToday(lastOpenedAt) {
            return "\(time) 打开"
        }
        if calendar.isDateInYesterday(lastOpenedAt) {
            return "昨天 \(time) 打开"
        }
        return "\(AppTimeFormat.monthDayClock.string(from: lastOpenedAt)) 打开"
    }

    private var previewTimeText: String? {
        guard profile.latestMessagePreview != nil,
              let updatedAt = profile.latestMessagePreviewUpdatedAt else { return nil }
        return "预览 " + AppTimeFormat.relativeShort.localizedString(for: updatedAt, relativeTo: Date())
    }

    private var timeLine: String? {
        let opened = lastOpenedText
        let preview = previewTimeText
        guard preview != nil || opened != nil else {
            return profile.latestMessagePreview != nil ? "预览更新时间未知" : nil
        }
        return [opened, preview].compactMap { $0 }.joined(separator: " · ")
    }
}
