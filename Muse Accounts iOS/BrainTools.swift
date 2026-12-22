import Foundation

/// 内置大脑能调用的一个工具：给模型的说明、参数和真正执行的那段代码。
///
/// `readOnly` 为 true 的工具直接执行；写入笔记之类的工具先问过用户才会执行。
@MainActor
struct BrainTool {
    let wireName: String
    let title: String
    let summary: String
    let parameters: [String: Any]
    let readOnly: Bool
    let execute: @MainActor (String) async -> String

    /// 发给 /chat/completions 的工具定义（OpenAI 兼容的 function 形状）。
    var wireJSON: [String: Any] {
        [
            "type": "function",
            "function": [
                "name": wireName,
                "description": summary,
                "parameters": parameters
            ]
        ]
    }
}

/// 内置工具：账号、额度、群聊和笔记。只读工具直接读本机保存的数据；
/// 写笔记的工具只在这里被调用时写，而且调用前已经由大脑问过用户。
@MainActor
enum BrainToolCatalog {
    private static let maxResultLength = 6000

    static func builtinTools() -> [BrainTool] {
        [
            listAccountsTool(),
            readAccountTool(),
            readQuotaTool(),
            listRoomThreadsTool(),
            readRoomThreadTool(),
            listNotesTool(),
            readNoteTool(),
            createNoteTool(),
            appendNoteTool()
        ] + WebToolCatalog.tools()
    }

    // MARK: 账号与额度

