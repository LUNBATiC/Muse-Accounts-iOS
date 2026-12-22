import Foundation

/// 一个工具调用返回给 MCP 客户端的结果：一段文字，和它是不是出错了。
struct MCPServerToolResult {
    let text: String
    let isError: Bool

    static func ok(_ text: String) -> MCPServerToolResult {
        MCPServerToolResult(text: text, isError: false)
    }

    static func error(_ message: String) -> MCPServerToolResult {
        MCPServerToolResult(text: message, isError: true)
    }
}

/// 外部 MCP 客户端能调用的一个工具：名字、说明、参数定义和执行代码。
///
/// 只读取这台手机上保存的账号、用量、群聊与笔记；写入笔记和发送群聊消息才会改动数据。
/// 返回内容里不会带上密码、Cookie 或其他登录数据。
@MainActor
struct MCPServerTool {
    let name: String
    let description: String
    let inputSchema: [String: Any]
    let readOnly: Bool
    let execute: @MainActor ([String: Any]) -> MCPServerToolResult
}

/// 服务端提供的工具：列出账号、读取额度、列出群聊、发送群消息、搜索，以及读取和写入笔记。
@MainActor
enum MCPServerTools {
    /// 外部（MCP 服务）发群聊消息时用这一场群聊，回复说完后留在记录里。
    private static let roomRunner = MuseRoomRunner()

    static let all: [MCPServerTool] = [
        listAccountsTool(),
        readQuotaTool(),
        listRoomThreadsTool(),
        sendRoomMessageTool(),
        searchTool(),
        listNotesTool(),
        readNoteTool(),
        createNoteTool(),
        appendNoteTool()
    ]

    static func tool(named name: String) -> MCPServerTool? {
        all.first { $0.name == name }
    }

    // MARK: - 账号与额度

