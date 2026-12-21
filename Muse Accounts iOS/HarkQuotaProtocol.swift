import Foundation

/// 直接从账号自己的网页数据存储取 Hark 的 Cookie，向 Hark 的会话与账单接口询问
/// 每日／每月额度、重置时间与套餐。不打开网页，也不改动账号资料。
@MainActor
enum HarkQuotaProtocol {
    /// 不打开网页试读一次 Hark 额度；只有真正读到内容时才返回 .success。
    static func fetch(profileID: UUID) async -> MuseQuotaOutcome {
        let cookieHeader = await HarkHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.isEmpty else { return .needsAuth }

        do {
            let (data, http) = try await HarkHTTP.send(
                profileID: profileID,
                method: "GET",
                path: "/auth/get-session",
                cookieHeader: cookieHeader,
                timeout: 15
            )
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth
            }
            guard (200..<300).contains(http.statusCode) else { return .fallback }
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.isEmpty || text == "null" { return .needsAuth }
            guard let session = HarkJSON.object(from: data) as? [String: Any],
                  session["user"] != nil || session["session"] != nil else {
                return .needsAuth
            }
        } catch {
            return .fallback
        }

        do {
            let (data, http) = try await HarkHTTP.send(
                profileID: profileID,
                method: "GET",
                path: "/billing/summary",
                cookieHeader: cookieHeader,
                timeout: 15
            )
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth
            }
            guard (200..<300).contains(http.statusCode) else { return .fallback }
            guard let object = HarkJSON.object(from: data),
                  let text = parseBillingSummary(object) else {
                return .fallback
            }
            return .success(MuseQuotaInfo(text: text))
        } catch {
            return .fallback
        }
    }

    // MARK: - 读取账单摘要

    private static func parseBillingSummary(_ value: Any) -> String? {
        guard let node = value as? [String: Any] else { return nil }
        if let meters = metersNode(in: node), let text = parseMeters(meters, node: node) {
            return text
        }
        return parseUsageFallback(node)
    }

    private static func metersNode(in node: [String: Any]) -> [String: Any]? {
        if let meters = node["meters"] as? [String: Any] {
            if let tokens = meters["harkTokens"] as? [String: Any] {
                return tokens
            }
            return meters
        }
        if let tokens = node["harkTokens"] as? [String: Any] {
            return tokens
        }
        if node["dailyLimit"] != nil || node["poolLimit"] != nil {
            return node
        }
        return nil
    }

    private static func parseMeters(
        _ meters: [String: Any],
        node: [String: Any]
    ) -> String? {
        let dailyLimit = HarkJSON.number(meters["dailyLimit"]).flatMap { value in
            value.isFinite && value > 0 ? value : nil
        }
        let dailyUsed = HarkJSON.number(meters["dailyUsed"])
        let poolLimit = HarkJSON.number(meters["poolLimit"]).flatMap { value in
            value.isFinite && value > 0 ? value : nil
        }
        let poolUsed = HarkJSON.number(meters["poolUsed"])

        let dailyPercent = dailyLimit.flatMap { limit in
            dailyUsed.flatMap { percent(used: $0, limit: limit) }
        }
        let monthlyPercent = poolLimit.flatMap { limit in
            poolUsed.flatMap { percent(used: $0, limit: limit) }
        }
        guard dailyPercent != nil || monthlyPercent != nil else { return nil }

        let plan = shortPlanName(planName(from: node))
        if let daily = dailyPercent {
            let planLabel = plan.isEmpty ? "每日上限" : "\(plan) · 每日"
            var parts = [planLabel, "已使用 \(daily)%"]
            if let reset = formatReset(iso: HarkJSON.string(meters["dailyResetsAt"])) {
                parts.append(reset)
            }
            if let monthly = monthlyPercent {
                parts.append("每月上限")
                parts.append("已使用 \(monthly)%")
                if let reset = formatReset(iso: HarkJSON.string(meters["poolResetsAt"])) {
                    parts.append(reset)
                }
            }
            return joined(parts)
        }
        if let monthly = monthlyPercent {
            let planLabel = plan.isEmpty ? "每月上限" : "\(plan) · 每月"
            var parts = [planLabel, "已使用 \(monthly)%"]
            if let reset = formatReset(iso: HarkJSON.string(meters["poolResetsAt"])) {
                parts.append(reset)
            }
            return joined(parts)
        }
        return nil
    }

    private static func parseUsageFallback(_ node: [String: Any]) -> String? {
        let usage = (node["usage"] as? [String: Any])
            ?? (node["billing"] as? [String: Any])
            ?? (node["credits"] as? [String: Any])
            ?? (node["subscription"] as? [String: Any])
            ?? node

        let remaining = firstNumber(
            in: usage,
            keys: [
                "remaining", "remaining_credits", "remainingCredits",
                "credits_remaining", "creditsRemaining", "balance",
                "creditBalance", "left"
            ]
        )
        let total = firstNumber(
            in: usage,
            keys: ["total", "limit", "total_credits", "totalCredits", "max", "allowance"]
        )
        let used = firstNumber(
            in: usage,
            keys: ["used", "used_credits", "usedCredits", "consumed"]
        )
        guard remaining != nil || used != nil else { return nil }

        let rawPlan = HarkJSON.string(usage["plan_name"])
            ?? HarkJSON.string(usage["planName"])
            ?? HarkJSON.string(usage["plan"])
            ?? HarkJSON.string(node["plan_name"])
            ?? HarkJSON.string(node["planName"])
            ?? HarkJSON.string(node["plan"])
            ?? HarkJSON.string(node["tier"])
            ?? HarkJSON.string(usage["name"])
            ?? "Hark 额度"
        let plan = rawPlan.trimmingCharacters(in: .whitespacesAndNewlines)
        let reset = formatReset(
            iso: HarkJSON.string(usage["resets_at"]) ?? HarkJSON.string(usage["resetsAt"])
        )

        if let total, total.isFinite, total > 0 {
            let actualUsed = used ?? max(total - (remaining ?? 0), 0)
            let usedPercent = Int(min(max((actualUsed / total * 100).rounded(), 0), 100))
            var parts = [plan, "已使用 \(usedPercent)%"]
            if let reset { parts.append(reset) }
            return joined(parts)
        }
        if let remaining {
            let rounded = remaining.isFinite ? Int(remaining.rounded()) : 0
            var parts = [plan, "剩余 \(rounded)"]
            if let reset { parts.append(reset) }
            return joined(parts)
        }
        return joined([plan])
    }

    private static func planName(from node: [String: Any]) -> String {
        if let plan = node["plan"] as? [String: Any], let name = HarkJSON.string(plan["name"]) {
            return name
        }
        return HarkJSON.string(node["planName"]) ?? HarkJSON.string(node["plan"]) ?? ""
    }

    private static func shortPlanName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 5, trimmed.prefix(5).lowercased() == "hark " {
            return String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func percent(used: Double, limit: Double) -> Int? {
        guard used.isFinite, limit.isFinite, limit > 0 else { return nil }
        return Int(min(max((used / limit * 100).rounded(), 0), 100))
    }

    private static func firstNumber(in dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = HarkJSON.number(dict[key]) { return value }
        }
        return nil
    }

    private static func joined(_ parts: [String]) -> String? {
        let text = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "，")
        return text.isEmpty ? nil : text
    }

    // MARK: - 重置时间

    private static func formatReset(iso: String?) -> String? {
        guard let iso, let target = parseISO8601UTC(iso) else { return nil }
        let difference = target.timeIntervalSinceNow
        if difference <= 60 { return "即将重置" }
        let minutes = Int((difference + 59) / 60)
        if minutes < 60 { return "约 \(minutes) 分钟后重置" }
        let hours = minutes / 60
        if hours < 24 {
            let remainingMinutes = minutes % 60
            if remainingMinutes == 0 {
                return "约 \(hours) 小时后重置"
            }
            return "约 \(hours)小时\(remainingMinutes)分 后重置"
        }
        let days = (hours + 11) / 24
        return "约 \(days) 天后重置"
    }

    private static func parseISO8601UTC(_ raw: String) -> Date? {
        let chars = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard chars.count >= 16 else { return nil }

        func number(at start: Int, length: Int) -> Int? {
            guard start >= 0, start + length <= chars.count else { return nil }
            var value = 0
            for index in start..<(start + length) {
                guard let ascii = chars[index].asciiValue, ascii >= 48, ascii <= 57 else {
                    return nil
                }
                value = value * 10 + Int(ascii - 48)
            }
            return value
        }

        guard let year = number(at: 0, length: 4),
              let month = number(at: 5, length: 2),
              let day = number(at: 8, length: 2),
              let hour = number(at: 11, length: 2),
              let minute = number(at: 14, length: 2) else {
            return nil
        }
        let second = number(at: 17, length: 2) ?? 0
        guard (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard let base = calendar.date(from: components) else { return nil }

        if chars.count > 19,
           let signIndex = chars[19...].firstIndex(where: { $0 == "+" || $0 == "-" }) {
            let sign = chars[signIndex] == "+" ? 1 : -1
            let offsetDigits = chars[(signIndex + 1)...].filter { character in
                guard let ascii = character.asciiValue else { return false }
                return ascii >= 48 && ascii <= 57
            }
            if offsetDigits.count >= 4,
               let offsetHour = parsedDigits(Array(offsetDigits.prefix(2))),
               let offsetMinute = parsedDigits(Array(offsetDigits.dropFirst(2).prefix(2))) {
                let offset = offsetHour * 3600 + offsetMinute * 60
                return base.addingTimeInterval(TimeInterval(-sign * offset))
            }
        }
        return base
    }

    private static func parsedDigits(_ digits: [Character]) -> Int? {
        var value = 0
        for character in digits {
            guard let ascii = character.asciiValue, ascii >= 48, ascii <= 57 else {
                return nil
            }
            value = value * 10 + Int(ascii - 48)
        }
        return value
    }
}