    private static func listAccountsTool() -> BrainTool {
        BrainTool(
            wireName: "list_accounts",
            title: "列出账号",
            summary: "列出这台手机上保存的账号：名称、工作区、网站、收藏与归档状态和用量摘要。只读，不会改动任何账号。",
            parameters: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "可选：只看名称、工作区或网站里包含这段文字的账号"
                    ]
                ]
            ],
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let query = text("query", in: args)
                let profiles = ProfileStore.readSavedProfiles()
                let matched = profiles.filter { profile in
                    guard !query.isEmpty else { return true }
                    return matches(query, profile.name)
                        || matches(query, profile.group)
                        || matches(query, profile.siteAddress)
                }
                guard !matched.isEmpty else {
                    return profiles.isEmpty
                        ? "这台手机上还没有保存的账号。"
                        : "没有找到包含「\(query)」的账号。"
                }
                let lines = matched.prefix(40).map { profile -> String in
                    var bits: [String] = []
                    let workspace = profile.group.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !workspace.isEmpty { bits.append("工作区：\(workspace)") }
                    bits.append("网站：\(siteHost(profile.siteAddress))")
                    if profile.isFavorite { bits.append("收藏") }
                    if profile.isArchived { bits.append("已归档") }
                    if let quota = profile.quotaText, !quota.isEmpty {
                        bits.append("用量：\(quota)")
                    }
                    return "- \(profile.name)（\(bits.joined(separator: "；"))）"
                }
                let rest = matched.count > 40
                    ? "\n…还有 \(matched.count - 40) 个账号，可以用 query 缩小范围。"
                    : ""
                return clipped("共 \(matched.count) 个账号：\n" + lines.joined(separator: "\n") + rest)
            }
        )
    }

    private static func readAccountTool() -> BrainTool {
        BrainTool(
            wireName: "read_account",
            title: "查看账号",
            summary: "读一个账号的详细资料：工作区、网站、收藏、归档、备注、用量和缓存的最新消息。只读。",
            parameters: [
                "type": "object",
                "properties": [
                    "name": [
                        "type": "string",
                        "description": "账号名称，也可以是名称的一部分"
                    ]
                ],
                "required": ["name"]
            ],
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let query = text("name", in: args)
                guard !query.isEmpty else { return "请提供账号名。" }
                guard let profile = profile(named: query) else {
                    return "没有找到名称包含「\(query)」的账号。"
                }
                var lines: [String] = []
                lines.append("账号：\(profile.name)")
                let workspace = profile.group.trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append("工作区：\(workspace.isEmpty ? "（未分组）" : workspace)")
                lines.append("网站：\(profile.siteAddress)")
                lines.append("收藏：\(profile.isFavorite ? "是" : "否")")
                lines.append("归档：\(profile.isArchived ? "是" : "否")")
                if profile.needsReLogin { lines.append("状态：需要重新登录") }
                let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append("备注：\(note.isEmpty ? "（没有备注）" : String(note.prefix(1200)))")
                if let quota = profile.quotaText, !quota.isEmpty {
                    let when = profile.quotaUpdatedAt.map { "（更新于 \(dateText($0))）" } ?? ""
                    lines.append("用量：\(quota)\(when)")
                } else {
                    lines.append("用量：（还没有用量记录）")
                }
                if let preview = profile.latestMessagePreview?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !preview.isEmpty {
                    let when = profile.latestMessagePreviewUpdatedAt
                        .map { "（更新于 \(dateText($0))）" } ?? ""
                    lines.append("最近消息：\(String(preview.prefix(800)))\(when)")
                }
                return clipped(lines.joined(separator: "\n"))
            }
        )
    }

    private static func readQuotaTool() -> BrainTool {
        BrainTool(
            wireName: "read_quota",
            title: "读取额度",
            summary: "读一个账号已保存的用量／额度记录；不填账号就读所有有记录的账号。只读。",
            parameters: [
                "type": "object",
                "properties": [
                    "name": [
                        "type": "string",
                        "description": "可选：账号名称或名称的一部分"
                    ]
                ]
            ],
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let query = text("name", in: args)
                if !query.isEmpty {
                    guard let profile = profile(named: query) else {
                        return "没有找到名称包含「\(query)」的账号。"
                    }
                    guard let quota = profile.quotaText, !quota.isEmpty else {
                        return "账号「\(profile.name)」还没有用量记录。"
                    }
                    let when = profile.quotaUpdatedAt.map { "（更新于 \(dateText($0))）" } ?? ""
                    return "\(profile.name)：\(quota)\(when)"
                }
                let profiles = ProfileStore.readSavedProfiles().filter {
                    guard let quota = $0.quotaText else { return false }
                    return !quota.isEmpty
                }
                guard !profiles.isEmpty else {
                    return "还没有任何账号读到用量记录。"
                }
                let lines = profiles.prefix(40).map { profile -> String in
                    let quota = profile.quotaText ?? ""
                    let when = profile.quotaUpdatedAt.map { "（更新于 \(dateText($0))）" } ?? ""
                    return "- \(profile.name)：\(quota)\(when)"
                }
                return clipped(lines.joined(separator: "\n"))
            }
        )
    }

    // MARK: 群聊

    private static func listRoomThreadsTool() -> BrainTool {
        BrainTool(
            wireName: "list_room_threads",
            title: "列出群聊记录",
            summary: "列出这台手机上保存过的 AI 群聊话题、发言数和更新时间。只读。",
            parameters: [
                "type": "object",
                "properties": [:]
            ],
            readOnly: true,
            execute: { _ in
                let threads = ChatHistoryDatabase.shared.roomThreadSummaries(limit: 20)
                guard !threads.isEmpty else {
                    return "还没有保存过的群聊记录。"
                }
                let lines = threads.map { thread -> String in
                    "- \(thread.displayTitle)（\(thread.turnCount) 条发言，更新于 \(dateText(thread.updatedAt))；群聊 ID：\(thread.id.uuidString)）"
                }
                return clipped(lines.joined(separator: "\n"))
            }
        )
    }

    private static func readRoomThreadTool() -> BrainTool {
        BrainTool(
            wireName: "read_room_thread",
            title: "读取群聊发言",
            summary: "读一条群聊的发言和续聊结论；可以填群聊题目的一部分，也可以填群聊 ID。只读。",
            parameters: [
                "type": "object",
                "properties": [
                    "thread": [
                        "type": "string",
                        "description": "群聊题目的一部分，或群聊 ID"
                    ]
                ],
                "required": ["thread"]
            ],
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let query = text("thread", in: args)
                guard !query.isEmpty else { return "请提供群聊题目或群聊 ID。" }
                guard let threadID = roomThreadID(matching: query) else {
                    return "没有找到包含「\(query)」的群聊记录。"
                }
                let topic = ChatHistoryDatabase.shared.roomThreadTopic(id: threadID) ?? "群聊"
                let turns = ChatHistoryDatabase.shared.allRoomTurns(threadID: threadID) ?? []
                var lines: [String] = []
                lines.append("群聊：\(topic)（\(turns.count) 条发言）")
                let context = RoomContextStorage.load(threadID: threadID)
                let conclusions = context.conclusions.trimmingCharacters(in: .whitespacesAndNewlines)
                if !conclusions.isEmpty {
                    lines.append("")
                    lines.append("续聊结论：")
                    lines.append(String(conclusions.prefix(1500)))
                }
                guard !turns.isEmpty else {
                    lines.append("（这条群聊还没有发言）")
                    return clipped(lines.joined(separator: "\n"))
                }
                let shown = turns.suffix(30)
                if turns.count > shown.count {
                    lines.append("（只列出最后 \(shown.count) 条发言）")
                }
                for turn in shown {
                    lines.append("")
                    let mark = turn.status == .unconfirmed ? "（未确认）" : ""
                    lines.append("## 第 \(turn.round) 轮 · \(turn.name)\(mark) · \(dateText(turn.at))")
                    let body = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    lines.append(body.isEmpty ? "（没有内容）" : String(body.prefix(700)))
                }
                return clipped(lines.joined(separator: "\n"))
            }
        )
    }

    // MARK: 笔记

    private static func listNotesTool() -> BrainTool {
        BrainTool(
            wireName: "list_notes",
            title: "列出笔记",
            summary: "列出笔记本里的笔记：标题、标签和更新时间，可按文字筛选。只读。",
            parameters: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "可选：只列出标题、正文或标签里包含这段文字的笔记"
                    ]
                ]
            ],
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let query = text("query", in: args)
                let notes = NotebookStore.shared.sorted
                let matched = query.isEmpty ? notes : notes.filter { $0.matches(query) }
                guard !matched.isEmpty else {
                    return notes.isEmpty ? "笔记本里还没有笔记。" : "没有找到包含「\(query)」的笔记。"
                }
                let lines = matched.prefix(40).map { note -> String in
                    var bits: [String] = ["笔记 ID：\(note.id.uuidString)"]
                    if !note.tags.isEmpty { bits.append("标签：\(note.tags.joined(separator: "、"))") }
                    bits.append("更新于 \(dateText(note.updatedAt))")
                    return "- \(note.displayTitle)（\(bits.joined(separator: "；"))）"
                }
                let rest = matched.count > 40
                    ? "\n…还有 \(matched.count - 40) 条笔记，可以用 query 缩小范围。"
                    : ""
                return clipped("共 \(matched.count) 条笔记：\n" + lines.joined(separator: "\n") + rest)
            }
        )
    }

    private static func readNoteTool() -> BrainTool {
        BrainTool(
            wireName: "read_note",
            title: "读取笔记",
            summary: "读一条笔记的标题、标签和正文；可以填标题、标题的一部分或笔记 ID。只读。",
            parameters: [
                "type": "object",
                "properties": [
                    "note": [
                        "type": "string",
                        "description": "笔记标题、标题的一部分，或笔记 ID"
                    ]
                ],
                "required": ["note"]
            ],
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let query = text("note", in: args)
                guard !query.isEmpty else { return "请提供笔记标题或笔记 ID。" }
                guard let note = note(matching: query) else {
                    return "没有找到匹配「\(query)」的笔记。"
                }
                var lines: [String] = []
                lines.append("标题：\(note.displayTitle)")
                lines.append("笔记 ID：\(note.id.uuidString)")
                if !note.tags.isEmpty {
                    lines.append("标签：\(note.tags.joined(separator: "、"))")
                }
                lines.append("更新于：\(dateText(note.updatedAt))")
                lines.append("")
                let body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append(body.isEmpty ? "（没有正文）" : String(body.prefix(5000)))
                return clipped(lines.joined(separator: "\n"))
            }
        )
    }

    private static func createNoteTool() -> BrainTool {
        BrainTool(
            wireName: "create_note",
            title: "新建笔记",
            summary: "在笔记本里新建一条笔记，写上标题、正文和可选的标签。会写入本机，执行前会请用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "笔记标题"],
                    "body": ["type": "string", "description": "笔记正文（Markdown 也可以）"],
                    "tags": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "可选：标签列表"
                    ]
                ],
                "required": ["title", "body"]
            ],
            readOnly: false,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let title = text("title", in: args)
                let body = text("body", in: args)
                guard !title.isEmpty else { return "请提供笔记标题。" }
                guard !body.isEmpty else { return "请提供笔记正文。" }
                let tags = tagList(args["tags"])
                let note = NotebookNote(title: title, body: body, tags: tags)
                NotebookStore.shared.insert(note)
                return "已新建笔记「\(note.displayTitle)」（笔记 ID：\(note.id.uuidString)）。"
            }
        )
    }

    private static func appendNoteTool() -> BrainTool {
        BrainTool(
            wireName: "append_note",
            title: "追加笔记",
            summary: "把一段文字追加到已有笔记的正文末尾；填标题或笔记 ID 找到那一条。会写入本机，执行前会请用户确认。",
            parameters: [
                "type": "object",
                "properties": [
                    "note": [
                        "type": "string",
                        "description": "笔记标题、标题的一部分，或笔记 ID"
                    ],
                    "text": ["type": "string", "description": "要追加到正文末尾的文字"]
                ],
                "required": ["note", "text"]
            ],
            readOnly: false,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let query = text("note", in: args)
                let addition = text("text", in: args)
                guard !query.isEmpty else { return "请提供笔记标题或笔记 ID。" }
                guard !addition.isEmpty else { return "请提供要追加的文字。" }
                guard let existing = note(matching: query) else {
                    return "没有找到匹配「\(query)」的笔记。"
                }
                var updated = existing
                let current = updated.body.trimmingCharacters(in: .whitespacesAndNewlines)
                updated.body = current.isEmpty ? addition : updated.body + "\n\n" + addition
                NotebookStore.shared.update(updated)
                return "已把文字追加到笔记「\(existing.displayTitle)」。"
            }
        )
    }

    // MARK: 小工具

    private static func arguments(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    private static func text(_ key: String, in args: [String: Any]) -> String {
        if let value = args[key] as? String {
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let number = args[key] as? NSNumber {
            return number.stringValue
        }
        return ""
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

    private static func profile(named query: String) -> MuseProfile? {
        let profiles = ProfileStore.readSavedProfiles()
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
            .filter { matches(query, $0.topic) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first?
            .id
    }

    private static func siteHost(_ address: String) -> String {
        if let host = URL(string: address)?.host, !host.isEmpty {
            return host
        }
        return address
    }

    private static func dateText(_ date: Date) -> String {
        AppTimeFormat.fullDateTime.string(from: date)
    }

    private static func clipped(_ text: String) -> String {
        guard text.count > maxResultLength else { return text }
        return String(text.prefix(maxResultLength)) + "\n…（后面太长，已截断）"
    }
}