    private static func listAccountsTool() -> MCPServerTool {
        MCPServerTool(
            name: "list_accounts",
            description: "列出这台手机上保存的账号：名称、工作区、网站、收藏、置顶、归档、需重新登录与用量摘要。可填 query 按名称、工作区或网站筛选。只读，不改动任何账号；不包含密码与 Cookie。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "可选：只看名称、工作区或网站里包含这段文字的账号"
                    ]
                ]
            ],
            readOnly: true,
            execute: { args in
                let query = text("query", in: args)
                let profiles = ProfileStore.readSavedProfiles()
                let matched = query.isEmpty ? profiles : profiles.filter { profile in
                    matches(query, profile.name)
                        || matches(query, profile.group)
                        || matches(query, profile.siteAddress)
                        || matches(query, profile.siteHost)
                }
                let rows = matched.prefix(100).map(accountRow)
                var payload: [String: Any] = [
                    "total": profiles.count,
                    "matched": matched.count,
                    "accounts": rows
                ]
                if matched.count > rows.count {
                    payload["truncated"] = true
                }
                return .ok(jsonText(payload))
            }
        )
    }

    private static func readQuotaTool() -> MCPServerTool {
        MCPServerTool(
            name: "read_quota",
            description: "读取账号已保存的用量／额度记录和更新时间。可以填 account（账号名称、名称的一部分或账号 ID）；不填就返回所有有用量记录的账号。只读；不包含密码与 Cookie。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "account": [
                        "type": "string",
                        "description": "可选：账号名称、名称的一部分或账号 ID"
                    ]
                ]
            ],
            readOnly: true,
            execute: { args in
                let query = text("account", in: args)
                let profiles = ProfileStore.readSavedProfiles()
                if !query.isEmpty {
                    guard let profile = profile(matching: query, in: profiles) else {
                        return .error("没有找到名称包含「\(query)」的账号。")
                    }
                    let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !quota.isEmpty else {
                        return .error("账号「\(profile.name)」还没有用量记录。")
                    }
                    return .ok(jsonText(quotaRow(profile, quota: quota)))
                }
                let withQuota = profiles.filter {
                    !($0.quotaText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                let rows = withQuota.prefix(200).map { profile in
                    quotaRow(
                        profile,
                        quota: profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    )
                }
                var payload: [String: Any] = [
                    "total": withQuota.count,
                    "quotas": rows
                ]
                if withQuota.count > rows.count {
                    payload["truncated"] = true
                }
                return .ok(jsonText(payload))
            }
        )
    }

    // MARK: - 群聊

    private static func listRoomThreadsTool() -> MCPServerTool {
        MCPServerTool(
            name: "list_room_threads",
            description: "列出这台手机上保存过的 AI 群聊：群聊 ID、题目、发言数、更新时间与最后一条发言摘要。可填 limit（默认 20，最多 50）。只读；不包含密码与 Cookie。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "limit": [
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 50,
                        "description": "可选：最多列出多少条群聊，默认 20"
                    ]
                ]
            ],
            readOnly: true,
            execute: { args in
                let limit = min(max(integer("limit", in: args) ?? 20, 1), 50)
                let threads = ChatHistoryDatabase.shared.roomThreadSummaries(limit: limit)
                let rows = threads.map { thread -> [String: Any] in
                    var row: [String: Any] = [
                        "id": thread.id.uuidString,
                        "topic": thread.displayTitle,
                        "turnCount": thread.turnCount,
                        "updatedAt": iso(thread.updatedAt)
                    ]
                    let recent = ChatHistoryDatabase.shared.recentRoomTurns(threadID: thread.id).turns
                    if let last = recent.last {
                        var turn: [String: Any] = [
                            "speaker": last.name,
                            "round": last.round,
                            "text": singleLine(last.text, limit: 200),
                            "at": iso(last.at)
                        ]
                        if last.status != .done {
                            turn["status"] = last.status == .sending ? "sending" : "unconfirmed"
                        }
                        row["lastTurn"] = turn
                    }
                    return row
                }
                return .ok(jsonText([
                    "returned": rows.count,
                    "threads": rows
                ]))
            }
        )
    }

    private static func sendRoomMessageTool() -> MCPServerTool {
        MCPServerTool(
            name: "send_room_message",
            description: "往一条保存过的 AI 群聊发一条主持人消息，请这条群聊已有的成员（账号、外部 AI 或渠道）回答。thread 可以填群聊 ID 或题目的一部分；群聊正在回答时不能发送。会写入本机群聊记录，不改动账号资料。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "thread": [
                        "type": "string",
                        "description": "群聊 ID，或群聊题目的一部分"
                    ],
                    "message": [
                        "type": "string",
                        "description": "要发到群聊里的消息"
                    ]
                ],
                "required": ["thread", "message"]
            ],
            readOnly: false,
            execute: { args in
                let query = text("thread", in: args)
                let message = text("message", in: args)
                guard !query.isEmpty else { return .error("请提供群聊 ID 或群聊题目。") }
                guard !message.isEmpty else { return .error("请提供要发送的消息。") }
                guard let threadID = roomThreadID(matching: query) else {
                    return .error("没有找到匹配「\(query)」的群聊。")
                }
                let profiles = ProfileStore.readSavedProfiles()
                switch roomRunner.sendToSavedThread(message, threadID: threadID, profiles: profiles) {
                case .sent(let threadID, let topic, let memberCount):
                    return .ok(jsonText([
                        "sent": true,
                        "threadID": threadID.uuidString,
                        "topic": topic,
                        "memberCount": memberCount,
                        "message": message,
                        "note": "已发到群聊，成员正在回答；新发言会保存在这条群聊里。"
                    ]))
                case .busy:
                    return .error("这条群聊还在回答，等它说完再发。")
                case .failed(let reason):
                    return .error(reason)
                }
            }
        )
    }

    // MARK: - 搜索

    private static func searchTool() -> MCPServerTool {
        MCPServerTool(
            name: "search",
            description: "在这台手机上搜索账号、笔记和 AI 群聊。账号按名称、备注、工作区和网站匹配；笔记按标题、正文和标签匹配；群聊按题目和发言匹配。返回匹配结果与摘要。只读。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "要搜索的文字"
                    ],
                    "limit": [
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 50,
                        "description": "可选：每类最多返回多少条，默认 10"
                    ]
                ],
                "required": ["query"]
            ],
            readOnly: true,
            execute: { args in
                let query = text("query", in: args)
                guard !query.isEmpty else { return .error("请提供要搜索的文字。") }
                let limit = min(max(integer("limit", in: args) ?? 10, 1), 50)

                let profiles = ProfileStore.readSavedProfiles()
                let matchedAccounts = profiles.filter { profile in
                    matches(query, profile.name)
                        || matches(query, profile.note)
                        || matches(query, profile.group)
                        || matches(query, profile.siteAddress)
                        || matches(query, profile.siteHost)
                }
                let accountRows = matchedAccounts.prefix(limit).map { profile -> [String: Any] in
                    var row: [String: Any] = [
                        "id": profile.id.uuidString,
                        "name": profile.name,
                        "workspace": profile.group,
                        "site": profile.siteHost
                    ]
                    if matches(query, profile.note) {
                        row["noteSnippet"] = singleLine(snippet(profile.note, around: query), limit: 240)
                    }
                    return row
                }

                let notes = NotebookStore.shared.sorted
                let matchedNotes = notes.filter { $0.matches(query) }
                let noteRows = matchedNotes.prefix(limit).map { note -> [String: Any] in
                    var row: [String: Any] = [
                        "id": note.id.uuidString,
                        "title": note.displayTitle,
                        "updatedAt": iso(note.updatedAt)
                    ]
                    if let match = matchSnippet(title: note.title, body: note.body, tags: note.tags, query: query) {
                        row["snippet"] = match
                    }
                    return row
                }

                var roomRows: [[String: Any]] = []
                let threads = ChatHistoryDatabase.shared.roomThreadSummaries(limit: 60)
                for thread in threads {
                    let topicMatches = matches(query, thread.topic) || matches(query, thread.displayTitle)
                    let turns = ChatHistoryDatabase.shared.allRoomTurns(threadID: thread.id) ?? []
                    let matchingTurns = turns.filter { matches(query, $0.text) || matches(query, $0.name) }
                    guard topicMatches || !matchingTurns.isEmpty else { continue }
                    var row: [String: Any] = [
                        "threadID": thread.id.uuidString,
                        "topic": thread.displayTitle,
                        "turnCount": thread.turnCount,
                        "updatedAt": iso(thread.updatedAt)
                    ]
                    let turnRows = matchingTurns.prefix(3).map { turn -> [String: Any] in
                        [
                            "speaker": turn.name,
                            "round": turn.round,
                            "text": singleLine(snippet(turn.text, around: query), limit: 240),
                            "at": iso(turn.at)
                        ]
                    }
                    if !turnRows.isEmpty {
                        row["matchingTurns"] = turnRows
                    }
                    if roomRows.count >= limit { break }
                    roomRows.append(row)
                }

                return .ok(jsonText([
                    "query": query,
                    "accounts": Array(accountRows),
                    "notes": Array(noteRows),
                    "rooms": roomRows,
                    "counts": [
                        "accounts": matchedAccounts.count,
                        "notes": matchedNotes.count,
                        "rooms": roomRows.count
                    ]
                ]))
            }
        )
    }

    // MARK: - 笔记

    private static func listNotesTool() -> MCPServerTool {
        MCPServerTool(
            name: "list_notes",
            description: "列出笔记本里的笔记：笔记 ID、标题、标签、更新时间、是否置顶和正文摘要。可填 query 按标题、正文或标签筛选。只读。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "可选：只看标题、正文或标签里包含这段文字的笔记"
                    ],
                    "limit": [
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 100,
                        "description": "可选：最多列出多少条，默认 40"
                    ]
                ]
            ],
            readOnly: true,
            execute: { args in
                let query = text("query", in: args)
                let limit = min(max(integer("limit", in: args) ?? 40, 1), 100)
                let notes = NotebookStore.shared.sorted
                let matched = query.isEmpty ? notes : notes.filter { $0.matches(query) }
                let rows = matched.prefix(limit).map { note -> [String: Any] in
                    [
                        "id": note.id.uuidString,
                        "title": note.displayTitle,
                        "tags": note.tags,
                        "pinned": note.isPinned,
                        "updatedAt": iso(note.updatedAt),
                        "summary": note.summary
                    ]
                }
                var payload: [String: Any] = [
                    "total": notes.count,
                    "matched": matched.count,
                    "notes": rows
                ]
                if matched.count > rows.count {
                    payload["truncated"] = true
                }
                return .ok(jsonText(payload))
            }
        )
    }

    private static func readNoteTool() -> MCPServerTool {
        MCPServerTool(
            name: "read_note",
            description: "读一条笔记的完整内容：标题、正文、标签、置顶状态和创建／更新时间。可以填笔记 ID、标题或标题的一部分。只读。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "note": [
                        "type": "string",
                        "description": "笔记 ID、标题或标题的一部分"
                    ]
                ],
                "required": ["note"]
            ],
            readOnly: true,
            execute: { args in
                let query = text("note", in: args)
                guard !query.isEmpty else { return .error("请提供笔记标题或笔记 ID。") }
                guard let note = note(matching: query) else {
                    return .error("没有找到匹配「\(query)」的笔记。")
                }
                return .ok(jsonText([
                    "id": note.id.uuidString,
                    "title": note.displayTitle,
                    "body": note.body,
                    "tags": note.tags,
                    "pinned": note.isPinned,
                    "createdAt": iso(note.createdAt),
                    "updatedAt": iso(note.updatedAt)
                ]))
            }
        )
    }

    private static func createNoteTool() -> MCPServerTool {
        MCPServerTool(
            name: "create_note",
            description: "在笔记本里新建一条笔记，写上标题、正文和可选的标签。会写入这台手机上的笔记本；不会改动账号或会话。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "title": [
                        "type": "string",
                        "description": "笔记标题"
                    ],
                    "body": [
                        "type": "string",
                        "description": "笔记正文（Markdown 也可以）"
                    ],
                    "tags": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "可选：标签列表"
                    ]
                ],
                "required": ["title", "body"]
            ],
            readOnly: false,
            execute: { args in
                let title = text("title", in: args)
                let body = text("body", in: args)
                guard !title.isEmpty || !body.isEmpty else {
                    return .error("请提供笔记标题或正文。")
                }
                let tags = tagList(args["tags"])
                let note = NotebookNote(title: title, body: body, tags: tags)
                NotebookStore.shared.insert(note)
                return .ok(jsonText([
                    "created": true,
                    "id": note.id.uuidString,
                    "title": note.displayTitle,
                    "updatedAt": iso(note.updatedAt)
                ]))
            }
        )
    }

    private static func appendNoteTool() -> MCPServerTool {
        MCPServerTool(
            name: "append_note",
            description: "把一段文字追加到已有笔记的正文末尾，不改原标题、标签或账号资料。用笔记 ID、标题或标题的一部分找到那一条；会写入这台手机上的笔记本。",
            inputSchema: [
                "type": "object",
                "properties": [
                    "note": [
                        "type": "string",
                        "description": "笔记 ID、标题或标题的一部分"
                    ],
                    "text": [
                        "type": "string",
                        "description": "要追加到正文末尾的文字"
                    ]
                ],
                "required": ["note", "text"]
            ],
            readOnly: false,
            execute: { args in
                let query = text("note", in: args)
                let addition = text("text", in: args)
                guard !query.isEmpty else { return .error("请提供笔记标题或笔记 ID。") }
                guard !addition.isEmpty else { return .error("请提供要追加的文字。") }
                guard var existing = note(matching: query) else {
                    return .error("没有找到匹配「\(query)」的笔记。")
                }
                let current = existing.body.trimmingCharacters(in: .whitespacesAndNewlines)
                existing.body = current.isEmpty ? addition : existing.body + "\n\n" + addition
                NotebookStore.shared.update(existing)
                let updated = NotebookStore.shared.note(with: existing.id) ?? existing
                return .ok(jsonText([
                    "appended": true,
                    "id": updated.id.uuidString,
                    "title": updated.displayTitle,
                    "updatedAt": iso(updated.updatedAt)
                ]))
            }
        )
    }

    // MARK: - 账号与额度的小工具

    private static func accountRow(_ profile: MuseProfile) -> [String: Any] {
        var row: [String: Any] = [
            "id": profile.id.uuidString,
            "name": profile.name,
            "workspace": profile.group,
            "site": profile.siteAddress,
            "siteHost": profile.siteHost,
            "favorite": profile.isFavorite,
            "pinned": profile.pinnedAt != nil,
            "archived": profile.isArchived,
            "needsReLogin": profile.needsReLogin,
            "hasBeenOpened": profile.hasBeenOpened
        ]
        if let last = profile.lastOpenedAt {
            row["lastOpenedAt"] = iso(last)
        }
        let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !quota.isEmpty {
            row["quota"] = quota
            if let updated = profile.quotaUpdatedAt {
                row["quotaUpdatedAt"] = iso(updated)
            }
        }
        return row
    }

    private static func quotaRow(_ profile: MuseProfile, quota: String) -> [String: Any] {
        var row: [String: Any] = [
            "account": profile.name,
            "accountID": profile.id.uuidString,
            "quota": quota
        ]
        if let updated = profile.quotaUpdatedAt {
            row["updatedAt"] = iso(updated)
        }
        return row
    }

    private static func profile(matching query: String, in profiles: [MuseProfile]) -> MuseProfile? {
        if let id = UUID(uuidString: query),
           let exact = profiles.first(where: { $0.id == id }) {
            return exact
        }
        if let exact = profiles.first(where: { $0.name == query }) {
            return exact
        }
        return profiles
            .filter { matches(query, $0.name) }
            .sorted { $0.name.count < $1.name.count }
            .first
    }

    // MARK: - 笔记的小工具

    private static func note(matching query: String) -> NotebookNote? {
        let notes = NotebookStore.shared.sorted
        if let id = UUID(uuidString: query),
           let exact = notes.first(where: { $0.id == id }) {
            return exact
        }
        if let exact = notes.first(where: { $0.title == query || $0.displayTitle == query }) {
            return exact
        }
        let matched = notes.filter {
            matches(query, $0.displayTitle) || matches(query, $0.title) || $0.matches(query)
        }
        return matched.sorted { $0.updatedAt > $1.updatedAt }.first
    }

    private static func roomThreadID(matching query: String) -> UUID? {
        if let id = UUID(uuidString: query),
           ChatHistoryDatabase.shared.roomThreadTopic(id: id) != nil {
            return id
        }
        let threads = ChatHistoryDatabase.shared.roomThreadSummaries(limit: 200)
        if let exact = threads.first(where: { $0.topic == query }) {
            return exact.id
        }
        return threads
            .filter { matches(query, $0.topic) || matches(query, $0.displayTitle) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first?
            .id
    }

    // MARK: - 文字与 JSON

    private static func text(_ key: String, in args: [String: Any]) -> String {
        if let value = args[key] as? String {
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let number = args[key] as? NSNumber {
            return number.stringValue
        }
        return ""
    }

    private static func integer(_ key: String, in args: [String: Any]) -> Int? {
        if let number = args[key] as? NSNumber {
            return number.intValue
        }
        if let value = args[key] as? String {
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func tagList(_ raw: Any?) -> [String] {
        var tags: [String] = []
        if let list = raw as? [Any] {
            for item in list {
                let value = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !value.isEmpty { tags.append(String(value.prefix(32))) }
            }
        } else if let single = raw as? String {
            for part in single.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" }) {
                let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { tags.append(String(value.prefix(32))) }
            }
        }
        var seen: Set<String> = []
        return tags.filter { seen.insert($0).inserted }
    }

    private static func matches(_ query: String, _ candidate: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return candidate.range(of: query, options: options) != nil
    }

    private static func singleLine(_ text: String, limit: Int) -> String {
        let flattened = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flattened.prefix(limit))
    }

    private static func snippet(_ text: String, around query: String, radius: Int = 60) -> String {
        let clean = singleLine(text, limit: 4000)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        guard let range = clean.range(of: query, options: options) else {
            return String(clean.prefix(radius * 2))
        }
        let start = clean.index(range.lowerBound, offsetBy: -radius, limitedBy: clean.startIndex) ?? clean.startIndex
        let end = clean.index(range.upperBound, offsetBy: radius, limitedBy: clean.endIndex) ?? clean.endIndex
        let prefix = start > clean.startIndex ? "…" : ""
        let suffix = end < clean.endIndex ? "…" : ""
        return prefix + clean[start..<end] + suffix
    }

    private static func matchSnippet(
        title: String,
        body: String,
        tags: [String],
        query: String
    ) -> String? {
        if matches(query, title) {
            return singleLine(title, limit: 160)
        }
        if matches(query, body) {
            return singleLine(snippet(body, around: query), limit: 240)
        }
        if let tag = tags.first(where: { matches(query, $0) }) {
            return "标签：\(tag)"
        }
        return nil
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func iso(_ date: Date) -> String {
        isoFormatter.string(from: date)
    }

    private static func jsonText(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
