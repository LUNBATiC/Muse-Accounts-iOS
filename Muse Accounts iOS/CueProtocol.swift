import Foundation

enum CueAgentListOutcome {
    case success([CueAgentProfile])
    case needsAuth(String)
    case unavailable(String)
}

enum CueHistoryOutcome {
    case success([CueRemoteMessage])
    case needsAuth(String)
    case unavailable(String)
}

enum CueSessionOutcome {
    case success(String)
    case needsAuth(String)
    case unavailable(String)
}

fileprivate enum CueRPCResult {
    case ok(Any)
    case needsAuth(String)
    case unavailable(String)
}

/// Cue / Manus 的官方接口：账号信息、积分、官方 Agent 列表、历史消息与本地角色提示。
@MainActor
enum CueProtocol {
    private static let nonImageExtensions: [String] = [
        ".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".txt", ".md",
        ".csv", ".json", ".zip", ".tar", ".gz", ".tgz", ".7z", ".rar"
    ]

    // MARK: - 官方 Agent 列表

    static func listAgents(profileID: UUID) async -> CueAgentListOutcome {
        let cookieHeader = await CueHTTP.cookieHeader(for: profileID)
        let token = CueHTTP.token(from: cookieHeader)
        if cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && token == nil {
            return .needsAuth("未找到有效的 Cue 登录凭据")
        }
        let result = await rpc(
            profileID: profileID,
            method: "agents.v1.AgentsService/ListAgentsV2",
            body: [
                "agentsOffset": 0,
                "agentsLimit": 100,
                "channelsOffset": 0,
                "channelsLimit": 1
            ],
            cookieHeader: cookieHeader,
            token: token
        )
        switch result {
        case .needsAuth(let message):
            return .needsAuth(message)
        case .unavailable(let message):
            return .unavailable(message)
        case .ok(let value):
            var agents = parseAgentsList(value)
            if agents.isEmpty {
                if case .ok(let initValue) = await rpc(
                    profileID: profileID,
                    method: "agents.v1.AgentsService/InitManusAgent",
                    body: [:],
                    cookieHeader: cookieHeader,
                    token: token
                ), let object = initValue as? [String: Any],
                   let agentValue = object["agent"],
                   let agent = parseAgentObject(agentValue) {
                    agents.append(agent)
                }
            }
            return .success(agents)
        }
    }

