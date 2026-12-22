import Foundation

/// 一次小豆接口读取的结果：读到、未登录或这一轮失败。
enum DoubaoResult<Value> {
    case success(Value)
    case needsAuth(String)
    case unavailable(String)
}

enum DoubaoQRPollOutcome {
    case waiting
    case scanned
    case confirmed
    case expired
    case failed(String)
}

enum DoubaoQuotaOutcome {
    case success(DoubaoQuotaInfo)
    case needsAuth
    case fallback
}

enum DoubaoHTTPOutcome {
    case ok(root: Any)
    case needsAuth(String)
    case unavailable(String)
}

/// 小豆（豆包）的接口：最近会话、会话消息、额度窗口，以及扫码与手机号验证码登录。
/// 只用账号自己网页数据存储里的 Cookie；Cookie 与登录态都留在这个账号里。
@MainActor
enum DoubaoProtocol {
    static let maxConversations = 50
    static let maxMessages = 100
    static let maxQuotaWindows = 6

    // MARK: - 响应包装

    nonisolated static func envelope(in root: Any?) -> (code: Double?, message: String?, root: Any?) {
        guard let object = root as? [String: Any] else {
            return (nil, nil, root)
        }
        let code = DoubaoJSON.number(object["code"])
            ?? DoubaoJSON.number(object["status_code"])
            ?? DoubaoJSON.number(object["statusCode"])
            ?? DoubaoJSON.number(object["err_no"])
            ?? DoubaoJSON.number(object["errno"])
        let data = object["data"] as? [String: Any]
        let message = DoubaoJSON.string(object["message"])
            ?? DoubaoJSON.string(object["msg"])
            ?? DoubaoJSON.string(object["error_message"])
            ?? DoubaoJSON.string(object["errorMessage"])
            ?? DoubaoJSON.string(object["error"])
            ?? DoubaoJSON.string(data?["message"])
            ?? DoubaoJSON.string(data?["description"])
        return (code, message, root)
    }

    nonisolated static func envelope(from data: Data) -> (code: Double?, message: String?, root: Any?) {
        envelope(in: DoubaoJSON.object(from: data))
    }

    /// 接口常把内容包在 data / result / payload 里；读不到时就用原来的根节点。
    nonisolated static func payload(from root: Any) -> Any {
        if let object = root as? [String: Any] {
            for key in ["data", "result", "payload"] {
                if let nested = object[key], !(nested is NSNull) {
                    return nested
                }
            }
        }
        return root
    }

    nonisolated static func interpret(
        data: Data,
        response: HTTPURLResponse,
        label: String
    ) -> DoubaoHTTPOutcome {
        let root = DoubaoJSON.object(from: data)
        let status = response.statusCode
        let parsed = envelope(in: root)
        let message = parsed.message ?? ""
        if status == 401 || status == 403 {
            return .needsAuth(message.isEmpty ? "小豆登录已失效" : "小豆登录已失效：\(message)")
        }
        if let code = parsed.code {
            let isSuccessCode = code == 0 || code == 200 || code == 20000
            if !isSuccessCode {
                let detail = message.isEmpty
                    ? "\(label) 返回错误（\(Int(code))）"
                    : message
                if looksLikeAuthFailure(code: Int(code), message: detail) {
                    return .needsAuth(detail)
                }
                return .unavailable(detail)
            }
        }
        guard (200..<300).contains(status) else {
            let snippet = DoubaoJSON.snippet(data)
            let detail = message.isEmpty ? snippet : message
            return .unavailable(
                detail.isEmpty ? "\(label) 返回 HTTP \(status)" : "\(label) 返回 HTTP \(status)：\(detail)"
            )
        }
        return .ok(root: root ?? NSNull())
    }

