import SwiftUI

/// 账号卡片上用量的展开详情：套餐、已用、剩余、重置日期与上次更新时间，
/// 有多个额度窗口时分开列。只读，不改动用量记录、账号资料或会话。
struct QuotaDetailView: View {
    let profile: MuseProfile

    private var windows: [QuotaDetailWindow] {
        QuotaDetailParser.windows(from: profile.quotaText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if windows.isEmpty {
                Text("这一行用量读不出明细，只保留原来的文字。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(windows) { window in
                    windowBlock(window)
                }
            }

            if let updatedAt = profile.quotaUpdatedAt {
                Text("上次更新 \(AppTimeFormat.monthDayClock.string(from: updatedAt))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("上次更新 \(AppTimeFormat.monthDayClock.string(from: updatedAt))")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private func windowBlock(_ window: QuotaDetailWindow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title = title(for: window) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let used = window.usedPercent {
                Text("已用 \(used)%")
                    .font(.caption2)
                    .foregroundStyle(.primary)
            }
            if let remaining = window.remainingPercent {
                Text("剩余 \(remaining)%")
                    .font(.caption2)
                    .foregroundStyle(.primary)
            }
            if let reset = window.resetText {
                Text(reset.contains("重置") || reset.contains("刷新") ? reset : "重置：\(reset)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            ForEach(Array(window.extra.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
    }

    /// 窗口名优先用窗口自己的名字（周限额、日限额），否则用套餐名（免费版）。
    private func title(for window: QuotaDetailWindow) -> String? {
        let label = window.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plan = window.plan?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !label.isEmpty, !plan.isEmpty, label != plan {
            return "\(label) · \(plan)"
        }
        if !label.isEmpty { return label }
        if !plan.isEmpty { return plan }
        return nil
    }

    private var accessibilityText: String {
        var lines: [String] = []
        for window in windows {
            var parts: [String] = []
            if let title = title(for: window) { parts.append(title) }
            if let used = window.usedPercent { parts.append("已用 \(used)%") }
            if let remaining = window.remainingPercent { parts.append("剩余 \(remaining)%") }
            if let reset = window.resetText { parts.append(reset) }
            lines.append(parts.joined(separator: "，"))
        }
        return lines.isEmpty ? "用量明细" : lines.joined(separator: "；")
    }
}