    static func resolveSessionUID(
        profileID: UUID,
        preferredSessionUID: String?
    ) async -> CueSessionOutcome {
        let cookieHeader = await CueHTTP.cookieHeader(for: profileID)
        let token = CueHTTP.token(from: cookieHeader)
        if cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && token == nil {
            return .needsAuth("未找到有效的 Cue 登录凭据")
        }
        if let raw = preferredSessionUID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if let uid = normalizeSessionUID(raw)
                ?? (!raw.contains("/") && !raw.contains(":") ? raw : nil) {
                return .success(uid)
            }
        }
        switch await listAgents(profileID: profileID) {
        case .success(let agents):
            if let agent = agents.first(where: {
                $0.isManus && !$0.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) ?? agents.first(where: {
                !$0.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                return .success(agent.sessionUID.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return .unavailable("Cue 未找到可用 Agent 会话")
        case .needsAuth(let message):
            return .needsAuth(message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    static func fetchHistory(
        profileID: UUID,
        sessionUID: String
    ) async -> CueHistoryOutcome {
        let cookieHeader = await CueHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth("缺少 Cue 登录 Cookie")
        }
        let token = CueHTTP.token(from: cookieHeader)
        let cleanSession = sessionUID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSession.isEmpty else {
            return .unavailable("Cue 会话 ID 无效")
        }

        var lastError = "Cue getSessionView 请求失败"
        for includeLayout in [true, false] {
            var query = [
                URLQueryItem(name: "sessionId", value: cleanSession),
                URLQueryItem(name: "type", value: "private")
            ]
            if includeLayout {
                query.append(URLQueryItem(name: "layout", value: "events"))
            }
            let result = await getJSON(
                profileID: profileID,
                path: "/api/chat/getSessionView",
                query: query,
                cookieHeader: cookieHeader,
                token: token
            )
            switch result {
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                lastError = message
                continue
            case .ok(let value):
                let parsed = parseSessionViewMessages(value)
                if !parsed.messages.isEmpty || !includeLayout {
                    return .success(parsed.messages)
                }
            }
        }
        return .unavailable(lastError)
    }

    // MARK: - 自定义角色提示

    static func formatRolePrompt(_ agent: CueAgentProfile?, content: String) -> String {
        guard let agent else { return content }
        let role = (agent.rolePrompt ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.isCustom {
            if role.isEmpty {
                return "[角色设定：\(agent.name)]\n请严格以「\(agent.name)」身份独立回答以下消息。\n\n[用户消息]\n\(content)"
            }
            return "[角色设定：\(agent.name)]\n\(role)\n\n[用户消息]\n\(content)"
        }
        if !role.isEmpty {
            return "[角色设定]\n\(role)\n\n[用户消息]\n\(content)"
        }
        return content
    }

    static func normalizeSessionUID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil {
            let segments = url.pathComponents.filter { !$0.isEmpty && $0 != "/" }
            if let index = segments.firstIndex(where: { $0 == "chat" || $0 == "session" }),
               index + 1 < segments.count {
                let uid = segments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !uid.isEmpty { return uid }
            }
            if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
                for item in items where item.name == "sessionId" || item.name == "sessionUid" {
                    if let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !value.isEmpty {
                        return value
                    }
                }
            }
            return nil
        }
        if !trimmed.contains("/") && !trimmed.contains(":") && trimmed.count >= 6 {
            return trimmed
        }
        return nil
    }

    // MARK: - 消息与附件解析

    static func newCueID22() -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return String((0..<22).map { _ in alphabet.randomElement() ?? "0" })
    }

    static func nowMs() -> UInt64 {
        UInt64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    nonisolated static func extractEventContent(_ event: [String: Any]) -> String {
        if let raw = event["content"] as? String, !raw.isEmpty {
            return raw
        }
        if let contents = event["contents"] as? [Any] {
            var parts: [String] = []
            for item in contents {
                guard let item = item as? [String: Any] else { continue }
                if CueJSON.bool(item["noRender"]) == true { continue }
                if let value = (item["value"] as? String) ?? (item["text"] as? String) {
                    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { parts.append(clean) }
                }
            }
            if !parts.isEmpty { return parts.joined(separator: "\n") }
        }
        return ""
    }

    nonisolated static func extractEventAttachments(_ event: [String: Any]) -> [CueRemoteAttachment] {
        guard let attachments = event["attachments"] as? [Any] else { return [] }
        var output: [CueRemoteAttachment] = []
        for item in attachments {
            guard let item = item as? [String: Any] else { continue }
            let url = CueJSON.string(item["publicUrl"])
                ?? CueJSON.string(item["url"])
            guard let url, url.hasPrefix("http://") || url.hasPrefix("https://") else {
                continue
            }
            let filename = CueJSON.string(item["filename"])
                ?? CueJSON.string(item["fileName"])
                ?? CueJSON.string(item["name"])
            let mime = CueJSON.string(item["mimeType"])
                ?? CueJSON.string(item["contentType"])
            output.append(
                CueRemoteAttachment(url: url, mimeType: mime, filename: filename)
            )
        }
        return output
    }

    static func classifyCueKind(
        url: String,
        mime: String?,
        name: String?
    ) -> MuseChatMediaKind {
        let classified = MuseMediaCollector.classifyKind(path: url, mime: mime, name: name)
        if classified != .file { return classified }
        let hasNonImageMime = mime.map { value in
            !value.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .hasPrefix("image/")
        } ?? false
        let pathLow = url.split(whereSeparator: { $0 == "?" || $0 == "#" })
            .first.map(String.init)?.lowercased() ?? url.lowercased()
        let nameLow = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let hasKnownExtension = nonImageExtensions.contains { ext in
            pathLow.hasSuffix(ext) || nameLow.hasSuffix(ext)
        }
        return hasNonImageMime || hasKnownExtension ? .file : .image
    }

    /// 历史消息里的附件直接按远程地址显示，不为了翻历史下载所有图片。
    static func mediaItems(from attachments: [CueRemoteAttachment]) -> [MuseChatMediaItem] {
        var items: [MuseChatMediaItem] = []
        var seen: Set<String> = []
        for attachment in attachments {
            if items.count >= MuseMediaLimits.maxCount { break }
            guard seen.insert(attachment.url).inserted,
                  let remote = URL(string: attachment.url) else { continue }
            let kind = classifyCueKind(
                url: attachment.url,
                mime: attachment.mimeType,
                name: attachment.filename
            )
            let filename = attachment.filename
                ?? MuseMediaCollector.basename(attachment.url)
                ?? MuseMediaCollector.defaultFilename(kind: kind, mime: attachment.mimeType)
            items.append(
                MuseChatMediaItem(
                    id: "url:\(attachment.url)",
                    kind: kind,
                    filename: filename,
                    mimeType: attachment.mimeType,
                    sizeBytes: nil,
                    localURL: nil,
                    remoteURL: remote,
                    direction: .incoming,
                    state: .received
                )
            )
        }
        return items
    }

    static func parseSessionViewMessages(
        _ root: Any
    ) -> (messages: [CueRemoteMessage], latestEventID: String?) {
        var byID: [String: CueRemoteMessage] = [:]
        var latestEventID: String?
        var latestTimestamp: UInt64 = 0
        scanSessionView(
            root,
            messages: &byID,
            latestEventID: &latestEventID,
            latestTimestamp: &latestTimestamp,
            pendingParent: false
        )
        var list = Array(byID.values)
        list.sort { first, second in
            if first.createdAtMs != second.createdAtMs {
                return first.createdAtMs < second.createdAtMs
            }
            return first.id < second.id
        }
        return (list, latestEventID)
    }

    private static func scanSessionView(
        _ node: Any,
        messages: inout [String: CueRemoteMessage],
        latestEventID: inout String?,
        latestTimestamp: inout UInt64,
        pendingParent: Bool
    ) {
        if let array = node as? [Any] {
            for item in array {
                scanSessionView(
                    item,
                    messages: &messages,
                    latestEventID: &latestEventID,
                    latestTimestamp: &latestTimestamp,
                    pendingParent: pendingParent
                )
            }
            return
        }
        guard let map = node as? [String: Any] else { return }
        let messageStatus = CueJSON.string(map["messageStatus"]) ?? ""
        let isPending = pendingParent || messageStatus == "pending"
        let eventType = CueJSON.string(map["type"]) ?? ""
        let eventTimestamp = CueJSON.uint64(map["timestamp"]) ?? 0

        if let id = CueJSON.string(map["id"]) {
            if eventType != "chatDelta" && eventTimestamp >= latestTimestamp && !eventType.isEmpty {
                latestTimestamp = eventTimestamp
                latestEventID = id
            }
        }

        if eventType == "chat" && !isPending {
            let sender = CueJSON.string(map["sender"]) ?? ""
            let role: String?
            if sender == "user" {
                role = "user"
            } else if sender == "assistant" {
                role = "assistant"
            } else {
                role = nil
            }
            let hidden = CueJSON.bool(map["noRender"]) == true
                || CueJSON.bool(map["userCanceled"]) == true
            if let role, let id = CueJSON.string(map["id"]), !hidden {
                let content = extractEventContent(map)
                let attachments = extractEventAttachments(map)
                if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !attachments.isEmpty {
                    let replace: Bool
                    if let previous = messages[id] {
                        replace = content.count > previous.content.count
                            || attachments.count > previous.attachments.count
                            || eventTimestamp > previous.createdAtMs
                    } else {
                        replace = true
                    }
                    if replace {
                        messages[id] = CueRemoteMessage(
                            id: id,
                            role: role,
                            content: content,
                            createdAtMs: eventTimestamp,
                            attachments: attachments
                        )
                    }
                }
            }
        }

        for key in ["turns", "events", "event", "blocks", "items", "page", "result", "results"] {
            if let child = map[key] {
                scanSessionView(
                    child,
                    messages: &messages,
                    latestEventID: &latestEventID,
                    latestTimestamp: &latestTimestamp,
                    pendingParent: isPending
                )
            }
        }
    }

    private static func parseAgentsList(_ value: Any) -> [CueAgentProfile] {
        guard let object = value as? [String: Any],
              let array = object["agents"] as? [Any] else {
            return []
        }
        var result: [CueAgentProfile] = []
        var seen: Set<String> = []
        for item in array {
            guard let agent = parseAgentObject(item),
                  seen.insert(agent.agentUID).inserted else { continue }
            result.append(agent)
        }
        return result.enumerated().sorted { first, second in
            if first.element.isManus != second.element.isManus {
                return first.element.isManus && !second.element.isManus
            }
            return first.offset < second.offset
        }.map(\.element)
    }

    private static func parseAgentObject(_ value: Any) -> CueAgentProfile? {
        guard let object = value as? [String: Any] else { return nil }
        guard let sessionUID = CueJSON.string(object["sessionUid"])
            ?? CueJSON.string(object["session_uid"]) else {
            return nil
        }
        let agentUID = CueJSON.string(object["uid"])
            ?? CueJSON.string(object["agentUid"])
            ?? CueJSON.string(object["agent_uid"])
            ?? CueJSON.string(object["id"])
            ?? sessionUID
        let isManus = CueJSON.bool(object["isManus"])
            ?? CueJSON.bool(object["is_manus"])
            ?? false
        let rawName = CueJSON.string(object["name"])
            ?? CueJSON.string(object["displayName"])
            ?? CueJSON.string(object["display_name"])
            ?? CueJSON.string(object["title"])
            ?? ""
        let name = rawName.isEmpty
            ? (isManus ? "Manus" : "Cue Agent")
            : String(rawName.prefix(48))
        let rawDescription = CueJSON.string(object["description"])
            ?? CueJSON.string(object["bio"])
            ?? CueJSON.string(object["role"])
        let description = rawDescription.map { String($0.prefix(160)) }
        let rawAvatar = CueJSON.string(object["avatarUrl"])
            ?? CueJSON.string(object["avatar_url"])
            ?? CueJSON.string(object["avatar"])
            ?? CueJSON.string(object["iconUrl"])
        let avatarURL = rawAvatar.flatMap { value in
            value.hasPrefix("http://") || value.hasPrefix("https://") || value.hasPrefix("data:")
                ? value : nil
        }
        return CueAgentProfile(
            agentUID: agentUID,
            sessionUID: sessionUID,
            name: name,
            description: description,
            avatarURL: avatarURL,
            isManus: isManus,
            isCustom: false,
            rolePrompt: nil
        )
    }

    // MARK: - RPC

    fileprivate static func rpc(
        profileID: UUID,
        method: String,
        body: [String: Any],
        cookieHeader: String,
        token: String?,
        timeout: TimeInterval = 25
    ) async -> CueRPCResult {
        do {
            let (data, response) = try await CueHTTP.rpc(
                profileID: profileID,
                method: method,
                body: body,
                cookieHeader: cookieHeader,
                token: token,
                timeout: timeout
            )
            return interpret(data: data, response: response, label: "Cue RPC \(method)")
        } catch {
            return .unavailable("Cue RPC 请求失败: \(error.localizedDescription)")
        }
    }

    private static func getJSON(
        profileID: UUID,
        path: String,
        query: [URLQueryItem],
        cookieHeader: String,
        token: String?,
        timeout: TimeInterval = 20
    ) async -> CueRPCResult {
        do {
            let (data, response) = try await CueHTTP.getJSON(
                profileID: profileID,
                path: path,
                query: query,
                cookieHeader: cookieHeader,
                token: token,
                timeout: timeout
            )
            return interpret(data: data, response: response, label: "Cue getSessionView")
        } catch {
            return .unavailable("Cue getSessionView 请求失败: \(error.localizedDescription)")
        }
    }

    private static func interpret(
        data: Data,
        response: HTTPURLResponse,
        label: String
    ) -> CueRPCResult {
        let status = response.statusCode
        if status == 401 || status == 403 {
            return .needsAuth("Cue 登录已失效 (HTTP \(status))")
        }
        let parsed: Any?
        if data.isEmpty {
            parsed = NSNull()
        } else {
            parsed = CueJSON.object(from: data)
        }
        if !(200..<300).contains(status) {
            if let object = parsed as? [String: Any] {
                let code = CueJSON.string(object["code"]) ?? ""
                let message = CueJSON.string(object["message"]) ?? ""
                if code == "unauthenticated" || code == "permission_denied" {
                    return .needsAuth(
                        message.isEmpty
                            ? "Cue 认证失效 (\(code))"
                            : "Cue 认证失效: \(message)"
                    )
                }
                return .unavailable(
                    message.isEmpty
                        ? "\(label) 返回 HTTP \(status)"
                        : "\(label): \(message)"
                )
            }
            return .unavailable("\(label) 返回 HTTP \(status)")
        }
        guard let parsed else {
            return .unavailable("\(label) JSON 无效")
        }
        return .ok(parsed)
    }
}

/// 账号卡片上的 Cue 每日与额外积分；协议不可用时保留原来的网页抓取。
@MainActor
enum CueQuotaProtocol {
    static func fetch(profileID: UUID) async -> MuseQuotaOutcome {
        let cookieHeader = await CueHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth
        }
        let token = CueHTTP.token(from: cookieHeader)
        let userInfoResult = await CueProtocol.rpc(
            profileID: profileID,
            method: "user.v1.UserService/UserInfo",
            body: [:],
            cookieHeader: cookieHeader,
            token: token
        )
        let userInfo: [String: Any]
        switch userInfoResult {
        case .needsAuth:
            return .needsAuth
        case .unavailable:
            return .fallback
        case .ok(let value):
            guard let object = value as? [String: Any] else { return .needsAuth }
            let userID = CueJSON.string(object["userId"]) ?? CueJSON.string(object["user_id"])
            guard userID?.isEmpty == false else {
                return .needsAuth
            }
            userInfo = object
        }

        var credits: [String: Any]?
        switch await CueProtocol.rpc(
            profileID: profileID,
            method: "user.v1.UserService/GetAvailableCredits",
            body: [:],
            cookieHeader: cookieHeader,
            token: token
        ) {
        case .ok(let value):
            credits = value as? [String: Any]
        case .needsAuth:
            return .needsAuth
        case .unavailable:
            credits = nil
        }

        var freeQuota: [String: Any]?
        if credits == nil {
            switch await CueProtocol.rpc(
                profileID: profileID,
                method: "user.v1.UserService/GetFreeQuota",
                body: [:],
                cookieHeader: cookieHeader,
                token: token
            ) {
            case .ok(let value):
                freeQuota = value as? [String: Any]
            case .needsAuth:
                return .needsAuth
            case .unavailable:
                freeQuota = nil
            }
        }

        let text = buildQuotaText(
            userInfo: userInfo,
            credits: credits,
            freeQuota: freeQuota
        ) ?? "协议已连接"
        return .success(MuseQuotaInfo(text: text))
    }

    private static func buildQuotaText(
        userInfo: [String: Any],
        credits: [String: Any]?,
        freeQuota: [String: Any]?
    ) -> String? {
        guard let credits else {
            if let freeQuota,
               let left = firstNumber(freeQuota, ["leftQuota", "left_quota"]) {
                let leftInteger = Int64(max(left, 0).rounded())
                if leftInteger <= 0 {
                    return joined(["免费额度", "已用尽（已使用 100%，剩余 0）"])
                }
                return joined(["免费额度", "余 \(leftInteger) 积分"])
            }
            return nil
        }

        let total = firstNumber(credits, ["totalCredits", "total_credits"])
        let refresh = firstNumber(credits, ["refreshCredits", "refresh_credits"])
        let maxRefresh = firstNumber(credits, ["maxRefreshCredits", "max_refresh_credits"])
        let periodic = firstNumber(
            credits,
            ["periodicCredits", "periodic_credits", "proMonthlyCredits", "pro_monthly_credits"]
        )
        let free = firstNumber(credits, ["freeCredits", "free_credits"])
        let addon = firstNumber(
            credits,
            [
                "addonCredits", "addon_credits", "eventCredits", "event_credits",
                "giftCardCredits", "gift_card_credits"
            ]
        )
        let refreshInterval = (CueJSON.string(credits["refreshInterval"])
            ?? CueJSON.string(credits["refresh_interval"]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let membership = (CueJSON.string(userInfo["membershipVersion"])
            ?? CueJSON.string(userInfo["membership_version"]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let capDaily = max(maxRefresh ?? 0, 0)

        if capDaily > 0 {
            let remainingDaily = max(refresh ?? 0, 0)
            let usedPercent = Int(min(max(
                ((max(capDaily - remainingDaily, 0) / capDaily) * 100).rounded(),
                0
            ), 100))
            let remainingInteger = Int64(remainingDaily.rounded())
            let capInteger = Int64(capDaily.rounded())
            let dailyLabel: String
            if refreshInterval == "daily" {
                dailyLabel = "每日积分"
            } else if !membership.isEmpty {
                dailyLabel = "\(membership.uppercased()) 积分"
            } else {
                dailyLabel = "周期积分"
            }
            let extraPool: Double
            if let total {
                extraPool = max(total - remainingDaily, 0)
            } else {
                extraPool = max((free ?? 0) + (periodic ?? 0) + (addon ?? 0), 0)
            }
            let extraInteger = Int64(extraPool.rounded())
            var parts: [String] = [dailyLabel]
            if remainingInteger <= 0 {
                parts.append("已用尽（已使用 100%，剩余 0）")
            } else {
                parts.append("已使用 \(usedPercent)%")
            }
            parts.append("余 \(remainingInteger)/\(capInteger) 积分")
            if extraInteger > 0 {
                parts.append("额外积分")
                parts.append("余 \(extraInteger)")
            }
            if let total {
                parts.append("总可用 \(Int64(total.rounded())) 积分")
            }
            return joined(parts)
        }

        guard total != nil || free != nil || periodic != nil || addon != nil else {
            return nil
        }
        let remainingTotal = max(
            total ?? ((free ?? 0) + (periodic ?? 0) + (addon ?? 0)),
            0
        )
        let remainingInteger = Int64(remainingTotal.rounded())
        let label = membership.isEmpty ? "可用积分" : "\(membership.uppercased()) 积分"
        if remainingInteger <= 0 {
            return joined([label, "已用尽（已使用 100%，剩余 0）"])
        }
        return joined([label, "余 \(remainingInteger) 积分"])
    }

    private static func firstNumber(_ dictionary: [String: Any], _ keys: [String]) -> Double? {
        for key in keys {
            if let number = CueJSON.number(dictionary[key]) { return number }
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
}
