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
    let hasVisitedPages: Bool
    var isCompact: Bool = false
    let onTogglePreviewExpansion: () -> Void
    let onToggleNoteExpansion: () -> Void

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

                if let quotaText = profile.quotaText, !isCompact {
                    quotaBar(quotaText)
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

                if let timeLine {
                    Text(timeLine)
                        .font(.system(size: AppDesignTokens.timestampSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel(timeAccessibilityLabel)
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

    /// 有备注显示备注，没有备注时显示域名（自定义网站才显示），都没有就不占这一行。
    private var subtitleText: String? {
        let trimmedNote = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isCompact, !trimmedNote.isEmpty {
            return trimmedNote
        }
        if !profile.isMuseSite {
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
    private func quotaColor(_ percent: Double) -> Color {
        let value = min(max(percent, 0), 1)
        let stops: [(position: Double, red: Double, green: Double, blue: Double)] = [
            (0.00, 0.20, 0.78, 0.35),
            (0.50, 0.98, 0.82, 0.20),
            (0.75, 0.97, 0.55, 0.16),
            (1.00, 0.78, 0.12, 0.12)
        ]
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
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(quotaColor(percent))
                        .frame(width: max(6, geometry.size.width * percent))
                }
            }
            .frame(height: 4)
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
            }
        }
    }

    /// 用量行旁的更新时间，只在同时有用量文字和更新时间时显示。
    private var quotaUpdatedTime: String? {
        guard let text = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              let updatedAt = profile.quotaUpdatedAt else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: updatedAt, relativeTo: Date())
    }

    // MARK: 时间行

    private var lastOpenedText: String? {
        guard let lastOpenedAt = profile.lastOpenedAt else { return nil }
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: lastOpenedAt)
        if calendar.isDateInToday(lastOpenedAt) {
            return "\(time) 打开"
        }
        if calendar.isDateInYesterday(lastOpenedAt) {
            return "昨天 \(time) 打开"
        }
        formatter.dateFormat = "M月d日 HH:mm"
        return "\(formatter.string(from: lastOpenedAt)) 打开"
    }

    private var previewTimeText: String? {
        guard profile.latestMessagePreview != nil,
              let updatedAt = profile.latestMessagePreviewUpdatedAt else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "预览 " + formatter.localizedString(for: updatedAt, relativeTo: Date())
    }

    private var timeLine: String? {
        let opened = lastOpenedText
        let preview = previewTimeText
        guard preview != nil || opened != nil else {
            return profile.latestMessagePreview != nil ? "预览更新时间未知" : nil
        }
        return [opened, preview].compactMap { $0 }.joined(separator: " · ")
    }

    private var timeAccessibilityLabel: String {
        timeLine ?? ""
    }
}
