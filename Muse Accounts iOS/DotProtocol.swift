import Foundation

/// 一次 Dot 接口读取的结果：读到、未登录、无权限、风控或这一轮失败。
enum DotResult<Value> {
    case success(Value)
    case needsAuth(String)
    case forbidden(String)
    case riskControl(String)
    case unavailable(String)
}

enum DotQuotaOutcome {
    case success(DotQuotaInfo)
    case needsAuth
    case fallback
}

/// Dot（ChatGPT）的接口：账号资料、房间、房间消息与额度窗口。
/// 只带该账号钥匙串里的访问令牌，不改动账号资料与网页会话。
@MainActor
enum DotProtocol {
    private static let maxRooms = 50
    private static let maxMessages = 100
    private static let maxQuotaWindows = 6

    // MARK: - 资料

    static func fetchProfile(profileID: UUID) async -> DotResult<DotAccountProfile> {
        switch await DotHTTP.request(
            profileID: profileID,
            method: "GET",
            path: "/me",
            label: "Dot 资料"
        ) {
        case .ok(let data, _):
            guard let value = DotJSON.object(from: data) else {
                return .unavailable("Dot 资料无法解析")
            }
            let profile = parseProfile(value)
            guard profile.accountID != nil || profile.name != nil || profile.email != nil else {
                return .needsAuth("Dot 登录已失效")
            }
            return .success(profile)
        case .needsAuth(let message):
            return .needsAuth(message)
        case .forbidden(let message):
            return .forbidden(message)
        case .riskControl(let message):
            return .riskControl(message)
        case .quotaExceeded(_, let message):
            return .unavailable(message.isEmpty ? "Dot 额度已用尽" : message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    nonisolated static func parseProfile(_ value: Any) -> DotAccountProfile {
        let root = value as? [String: Any] ?? [:]
        var object = root
        for key in ["user", "account", "data"] {
            if let nested = root[key] as? [String: Any] {
                object = merged(root, nested)
                break
            }
        }
        let accountID = DotJSON.string(object["id"])
            ?? DotJSON.string(object["user_id"])
            ?? DotJSON.string(object["userId"])
            ?? DotJSON.string(object["account_id"])
            ?? DotJSON.string(object["accountId"])
        let name = DotJSON.string(object["name"])
            ?? DotJSON.string(object["display_name"])
            ?? DotJSON.string(object["displayName"])
            ?? DotJSON.string(object["full_name"])
            ?? DotJSON.string(object["fullName"])
        let email = DotJSON.string(object["email"])
        var plan = DotJSON.string(object["plan"])
            ?? DotJSON.string(object["plan_type"])
            ?? DotJSON.string(object["planType"])
            ?? DotJSON.string(object["tier"])
        if plan == nil, let subscription = object["subscription"] as? [String: Any] {
            plan = DotJSON.string(subscription["plan"])
                ?? DotJSON.string(subscription["plan_name"])
                ?? DotJSON.string(subscription["planName"])
                ?? DotJSON.string(subscription["name"])
        }
        return DotAccountProfile(
            accountID: accountID,
            name: name,
            email: email,
            plan: plan
        )
    }

    private nonisolated static func merged(
        _ outer: [String: Any],
        _ inner: [String: Any]
    ) -> [String: Any] {
        var result = outer
        for (key, value) in inner {
            result[key] = value
        }
        return result
    }

    // MARK: - 房间

    static func fetchRooms(profileID: UUID) async -> DotResult<[DotRoom]> {
        let query = [URLQueryItem(name: "limit", value: "20")]
        switch await DotHTTP.request(
            profileID: profileID,
            method: "GET",
            path: "/rooms",
            query: query,
            label: "Dot 房间列表"
        ) {
        case .ok(let data, _):
            guard let value = DotJSON.object(from: data) else {
                return .unavailable("Dot 房间列表无法解析")
            }
            return .success(parseRooms(value))
        case .needsAuth(let message):
            return .needsAuth(message)
        case .forbidden(let message):
            return .forbidden(message)
        case .riskControl(let message):
            return .riskControl(message)
        case .quotaExceeded(_, let message):
            return .unavailable(message.isEmpty ? "Dot 额度已用尽" : message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    nonisolated static func parseRooms(_ value: Any) -> [DotRoom] {
        var raw: [[String: Any]] = []
        if let array = value as? [Any] {
            raw = array.compactMap { $0 as? [String: Any] }
        } else if let object = value as? [String: Any] {
            for key in ["rooms", "items", "data", "results", "conversations"] {
                if let list = object[key] as? [Any] {
                    raw = list.compactMap { $0 as? [String: Any] }
                    break
                }
                if let nested = object[key] as? [String: Any] {
                    if let list = (nested["rooms"] as? [Any])
                        ?? (nested["items"] as? [Any])
                        ?? (nested["data"] as? [Any]) {
                        raw = list.compactMap { $0 as? [String: Any] }
                        break
                    }
                }
            }
        }
        var rooms: [DotRoom] = []
        var seen: Set<String> = []
        for item in raw {
            let roomID = DotJSON.string(item["id"])
                ?? DotJSON.string(item["room_id"])
                ?? DotJSON.string(item["roomId"])
            guard let roomID, !roomID.isEmpty, seen.insert(roomID).inserted else {
                continue
            }
            let title = DotJSON.string(item["title"])
                ?? DotJSON.string(item["name"])
                ?? DotJSON.string(item["subject"])
                ?? ""
            let updated = DotJSON.date(item["updated_at"])
                ?? DotJSON.date(item["updatedAt"])
                ?? DotJSON.date(item["last_message_at"])
                ?? DotJSON.date(item["lastMessageAt"])
                ?? DotJSON.date(item["created_at"])
                ?? DotJSON.date(item["createdAt"])
            rooms.append(
                DotRoom(
                    roomID: roomID,
                    title: title,
                    updatedAt: updated,
                    preview: roomPreview(item)
                )
            )
            if rooms.count >= maxRooms { break }
        }
        guard rooms.contains(where: { $0.updatedAt != nil }) else { return rooms }
        return rooms.sorted { first, second in
            switch (first.updatedAt, second.updatedAt) {
            case let (a?, b?):
                return a != b ? a > b : first.roomID < second.roomID
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return first.roomID < second.roomID
            }
        }
    }

    private nonisolated static func roomPreview(_ item: [String: Any]) -> String? {
        if let text = DotJSON.string(item["preview"])
            ?? DotJSON.string(item["snippet"])
            ?? DotJSON.string(item["last_message"]) {
            return text
        }
        if let message = item["last_message"] as? [String: Any] {
            let text = messageContent(message)
            if !text.isEmpty { return text }
        }
        if let message = item["lastMessage"] as? [String: Any] {
            let text = messageContent(message)
            if !text.isEmpty { return text }
        }
        return nil
    }

    /// 选一个还能发消息的房间：优先用当前选中的，其次用最近的，没有就新建一个。
    static func ensureRoom(profileID: UUID, preferredRoomID: String?) async -> DotResult<String> {
        let preferred = preferredRoomID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch await fetchRooms(profileID: profileID) {
        case .success(let rooms):
            if !preferred.isEmpty, rooms.contains(where: { $0.roomID == preferred }) {
                return .success(preferred)
            }
            if let first = rooms.first {
                return .success(first.roomID)
            }
        case .needsAuth(let message):
            return .needsAuth(message)
        case .forbidden(let message):
            return .forbidden(message)
        case .riskControl(let message):
            return .riskControl(message)
        case .unavailable(let message):
            return .unavailable(message)
        }

        switch await DotHTTP.request(
            profileID: profileID,
            method: "POST",
            path: "/rooms",
            jsonBody: ["title": "Muse 直连"],
            label: "Dot 新建房间"
        ) {
        case .ok(let data, _):
            guard let object = DotJSON.object(from: data) as? [String: Any] else {
                return .unavailable("Dot 新建房间失败")
            }
            let room = (object["room"] as? [String: Any]) ?? object
            if let id = DotJSON.string(room["id"])
                ?? DotJSON.string(room["room_id"])
                ?? DotJSON.string(room["roomId"]) {
                return .success(id)
            }
            return .unavailable("Dot 新建房间没有返回房间 ID")
        case .needsAuth(let message):
            return .needsAuth(message)
        case .forbidden(let message):
            return .forbidden(message)
        case .riskControl(let message):
            return .riskControl(message)
        case .quotaExceeded(_, let message):
            return .unavailable(message.isEmpty ? "Dot 额度已用尽" : message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    // MARK: - 房间消息

    static func fetchRoomMessages(
        profileID: UUID,
        roomID: String,
        limit: Int = 50
    ) async -> DotResult<[DotRoomMessage]> {
        let cleanRoom = roomID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRoom.isEmpty else {
            return .unavailable("Dot 房间 ID 无效")
        }
        let path = "/rooms/\(DotHTTP.encodePathSegment(cleanRoom))/messages"
        let query = [
            URLQueryItem(
                name: "limit",
                value: String(max(1, min(limit, maxMessages)))
            )
        ]
        switch await DotHTTP.request(
            profileID: profileID,
            method: "GET",
            path: path,
            query: query,
            label: "Dot 房间消息"
        ) {
        case .ok(let data, _):
            guard let value = DotJSON.object(from: data) else {
                return .unavailable("Dot 房间消息无法解析")
            }
            return .success(parseMessages(value))
        case .needsAuth(let message):
            return .needsAuth(message)
        case .forbidden(let message):
            return .forbidden(message)
        case .riskControl(let message):
            return .riskControl(message)
        case .quotaExceeded(_, let message):
            return .unavailable(message.isEmpty ? "Dot 额度已用尽" : message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    nonisolated static func parseMessages(_ value: Any) -> [DotRoomMessage] {
        var raw: [[String: Any]] = []
        if let array = value as? [Any] {
            raw = array.compactMap { $0 as? [String: Any] }
        } else if let object = value as? [String: Any] {
            for key in ["messages", "items", "data", "results"] {
                if let list = object[key] as? [Any] {
                    raw = list.compactMap { $0 as? [String: Any] }
                    break
                }
                if let nested = object[key] as? [String: Any] {
                    if let list = (nested["messages"] as? [Any])
                        ?? (nested["items"] as? [Any])
                        ?? (nested["data"] as? [Any]) {
                        raw = list.compactMap { $0 as? [String: Any] }
                        break
                    }
                }
            }
        }
        var parsed: [(message: DotRoomMessage, index: Int, hasDate: Bool)] = []
        var seen: Set<String> = []
        for (index, item) in raw.enumerated() {
            let content = messageContent(item)
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            let id = DotJSON.string(item["id"])
                ?? DotJSON.string(item["message_id"])
                ?? DotJSON.string(item["messageId"])
                ?? "message-\(index)"
            guard seen.insert(id).inserted else { continue }
            let created = DotJSON.date(item["created_at"])
                ?? DotJSON.date(item["createdAt"])
                ?? DotJSON.date(item["timestamp"])
                ?? DotJSON.date(item["time"])
            let message = DotRoomMessage(
                id: id,
                role: messageRole(item),
                content: content,
                createdAt: created ?? .distantPast
            )
            parsed.append((message, index, created != nil))
            if parsed.count >= maxMessages { break }
        }
        guard !parsed.isEmpty else { return [] }
        if parsed.allSatisfy(\.hasDate) {
            return parsed.sorted { first, second in
                if first.message.createdAt != second.message.createdAt {
                    return first.message.createdAt < second.message.createdAt
                }
                return first.index < second.index
            }.map(\.message)
        }
        return parsed.map(\.message)
    }

    nonisolated static func messageRole(_ item: [String: Any]) -> String {
        if item["author"] is [String: Any] {
            if let nested = item["author"] as? [String: Any] {
                let role = messageRole(nested)
                if role == "user" { return role }
            }
        }
        if item["sender"] is [String: Any] {
            if let nested = item["sender"] as? [String: Any] {
                let role = messageRole(nested)
                if role == "user" { return role }
            }
        }
        let raw = (DotJSON.string(item["role"])
            ?? DotJSON.string(item["author"])
            ?? DotJSON.string(item["sender"])
            ?? DotJSON.string(item["from"])
            ?? DotJSON.string(item["type"])
            ?? "").lowercased()
        if raw.contains("user") || raw.contains("human") || raw == "me" || raw == "customer" {
            return "user"
        }
        if raw.contains("assistant")
            || raw.contains("bot")
            || raw.contains("model")
            || raw.contains("dot")
            || raw.contains("ai") {
            return "assistant"
        }
        return "assistant"
    }

    nonisolated static func messageContent(_ item: [String: Any]) -> String {
        if let text = DotJSON.string(item["content"])
            ?? DotJSON.string(item["text"])
            ?? DotJSON.string(item["body"]) {
            return text
        }
        if let nested = item["content"] as? [String: Any] {
            let text = messageContent(nested)
            if !text.isEmpty { return text }
        }
        if let parts = item["content"] as? [Any] {
            var collected: [String] = []
            for entry in parts {
                if let text = entry as? String {
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { collected.append(clean) }
                } else if let object = entry as? [String: Any] {
                    if let text = DotJSON.string(object["text"])
                        ?? DotJSON.string(object["content"])
                        ?? DotJSON.string(object["value"]) {
                        collected.append(text)
                    }
                }
            }
            if !collected.isEmpty { return collected.joined(separator: "\n") }
        }
        if let text = item["text"] as? [String: Any] {
            let nested = messageContent(text)
            if !nested.isEmpty { return nested }
        }
        if let message = item["message"] as? [String: Any] {
            let nested = messageContent(message)
            if !nested.isEmpty { return nested }
        }
        return ""
    }

    // MARK: - 额度窗口

    static func fetchQuota(profileID: UUID) async -> DotQuotaOutcome {
        // 还没有用系统浏览器登录过 Dot 时，不标登录状态，只让网页抓取继续。
        guard DotKeychain.hasTokens(for: profileID) else { return .fallback }
        switch await DotHTTP.request(
            profileID: profileID,
            method: "GET",
            path: "/quota",
            timeout: 15,
            label: "Dot 额度"
        ) {
        case .ok(let data, _):
            guard let value = DotJSON.object(from: data) else { return .fallback }
            let windows = parseQuotaWindows(value)
            guard !windows.isEmpty else { return .fallback }
            return .success(DotQuotaInfo(windows: windows))
        case .needsAuth:
            return .needsAuth
        case .forbidden, .riskControl, .quotaExceeded, .unavailable:
            return .fallback
        }
    }

    nonisolated static func parseQuotaWindows(_ value: Any) -> [DotQuotaWindow] {
        var raw: [[String: Any]] = []
        if let array = value as? [Any] {
            raw = array.compactMap { $0 as? [String: Any] }
        } else if let object = value as? [String: Any] {
            for key in ["windows", "limits", "quotas", "items", "data"] {
                if let list = object[key] as? [Any] {
                    raw = list.compactMap { $0 as? [String: Any] }
                    break
                }
                if let nested = object[key] as? [String: Any] {
                    if let list = (nested["windows"] as? [Any])
                        ?? (nested["limits"] as? [Any])
                        ?? (nested["items"] as? [Any])
                        ?? (nested["quotas"] as? [Any]) {
                        raw = list.compactMap { $0 as? [String: Any] }
                        break
                    }
                }
            }
            if raw.isEmpty && hasQuotaFields(object) {
                raw = [object]
            }
        }
        var windows: [DotQuotaWindow] = []
        var seen: Set<String> = []
        for (index, item) in raw.enumerated() {
            guard let window = parseQuotaWindow(item, index: index) else { continue }
            guard seen.insert(window.windowID).inserted else { continue }
            windows.append(window)
            if windows.count >= maxQuotaWindows { break }
        }
        return windows
    }

    private nonisolated static func hasQuotaFields(_ object: [String: Any]) -> Bool {
        let keys = [
            "used_percent", "usedPercent", "percent_used", "percentUsed",
            "used", "remaining", "remaining_percent", "remainingPercent",
            "resets_at", "reset_at", "resetsAt", "resetAt"
        ]
        return keys.contains(where: { object[$0] != nil })
    }

    private nonisolated static func parseQuotaWindow(
        _ item: [String: Any],
        index: Int
    ) -> DotQuotaWindow? {
        let percent = DotJSON.number(item["used_percent"])
            ?? DotJSON.number(item["usedPercent"])
            ?? DotJSON.number(item["percent_used"])
            ?? DotJSON.number(item["percentUsed"])
        let used = DotJSON.number(item["used"])
        let limit = DotJSON.number(item["limit"])
        let remaining = DotJSON.number(item["remaining"])
        let remainingPercent = DotJSON.number(item["remaining_percent"])
            ?? DotJSON.number(item["remainingPercent"])
        var computed: Double?
        if let percent {
            computed = percent
        } else if let used, let limit, limit > 0 {
            computed = used / limit * 100
        } else if let remainingPercent {
            computed = 100 - remainingPercent
        } else if let remaining, let limit, limit > 0 {
            computed = (limit - remaining) / limit * 100
        }
        guard let value = computed else { return nil }
        let rawLabel = DotJSON.string(item["label"])
            ?? DotJSON.string(item["name"])
            ?? DotJSON.string(item["title"])
            ?? DotJSON.string(item["window"])
            ?? DotJSON.string(item["type"])
            ?? DotJSON.string(item["id"])
            ?? ""
        let resetsAt = DotJSON.date(item["resets_at"])
            ?? DotJSON.date(item["resetsAt"])
            ?? DotJSON.date(item["reset_at"])
            ?? DotJSON.date(item["resetAt"])
            ?? DotJSON.date(item["reset_time"])
            ?? DotJSON.date(item["expires_at"])
            ?? DotJSON.date(item["expiresAt"])
        let limitText = DotJSON.string(item["limit_text"])
            ?? DotJSON.string(item["limitText"])
            ?? DotJSON.string(item["description"])
        let windowID = DotJSON.string(item["id"])
            ?? DotJSON.string(item["window_id"])
            ?? DotJSON.string(item["key"])
            ?? DotJSON.string(item["window"])
            ?? "window-\(index)"
        return DotQuotaWindow(
            windowID: windowID,
            label: normalizedWindowLabel(rawLabel),
            usedPercent: min(max(value, 0), 100),
            resetsAt: resetsAt,
            limitText: limitText
        )
    }

    nonisolated static func normalizedWindowLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = trimmed.lowercased()
        switch low {
        case "daily", "day", "1d", "24h", "每天", "每日":
            return "每日"
        case "weekly", "week", "1w", "7d", "每周":
            return "每周"
        case "monthly", "month", "1m", "30d", "每月":
            return "每月"
        case "five_hour", "five_hours", "5h", "5hr", "5hours", "每5小时", "5 小时":
            return "每 5 小时"
        case "hourly", "1h", "每小时":
            return "每小时"
        case "primary", "主窗口":
            return "主窗口"
        case "secondary", "次窗口":
            return "次窗口"
        case "":
            return "额度"
        default:
            return String(trimmed.prefix(16))
        }
    }

    /// 账号卡片上的那一行：每个额度窗口的已用百分比、用尽或到期提示与重置时间。
    /// 只用「，」和「；」分隔，不用「：」和「…」，免得被旧版的清理逻辑当成聊天正文丢掉。
    nonisolated static func quotaText(from info: DotQuotaInfo) -> String? {
        var parts: [String] = []
        for window in info.windows.prefix(3) {
            var piece = [window.label, statusText(for: window)]
            if let reset = resetText(for: window) {
                piece.append(reset)
            }
            parts.append(piece.joined(separator: "，"))
        }
        let text = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "；")
        return text.isEmpty ? nil : text
    }

    nonisolated static func statusText(for window: DotQuotaWindow) -> String {
        if window.hasExpired {
            return "额度窗口已到期，等待刷新"
        }
        if window.isExhausted {
            return "已用尽（已使用 100%）"
        }
        return "已使用 \(Int(window.clampedUsedPercent.rounded()))%"
    }

    nonisolated static func resetText(for window: DotQuotaWindow) -> String? {
        guard let resetsAt = window.resetsAt else { return nil }
        return resetText(until: resetsAt)
    }

    nonisolated static func resetText(until date: Date) -> String? {
        let difference = date.timeIntervalSinceNow
        if difference <= 0 { return nil }
        if difference <= 60 { return "即将重置" }
        let minutes = Int((difference + 59) / 60)
        if minutes < 60 { return "约 \(minutes) 分钟后重置" }
        let hours = minutes / 60
        if hours < 24 { return "约 \(hours) 小时后重置" }
        let days = (hours + 11) / 24
        return "约 \(days) 天后重置"
    }
}

/// 账号卡片上的 Dot 额度窗口；读不到时保留原来的网页抓取。
@MainActor
enum DotQuotaProtocol {
    static func fetch(profileID: UUID) async -> MuseQuotaOutcome {
        switch await DotProtocol.fetchQuota(profileID: profileID) {
        case .success(let info):
            guard let text = DotProtocol.quotaText(from: info) else { return .fallback }
            return .success(MuseQuotaInfo(text: text))
        case .needsAuth:
            return .needsAuth
        case .fallback:
            return .fallback
        }
    }
}
