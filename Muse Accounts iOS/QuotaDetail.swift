import Foundation

/// 一个额度窗口从用量那一行里拆出来的内容，例如「周限额 · 已用 1% · 剩 99% · 12月23日重置」。
///
/// 用量只保存在账号那一行文字里（可能是页面抓到的，也可能是协议读到的），
/// 所以这里按「；」分窗口、按「，」分段，再把套餐、已用、剩余、重置挑出来。
/// 只读，不改动任何账号资料。
struct QuotaDetailWindow: Identifiable, Equatable {
    let id: Int
    /// 窗口或套餐的名字，例如「免费版」「周限额」「日限额」；读不出来时为空。
    let label: String?
    let plan: String?
    let usedPercent: Int?
    let remainingPercent: Int?
    let resetText: String?
    /// 这一段里没被认领的其他文字，原样保留，免得丢信息。
    let extra: [String]

    var isEmpty: Bool {
        label == nil && plan == nil && usedPercent == nil
            && remainingPercent == nil && resetText == nil && extra.isEmpty
    }
}

enum QuotaDetailParser {
    /// 把「免费版，周限额重置时间：12月23日，已使用 1%」这类一行文字拆成各窗口。
    static func windows(from text: String?) -> [QuotaDetailWindow] {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        let segments = raw
            .split(whereSeparator: { $0 == "；" || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let pieces = segments.isEmpty ? [raw] : segments

        var windows: [QuotaDetailWindow] = []
        for (index, piece) in pieces.enumerated() {
            windows.append(window(from: piece, index: index))
        }
        return windows.filter { !$0.isEmpty }
    }

    private static func window(from piece: String, index: Int) -> QuotaDetailWindow {
        let parts = piece
            .split(whereSeparator: { $0 == "，" || $0 == "," })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var label: String?
        var plan: String?
        var usedPercent: Int?
        var remainingPercent: Int?
        var resetText: String?
        var extra: [String] = []

        for part in parts {
            let parsedNumbers = numbers(in: part)
            let looksLikeReset = isReset(part)
            let looksLikePlan = isPlan(part)
            let looksLikeLabel = isWindowLabel(part)

            if let value = firstPercent(in: part), !looksLikeReset {
                let normalized = min(max(value, 0), 100)
                if isRemaining(part) {
                    if remainingPercent == nil { remainingPercent = normalized }
                } else if usedPercent == nil {
                    usedPercent = normalized
                } else if remainingPercent == nil {
                    remainingPercent = normalized
                }
                if looksLikeLabel, label == nil { label = part }
                continue
            }

            if looksLikeReset {
                if resetText == nil { resetText = part } else { extra.append(part) }
                if looksLikeLabel, label == nil { label = windowLabelWithoutReset(part) }
                continue
            }

            if looksLikePlan, plan == nil {
                plan = part
                continue
            }

            if looksLikeLabel, label == nil, parsedNumbers.isEmpty {
                label = part
                continue
            }

            extra.append(part)
        }

        return QuotaDetailWindow(
            id: index,
            label: label,
            plan: plan,
            usedPercent: usedPercent,
            remainingPercent: remainingPercent ?? usedPercent.map { max(0, 100 - $0) },
            resetText: resetText,
            extra: extra
        )
    }

    // MARK: 判断

    private static let planWords = ["免费", "订阅", "试用", "赠送", "会员", "专业", "基础", "标准", "高级", "团队", "企业", "套餐", "版"]
    private static let windowWords = ["限额", "额度", "配额", "用量", "窗口", "周期", "日限", "周限", "月限"]
    private static let resetWords = ["重置", "刷新", "恢复", "到期", "过期", "resets", "renew", "reset"]
    private static let remainingWords = ["剩余", "还剩", "剩", "remaining", "left"]

    private static func isReset(_ part: String) -> Bool {
        let lower = part.lowercased()
        return resetWords.contains { lower.contains($0.lowercased()) }
    }

    private static func isPlan(_ part: String) -> Bool {
        let lower = part.lowercased()
        return planWords.contains { lower.contains($0.lowercased()) }
    }

    private static func isWindowLabel(_ part: String) -> Bool {
        let lower = part.lowercased()
        return windowWords.contains { lower.contains($0.lowercased()) }
    }

    private static func isRemaining(_ part: String) -> Bool {
        let lower = part.lowercased()
        return remainingWords.contains { lower.contains($0.lowercased()) }
    }

    /// 「周限额重置时间：12月23日」这种一起写的，窗口名只取「重置」前面那一段。
    private static func windowLabelWithoutReset(_ part: String) -> String? {
        guard let range = part.range(of: "重置") ?? part.range(of: "刷新") else { return nil }
        let head = part[part.startIndex..<range.lowerBound]
            .trimmingCharacters(in: CharacterSet(charactersIn: " ：:，,的"))
        guard !head.isEmpty, head.count <= 12 else { return nil }
        return head
    }

    // MARK: 数字

    private static func numbers(in part: String) -> [Double] {
        var values: [Double] = []
        var token = ""
        for scalar in part.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) || scalar == "." {
                token.unicodeScalars.append(scalar)
            } else if !token.isEmpty {
                if let value = Double(token) { values.append(value) }
                token = ""
            }
        }
        if !token.isEmpty, let value = Double(token) { values.append(value) }
        return values
    }

    /// 带 % 的那个数字（已用或剩余就是它）；没有 % 的一律不算百分比。
    private static func firstPercent(in part: String) -> Int? {
        let scalars = Array(part.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if CharacterSet.decimalDigits.contains(scalar)
                || (scalar == "." && index + 1 < scalars.count
                    && CharacterSet.decimalDigits.contains(scalars[index + 1])) {
                var token = ""
                var cursor = index
                while cursor < scalars.count,
                      CharacterSet.decimalDigits.contains(scalars[cursor]) || scalars[cursor] == "." {
                    token.unicodeScalars.append(scalars[cursor])
                    cursor += 1
                }
                var lookahead = cursor
                while lookahead < scalars.count,
                      CharacterSet.whitespacesAndNewlines.contains(scalars[lookahead]) {
                    lookahead += 1
                }
                if lookahead < scalars.count, scalars[lookahead] == "%" || scalars[lookahead] == "％" {
                    if let value = Double(token) { return Int(value.rounded()) }
                }
                index = cursor
            } else {
                index += 1
            }
        }
        return nil
    }
}
