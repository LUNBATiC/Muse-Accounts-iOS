import SwiftUI

/// The latest-message line shown on an account card, shared by the list and the
/// grid. A truncated preview can be tapped to expand in place and tapped again to
/// collapse; masked and hidden previews never expose their text.
struct ProfilePreviewLine: View {
    let profile: MuseProfile
    let areMessagePreviewsRevealed: Bool
    let isExpanded: Bool
    let onToggleExpansion: () -> Void

    private var canExpand: Bool {
        guard let preview = profile.latestMessagePreview else { return false }
        guard !profile.isMessagePreviewHidden, areMessagePreviewsRevealed else { return false }
        return preview.count > MessagePreviewLength.current.rawValue
    }

    private var displayedText: String {
        guard let preview = profile.latestMessagePreview else { return "打开账号后同步最近消息" }
        if profile.isMessagePreviewHidden { return "最近消息已隐藏" }
        guard areMessagePreviewsRevealed else { return "••••••••••••" }
        return isExpanded ? preview : String(preview.prefix(MessagePreviewLength.current.rawValue))
    }

    /// 预览文字只做显示清洗：合并多余空格、去掉网页导航词与 Markdown 残留符号。
    /// 结果走小缓存，滚动时不会对同一张卡片反复清洗。
    private var cleanedText: String {
        AppTextCache.cleanedPreview(displayedText)
    }

    private var accessibilityText: String {
        guard let preview = profile.latestMessagePreview else { return "打开账号后同步最近消息" }
        if profile.isMessagePreviewHidden { return "最近消息已隐藏" }
        return areMessagePreviewsRevealed ? "最近消息：\(preview)" : "最近消息已隐藏"
    }

    var body: some View {
        if canExpand {
            line
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggleExpansion)
        } else {
            line
        }
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: profile.isMessagePreviewHidden ? "eye.slash" : "text.bubble")
                .font(.caption)
            Text(cleanedText)
                .font(.system(size: AppDesignTokens.previewSize))
                .lineLimit(isExpanded ? nil : 2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if canExpand {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
        }
        .foregroundStyle(
            profile.latestMessagePreview == nil
                ? Color.primary.opacity(0.52)
                : Color.primary.opacity(0.86)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}