    nonisolated static func looksLikeAuthFailure(code: Int?, message: String) -> Bool {
        if let code, code == 401 || code == 403 || code == 10001 { return true }
        let lower = message.lowercased()
        return lower.contains("未登录")
            || lower.contains("请登录")
            || lower.contains("重新登录")
            || lower.contains("登录已失效")
            || lower.contains("登录已过期")
            || lower.contains("登录过期")
            || lower.contains("unauthorized")
            || lower.contains("not logged")
            || lower.contains("login required")
            || lower.contains("session expired")
            || lower.contains("token expired")
            || lower.contains("invalid token")
    }

    /// 把响应体里的错误文字取出来，给登录和协议失败的提示用。
    nonisolated static func errorMessage(from data: Data) -> String? {
        let parsed = envelope(from: data)
        if let message = parsed.message, !message.isEmpty { return message }
        let snippet = DoubaoJSON.snippet(data)
        return snippet.isEmpty ? nil : snippet
    }

    // MARK: - 最近会话

    static func fetchRecentConversations(
        profileID: UUID
    ) async -> DoubaoResult<[DoubaoRecentConversation]> {
        let cookieHeader = await DoubaoHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth("缺少小豆登录 Cookie")
        }
        guard let url = URL(string: DoubaoHTTP.apiBase + "/chat/conversation/list?limit=20") else {
            return .unavailable("小豆地址无效")
        }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "GET",
                url: url,
                cookieHeader: cookieHeader,
                timeout: 15
            )
            switch interpret(data: data, response: http, label: "小豆最近会话") {
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable(message)
            case .ok(let root):
                return .success(parseRecentConversations(payload(from: root)))
            }
        } catch {
            if Task.isCancelled { return .unavailable("已停止") }
            return .unavailable("小豆最近会话请求失败：\(error.localizedDescription)")
        }
    }

    nonisolated static func parseRecentConversations(_ value: Any) -> [DoubaoRecentConversation] {
        var raw: [[String: Any]] = []
        if let array = value as? [Any] {
            raw = array.compactMap { $0 as? [String: Any] }
        } else if let object = value as? [String: Any] {
            for key in [
                "conversations", "conversation_list", "conversationList",
                "recent_conversations", "recentConversations", "items", "list",
                "data", "results"
            ] {
                if let list = object[key] as? [Any] {
                    raw = list.compactMap { $0 as? [String: Any] }
                    break
                }
                if let nested = object[key] as? [String: Any] {
                    if let list = (nested["conversations"] as? [Any])
                        ?? (nested["conversation_list"] as? [Any])
                        ?? (nested["conversationList"] as? [Any])
                        ?? (nested["recent_conversations"] as? [Any])
                        ?? (nested["items"] as? [Any])
                        ?? (nested["list"] as? [Any])
                        ?? (nested["data"] as? [Any]) {
                        raw = list.compactMap { $0 as? [String: Any] }
                        break
                    }
                }
            }
            if raw.isEmpty, object["conversation_id"] != nil || object["conversationId"] != nil {
                raw = [object]
            }
        }
        var conversations: [DoubaoRecentConversation] = []
        var seen: Set<String> = []
        for item in raw {
            let conversationID = DoubaoJSON.identifier(item["conversation_id"])
                ?? DoubaoJSON.identifier(item["conversationId"])
                ?? DoubaoJSON.identifier(item["id"])
                ?? DoubaoJSON.identifier(item["session_id"])
                ?? DoubaoJSON.identifier(item["sessionId"])
            guard let conversationID, !conversationID.isEmpty,
                  seen.insert(conversationID).inserted else {
                continue
            }
            let title = DoubaoJSON.string(item["conversation_name"])
                ?? DoubaoJSON.string(item["conversationName"])
                ?? DoubaoJSON.string(item["title"])
                ?? DoubaoJSON.string(item["name"])
                ?? DoubaoJSON.string(item["subject"])
                ?? ""
            let updated = DoubaoJSON.date(item["update_time"])
                ?? DoubaoJSON.date(item["updateTime"])
                ?? DoubaoJSON.date(item["updated_at"])
                ?? DoubaoJSON.date(item["updatedAt"])
                ?? DoubaoJSON.date(item["last_message_time"])
                ?? DoubaoJSON.date(item["lastMessageTime"])
                ?? DoubaoJSON.date(item["create_time"])
                ?? DoubaoJSON.date(item["createTime"])
            conversations.append(
                DoubaoRecentConversation(
                    conversationID: conversationID,
                    title: title,
                    updatedAt: updated,
                    preview: conversationPreview(item)
                )
            )
            if conversations.count >= maxConversations { break }
        }
        guard conversations.contains(where: { $0.updatedAt != nil }) else {
            return conversations
        }
        return conversations.sorted { first, second in
            switch (first.updatedAt, second.updatedAt) {
            case let (a?, b?):
                return a != b ? a > b : first.conversationID < second.conversationID
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return first.conversationID < second.conversationID
            }
        }
    }

    private nonisolated static func conversationPreview(_ item: [String: Any]) -> String? {
        if let text = DoubaoJSON.string(item["preview"])
            ?? DoubaoJSON.string(item["snippet"])
            ?? DoubaoJSON.string(item["last_message"])
            ?? DoubaoJSON.string(item["lastMessage"]) {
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

    /// 选一个还能发消息的会话：优先用当前选中的，其次用最近的，没有就新建一个。
    static func ensureConversation(
        profileID: UUID,
        preferredConversationID: String?
    ) async -> DoubaoResult<String> {
        let preferred = preferredConversationID?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch await fetchRecentConversations(profileID: profileID) {
        case .success(let conversations):
            if !preferred.isEmpty,
               conversations.contains(where: { $0.conversationID == preferred }) {
                return .success(preferred)
            }
            if let first = conversations.first {
                return .success(first.conversationID)
            }
        case .needsAuth(let message):
            return .needsAuth(message)
        case .unavailable(let message):
            return .unavailable(message)
        }

        let cookieHeader = await DoubaoHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth("缺少小豆登录 Cookie")
        }
        guard let url = URL(string: DoubaoHTTP.apiBase + "/chat/conversation/create") else {
            return .unavailable("小豆地址无效")
        }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "POST",
                url: url,
                jsonBody: ["title": "Muse 直连"],
                cookieHeader: cookieHeader,
                timeout: 20
            )
            switch interpret(data: data, response: http, label: "小豆新建会话") {
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable(message)
            case .ok(let root):
                let payload = payload(from: root)
                if let object = payload as? [String: Any] {
                    let conversation = (object["conversation"] as? [String: Any]) ?? object
                    if let id = DoubaoJSON.identifier(conversation["conversation_id"])
                        ?? DoubaoJSON.identifier(conversation["conversationId"])
                        ?? DoubaoJSON.identifier(conversation["id"]) {
                        return .success(id)
                    }
                }
                return .unavailable("小豆新建会话没有返回会话 ID")
            }
        } catch {
            if Task.isCancelled { return .unavailable("已停止") }
            return .unavailable("小豆新建会话失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 会话消息

    static func fetchConversationMessages(
        profileID: UUID,
        conversationID: String,
        limit: Int = 50
    ) async -> DoubaoResult<[DoubaoConversationMessage]> {
        let cleanID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            return .unavailable("小豆会话 ID 无效")
        }
        let cookieHeader = await DoubaoHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth("缺少小豆登录 Cookie")
        }
        let path = "/chat/conversation/\(DoubaoHTTP.encodePathSegment(cleanID))/messages"
        let query = "?limit=\(max(1, min(limit, maxMessages)))"
        guard let url = URL(string: DoubaoHTTP.apiBase + path + query) else {
            return .unavailable("小豆地址无效")
        }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "GET",
                url: url,
                cookieHeader: cookieHeader,
                timeout: 15
            )
            switch interpret(data: data, response: http, label: "小豆会话消息") {
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable(message)
            case .ok(let root):
                return .success(parseMessages(payload(from: root)))
            }
        } catch {
            if Task.isCancelled { return .unavailable("已停止") }
            return .unavailable("小豆会话消息请求失败：\(error.localizedDescription)")
        }
    }

    nonisolated static func parseMessages(_ value: Any) -> [DoubaoConversationMessage] {
        var raw: [[String: Any]] = []
        if let array = value as? [Any] {
            raw = array.compactMap { $0 as? [String: Any] }
        } else if let object = value as? [String: Any] {
            for key in ["messages", "message_list", "messageList", "items", "data", "results"] {
                if let list = object[key] as? [Any] {
                    raw = list.compactMap { $0 as? [String: Any] }
                    break
                }
                if let nested = object[key] as? [String: Any] {
                    if let list = (nested["messages"] as? [Any])
                        ?? (nested["message_list"] as? [Any])
                        ?? (nested["messageList"] as? [Any])
                        ?? (nested["items"] as? [Any])
                        ?? (nested["data"] as? [Any]) {
                        raw = list.compactMap { $0 as? [String: Any] }
                        break
                    }
                }
            }
            if raw.isEmpty, object["message_id"] != nil || object["messageId"] != nil {
                raw = [object]
            }
        }
        var parsed: [(message: DoubaoConversationMessage, index: Int, hasDate: Bool)] = []
        var seen: Set<String> = []
        for (index, item) in raw.enumerated() {
            let content = messageContent(item)
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            let id = DoubaoJSON.identifier(item["message_id"])
                ?? DoubaoJSON.identifier(item["messageId"])
                ?? DoubaoJSON.identifier(item["msg_id"])
                ?? DoubaoJSON.identifier(item["msgId"])
                ?? DoubaoJSON.identifier(item["id"])
                ?? "message-\(index)"
            guard seen.insert(id).inserted else { continue }
            let created = DoubaoJSON.date(item["create_time"])
                ?? DoubaoJSON.date(item["createTime"])
                ?? DoubaoJSON.date(item["created_at"])
                ?? DoubaoJSON.date(item["createdAt"])
                ?? DoubaoJSON.date(item["timestamp"])
                ?? DoubaoJSON.date(item["time"])
            let message = DoubaoConversationMessage(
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
        if let nested = item["author"] as? [String: Any]
            ?? item["sender"] as? [String: Any]
            ?? item["from"] as? [String: Any] {
            let role = messageRole(nested)
            if role == "user" { return role }
        }
        let raw = (DoubaoJSON.string(item["role"])
            ?? DoubaoJSON.string(item["author"])
            ?? DoubaoJSON.string(item["sender"])
            ?? DoubaoJSON.string(item["from"])
            ?? DoubaoJSON.string(item["sender_type"])
            ?? DoubaoJSON.string(item["senderType"])
            ?? DoubaoJSON.string(item["message_type"])
            ?? DoubaoJSON.string(item["messageType"])
            ?? DoubaoJSON.string(item["type"])
            ?? "").lowercased()
        if raw.contains("user") || raw.contains("human") || raw == "me" || raw == "customer" {
            return "user"
        }
        return "assistant"
    }

    nonisolated static func messageContent(_ item: [String: Any]) -> String {
        if let text = DoubaoJSON.string(item["content"])
            ?? DoubaoJSON.string(item["text"])
            ?? DoubaoJSON.string(item["body"]) {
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
                    if let text = DoubaoJSON.string(object["text"])
                        ?? DoubaoJSON.string(object["content"])
                        ?? DoubaoJSON.string(object["value"]) {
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

    static func fetchQuota(profileID: UUID) async -> DoubaoQuotaOutcome {
        let cookieHeader = await DoubaoHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth
        }
        guard let url = URL(string: DoubaoHTTP.apiBase + "/chat/quota") else { return .fallback }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "GET",
                url: url,
                cookieHeader: cookieHeader,
                timeout: 15
            )
            switch interpret(data: data, response: http, label: "小豆额度") {
            case .needsAuth:
                return .needsAuth
            case .unavailable:
                return .fallback
            case .ok(let root):
                let windows = parseQuotaWindows(payload(from: root))
                guard !windows.isEmpty else { return .fallback }
                return .success(DoubaoQuotaInfo(windows: windows))
            }
        } catch {
            return .fallback
        }
    }

    nonisolated static func parseQuotaWindows(_ value: Any) -> [DoubaoQuotaWindow] {
        var raw: [[String: Any]] = []
        if let array = value as? [Any] {
            raw = array.compactMap { $0 as? [String: Any] }
        } else if let object = value as? [String: Any] {
            for key in ["windows", "limits", "quotas", "quota_list", "quotaList", "items", "data"] {
                if let list = object[key] as? [Any] {
                    raw = list.compactMap { $0 as? [String: Any] }
                    break
                }
                if let nested = object[key] as? [String: Any] {
                    if let list = (nested["windows"] as? [Any])
                        ?? (nested["limits"] as? [Any])
                        ?? (nested["quotas"] as? [Any])
                        ?? (nested["quota_list"] as? [Any])
                        ?? (nested["quotaList"] as? [Any])
                        ?? (nested["items"] as? [Any]) {
                        raw = list.compactMap { $0 as? [String: Any] }
                        break
                    }
                }
            }
            if raw.isEmpty && hasQuotaFields(object) {
                raw = [object]
            }
        }
        var windows: [DoubaoQuotaWindow] = []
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
            "used_rate", "usedRate", "used", "used_count", "usedCount",
            "remaining", "remaining_percent", "remainingPercent",
            "resets_at", "reset_at", "resetsAt", "resetAt", "reset_time"
        ]
        return keys.contains(where: { object[$0] != nil })
    }

    private nonisolated static func parseQuotaWindow(
        _ item: [String: Any],
        index: Int
    ) -> DoubaoQuotaWindow? {
        let percent = DoubaoJSON.number(item["used_percent"])
            ?? DoubaoJSON.number(item["usedPercent"])
            ?? DoubaoJSON.number(item["percent_used"])
            ?? DoubaoJSON.number(item["percentUsed"])
            ?? DoubaoJSON.number(item["used_rate"])
            ?? DoubaoJSON.number(item["usedRate"])
        let used = DoubaoJSON.number(item["used"]) ?? DoubaoJSON.number(item["used_count"])
            ?? DoubaoJSON.number(item["usedCount"])
        let limit = DoubaoJSON.number(item["limit"]) ?? DoubaoJSON.number(item["total"])
            ?? DoubaoJSON.number(item["total_count"]) ?? DoubaoJSON.number(item["totalCount"])
        let remaining = DoubaoJSON.number(item["remaining"])
            ?? DoubaoJSON.number(item["left"])
        let remainingPercent = DoubaoJSON.number(item["remaining_percent"])
            ?? DoubaoJSON.number(item["remainingPercent"])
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
        let rawLabel = DoubaoJSON.string(item["label"])
            ?? DoubaoJSON.string(item["name"])
            ?? DoubaoJSON.string(item["title"])
            ?? DoubaoJSON.string(item["window"])
            ?? DoubaoJSON.string(item["quota_type"])
            ?? DoubaoJSON.string(item["quotaType"])
            ?? DoubaoJSON.string(item["type"])
            ?? DoubaoJSON.string(item["id"])
            ?? ""
        let resetsAt = DoubaoJSON.date(item["resets_at"])
            ?? DoubaoJSON.date(item["resetsAt"])
            ?? DoubaoJSON.date(item["reset_at"])
            ?? DoubaoJSON.date(item["resetAt"])
            ?? DoubaoJSON.date(item["reset_time"])
            ?? DoubaoJSON.date(item["resetTime"])
            ?? DoubaoJSON.date(item["expire_time"])
            ?? DoubaoJSON.date(item["expires_at"])
            ?? DoubaoJSON.date(item["expiresAt"])
        let limitText = DoubaoJSON.string(item["limit_text"])
            ?? DoubaoJSON.string(item["limitText"])
            ?? DoubaoJSON.string(item["description"])
        let windowID = DoubaoJSON.identifier(item["id"])
            ?? DoubaoJSON.identifier(item["window_id"])
            ?? DoubaoJSON.identifier(item["windowId"])
            ?? DoubaoJSON.identifier(item["key"])
            ?? DoubaoJSON.identifier(item["window"])
            ?? DoubaoJSON.identifier(item["quota_type"])
            ?? "window-\(index)"
        return DoubaoQuotaWindow(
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
        case "five_hour", "five_hours", "five_hour_window", "5h", "5hr", "5hours", "每5小时", "5 小时":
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
    nonisolated static func quotaText(from info: DoubaoQuotaInfo) -> String? {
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

    nonisolated static func statusText(for window: DoubaoQuotaWindow) -> String {
        if window.hasExpired {
            return "额度窗口已到期，等待刷新"
        }
        if window.isExhausted {
            return "已用尽（已使用 100%）"
        }
        return "已使用 \(Int(window.clampedUsedPercent.rounded()))%"
    }

    nonisolated static func resetText(for window: DoubaoQuotaWindow) -> String? {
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

/// 小豆的登录：App 扫码（显示二维码并轮询）与手机号验证码；成功后把 Cookie
/// 只写进这个账号自己的网页存储，不写进账号资料。
@MainActor
enum DoubaoLogin {
    static let smsCooldownSeconds = 60

    /// 手机号只留下数字，+86 / 0086 前缀也去掉；不是 11 位 1 开头的手机号时返回 nil。
    static func normalizedPhone(_ raw: String) -> String? {
        var digits = raw.filter(\.isNumber)
        if digits.count == 15, digits.hasPrefix("0086") {
            digits = String(digits.dropFirst(4))
        }
        if digits.count == 13, digits.hasPrefix("86") {
            digits = String(digits.dropFirst(2))
        }
        guard digits.count == 11, digits.hasPrefix("1") else { return nil }
        return digits
    }

    // MARK: - App 扫码

    static func requestQRCode(profileID: UUID) async -> DoubaoResult<DoubaoQRCode> {
        guard let url = URL(string: DoubaoHTTP.passportBase + "/web/qrcode/generate") else {
            return .unavailable("小豆登录地址无效")
        }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "POST",
                url: url,
                jsonBody: ["platform": "web"],
                timeout: 15
            )
            switch DoubaoProtocol.interpret(data: data, response: http, label: "小豆二维码") {
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable(message)
            case .ok(let root):
                guard let qr = parseQRCode(root) else {
                    return .unavailable("小豆没有返回二维码")
                }
                return .success(qr)
            }
        } catch {
            if Task.isCancelled { return .unavailable("已停止") }
            return .unavailable("小豆获取二维码失败：\(error.localizedDescription)")
        }
    }

    static func pollQRCode(profileID: UUID, qrID: String) async -> DoubaoQRPollOutcome {
        let cleanID = qrID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return .failed("小豆二维码已失效，请刷新") }
        guard let url = URL(string: DoubaoHTTP.passportBase + "/web/qrcode/poll") else {
            return .failed("小豆登录地址无效")
        }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "POST",
                url: url,
                jsonBody: ["qr_id": cleanID],
                timeout: 15
            )
            if http.statusCode == 404 || http.statusCode == 410 { return .expired }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .failed("小豆二维码已失效，请刷新")
            }
            if !(200..<300).contains(http.statusCode) {
                let message = DoubaoProtocol.errorMessage(from: data)
                return .failed(message ?? "小豆二维码轮询返回 HTTP \(http.statusCode)")
            }
            let root = DoubaoJSON.object(from: data) ?? NSNull()
            let info = qrStatus(from: root)
            let status = info.status
            let message = info.message ?? ""
            let code = info.code
            let successCode = code == nil || code == 0 || code == 200 || code == 20000

            if status.contains("confirm")
                || status.contains("success")
                || status.contains("authorized")
                || status.contains("allow")
                || status == "ok"
                || status == "done"
                || status == "logined"
                || status == "logged_in" {
                let cookieHeader = await DoubaoHTTP.cookieHeader(for: profileID)
                if cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .failed("小豆登录没有返回 Cookie，请重新扫码")
                }
                return .confirmed
            }
            if status.contains("scan") {
                return .scanned
            }
            if status.contains("expire")
                || status.contains("timeout")
                || status.contains("invalid")
                || status.contains("cancel")
                || status.contains("closed") {
                return .expired
            }
            if status.contains("wait")
                || status.contains("pending")
                || status.contains("new")
                || status.contains("unscan")
                || status.contains("not_scan")
                || status.contains("initial") {
                return .waiting
            }
            if !successCode {
                if message.contains("过期") || message.contains("失效") || message.contains("超时")
                    || message.contains("取消") {
                    return .expired
                }
                if message.contains("等待") || message.contains("确认") {
                    return .waiting
                }
                return .failed(message.isEmpty ? "小豆二维码轮询失败" : message)
            }
            if status.isEmpty, hasLoginCookies(http) {
                return .confirmed
            }
            return .waiting
        } catch {
            if Task.isCancelled { return .failed("已停止") }
            return .failed("小豆二维码轮询失败：\(error.localizedDescription)")
        }
    }

    private static func parseQRCode(_ root: Any) -> DoubaoQRCode? {
        let payload = DoubaoProtocol.payload(from: root)
        guard let object = payload as? [String: Any] else { return nil }
        let qrID = DoubaoJSON.identifier(object["qr_id"])
            ?? DoubaoJSON.identifier(object["qrId"])
            ?? DoubaoJSON.identifier(object["qrcode_id"])
            ?? DoubaoJSON.identifier(object["qrcodeId"])
            ?? DoubaoJSON.identifier(object["id"])
            ?? DoubaoJSON.identifier(object["token"])
        let content = DoubaoJSON.string(object["qr_url"])
            ?? DoubaoJSON.string(object["qrUrl"])
            ?? DoubaoJSON.string(object["qrcode_url"])
            ?? DoubaoJSON.string(object["qrcodeUrl"])
            ?? DoubaoJSON.string(object["url"])
            ?? DoubaoJSON.string(object["content"])
            ?? DoubaoJSON.string(object["qrcode"])
            ?? DoubaoJSON.string(object["qr_code"])
            ?? DoubaoJSON.string(object["qrCode"])
        let expiresIn = DoubaoJSON.number(object["expire_seconds"])
            ?? DoubaoJSON.number(object["expireSeconds"])
            ?? DoubaoJSON.number(object["expires_in"])
            ?? DoubaoJSON.number(object["expiresIn"])
            ?? DoubaoJSON.number(object["ttl"])
        guard let qrID, let content else { return nil }
        let lifetime = expiresIn.map { min(max($0, 30), 3600) } ?? 180
        return DoubaoQRCode(
            qrID: qrID,
            content: content,
            expiresAt: Date().addingTimeInterval(lifetime)
        )
    }

    private static func qrStatus(
        from root: Any
    ) -> (status: String, code: Double?, message: String?) {
        let parsed = DoubaoProtocol.envelope(in: root)
        var status = ""
        var message = parsed.message ?? ""
        for container in [root as? [String: Any], DoubaoProtocol.payload(from: root) as? [String: Any]] {
            guard let object = container else { continue }
            if status.isEmpty {
                status = (DoubaoJSON.identifier(object["status"])
                    ?? DoubaoJSON.identifier(object["state"])
                    ?? DoubaoJSON.identifier(object["qr_status"])
                    ?? DoubaoJSON.identifier(object["qrStatus"])
                    ?? DoubaoJSON.identifier(object["result"])
                    ?? "").lowercased()
            }
            if message.isEmpty {
                message = DoubaoJSON.string(object["message"])
                    ?? DoubaoJSON.string(object["msg"])
                    ?? ""
            }
        }
        return (status, parsed.code, message.isEmpty ? nil : message)
    }

    private static func hasLoginCookies(_ response: HTTPURLResponse) -> Bool {
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String, key.lowercased() == "set-cookie",
                  let value = value as? String else {
                continue
            }
            let lower = value.lowercased()
            if lower.contains("session")
                || lower.contains("sid")
                || lower.contains("passport")
                || lower.contains("uid")
                || lower.contains("token") {
                return true
            }
        }
        return false
    }

    // MARK: - 手机号验证码

    static func sendSMSCode(profileID: UUID, phone: String) async -> DoubaoResult<String> {
        guard let normalized = normalizedPhone(phone) else {
            return .unavailable("请输入正确的手机号")
        }
        guard let url = URL(string: DoubaoHTTP.passportBase + "/web/sms/send_code") else {
            return .unavailable("小豆登录地址无效")
        }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "POST",
                url: url,
                jsonBody: ["phone": normalized, "scene": "login", "type": "sms"],
                timeout: 15
            )
            if http.statusCode == 429 {
                return .unavailable("验证码发送太频繁，请稍后再试")
            }
            switch DoubaoProtocol.interpret(data: data, response: http, label: "小豆发送验证码") {
            case .needsAuth(let message), .unavailable(let message):
                return .unavailable(message)
            case .ok(let root):
                let message = DoubaoProtocol.envelope(in: root).message ?? ""
                if message.contains("频繁") || message.contains("上限") {
                    return .unavailable(message)
                }
                return .success(message.isEmpty ? "验证码已发送" : message)
            }
        } catch {
            if Task.isCancelled { return .unavailable("已停止") }
            return .unavailable("小豆发送验证码失败：\(error.localizedDescription)")
        }
    }

    static func loginWithSMSCode(
        profileID: UUID,
        phone: String,
        code: String
    ) async -> DoubaoResult<String> {
        guard let normalized = normalizedPhone(phone) else {
            return .unavailable("请输入正确的手机号")
        }
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCode.isEmpty else {
            return .unavailable("请输入短信验证码")
        }
        guard let url = URL(string: DoubaoHTTP.passportBase + "/web/login") else {
            return .unavailable("小豆登录地址无效")
        }
        do {
            let (data, http) = try await DoubaoHTTP.request(
                profileID: profileID,
                method: "POST",
                url: url,
                jsonBody: [
                    "phone": normalized,
                    "code": cleanCode,
                    "type": "sms"
                ],
                timeout: 20
            )
            if http.statusCode == 429 {
                return .unavailable("尝试太频繁，请稍后再试")
            }
            switch DoubaoProtocol.interpret(data: data, response: http, label: "小豆登录") {
            case .needsAuth(let message), .unavailable(let message):
                return .unavailable(message)
            case .ok:
                let cookieHeader = await DoubaoHTTP.cookieHeader(for: profileID)
                guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .unavailable("小豆登录没有返回 Cookie")
                }
                return .success("已登录小豆")
            }
        } catch {
            if Task.isCancelled { return .unavailable("已停止") }
            return .unavailable("小豆登录失败：\(error.localizedDescription)")
        }
    }
}

/// 账号卡片上的小豆额度窗口；读不到时保留原来的网页抓取。
@MainActor
enum DoubaoQuotaProtocol {
    static func fetch(profileID: UUID) async -> MuseQuotaOutcome {
        switch await DoubaoProtocol.fetchQuota(profileID: profileID) {
        case .success(let info):
            guard let text = DoubaoProtocol.quotaText(from: info) else { return .fallback }
            return .success(MuseQuotaInfo(text: text))
        case .needsAuth:
            return .needsAuth
        case .fallback:
            return .fallback
        }
    }
}
