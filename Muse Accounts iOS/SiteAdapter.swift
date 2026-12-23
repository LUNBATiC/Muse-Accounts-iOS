import Foundation

/// How one site's chat page is read: which selectors hold messages, which hold the
/// assistant's reply, and which words are only a passing status rather than a message.
///
/// Built-in presets cover Muse and the common AI sites; a user can override any of them
/// (or add a new one) with a small JSON file, so a site the app has never seen can still
/// show a latest-message preview.
struct SiteAdapter: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    /// Hosts this adapter applies to, e.g. `muse.ai` or `*.example.com`; `*` matches any.
    var hostPatterns: [String]
    /// Containers that hold a whole conversation, used when no assistant selector matches.
    var messageSelectors: [String]
    /// Elements that hold one assistant reply; the last visible one is the newest message.
    var assistantSelectors: [String]
    /// Status words that are not real messages ("正在搜索…", "Thinking…"), so a card never
    /// shows a spinner as if it were the message.
    var transientWords: [String]
    /// 输入框：多 AI 群聊替用户把话填进去的地方。
    var inputSelectors: [String]
    /// 发送按钮：填好文字后点它；找不到时退回回车键。
    var sendSelectors: [String]

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case hostPatterns
        case messageSelectors
        case assistantSelectors
        case transientWords
        case inputSelectors
        case sendSelectors
    }

    init(
        id: String,
        name: String,
        hostPatterns: [String],
        messageSelectors: [String],
        assistantSelectors: [String],
        transientWords: [String] = [],
        inputSelectors: [String] = SiteAdapter.defaultInputSelectors,
        sendSelectors: [String] = SiteAdapter.defaultSendSelectors
    ) {
        self.id = id
        self.name = name
        self.hostPatterns = hostPatterns
        self.messageSelectors = messageSelectors
        self.assistantSelectors = assistantSelectors
        self.transientWords = transientWords
        self.inputSelectors = inputSelectors
        self.sendSelectors = sendSelectors
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        hostPatterns = try container.decodeIfPresent([String].self, forKey: .hostPatterns) ?? []
        messageSelectors = try container.decodeIfPresent([String].self, forKey: .messageSelectors) ?? []
        assistantSelectors = try container.decodeIfPresent([String].self, forKey: .assistantSelectors) ?? []
        transientWords = try container.decodeIfPresent([String].self, forKey: .transientWords) ?? []
        inputSelectors = try container.decodeIfPresent([String].self, forKey: .inputSelectors)
            ?? SiteAdapter.defaultInputSelectors
        sendSelectors = try container.decodeIfPresent([String].self, forKey: .sendSelectors)
            ?? SiteAdapter.defaultSendSelectors
    }

    /// 各站输入框的共同写法：contenteditable 或 textarea 的富文本输入。
    static let defaultInputSelectors = [
        "textarea[placeholder]",
        "div[contenteditable='true'][role='textbox']",
        "[contenteditable='true'][data-lexical-editor='true']",
        "div[contenteditable='true']",
        "textarea"
    ]

    /// 发送按钮：先找带 send 标记的，再找 aria-label 是发送的。
    static let defaultSendSelectors = [
        "button[data-testid*='send' i]",
        "button[aria-label*='发送' i]",
        "button[aria-label*='send' i]",
        "button[id*='send' i]",
        "button[class*='send' i]"
    ]

    /// True when this adapter's host patterns name the given host.
    func matches(host: String) -> Bool {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanHost.isEmpty else { return false }
        for raw in hostPatterns {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if pattern.isEmpty { continue }
            if pattern == "*" { return true }
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(2))
                if cleanHost == suffix || cleanHost.hasSuffix(".\(suffix)") { return true }
            } else if cleanHost == pattern {
                return true
            }
        }
        return false
    }
}

extension SiteAdapter {
    static let muse = SiteAdapter(
        id: "muse",
        name: "Muse · Meta",
        hostPatterns: ["muse.ai", "*.muse.ai"],
        messageSelectors: [
            "[data-message-author-role]",
            "[data-message-id]",
            "[data-message-content]",
            "[data-testid*='conversation-turn' i]",
            "[data-testid*='message-content' i]",
            "[class*='chat-message' i]",
            "[class*='message-content' i]",
            "[class*='message' i]"
        ],
        assistantSelectors: [
            "[data-message-author-role='assistant']",
            "[data-testid*='assistant' i]"
        ],
        transientWords: [
            "正在预热", "预热中", "空闲中", "已连接", "连接中", "正在连接",
            "仍在发送中", "发送中", "努力工作中", "工作中", "努力思考中",
            "检索中", "正在检索", "正在回复", "回复中", "正在分析", "分析中",
            "正在查询", "查询中", "正在处理", "处理中", "正在生成", "生成中",
            "正在准备", "准备中", "搜索中", "正在搜索", "正在搜索网页", "正在联网搜索",
            "Researching channels", "Researching", "Searching", "加载中", "待命中"
        ]
    )

    static let hark = SiteAdapter(
        id: "hark",
        name: "Hark",
        hostPatterns: ["app.hark.com", "*.hark.com", "hark.com"],
        messageSelectors: ["[data-testid='message-list']", "main", "[role='main']"],
        assistantSelectors: [
            "[data-message-author-role='assistant']",
            "[data-testid*='assistant' i]"
        ],
        transientWords: ["已阅读", "给 Hark 发消息", "正在搜索网页", "正在搜索", "搜索中", "正在思考", "思考中"]
    )

    static let cue = SiteAdapter(
        id: "cue",
        name: "Cue · Manus",
        hostPatterns: ["cue.im", "*.cue.im", "manus.im", "*.manus.im"],
        messageSelectors: ["main", "[role='main']"],
        assistantSelectors: [
            "[data-message-author-role='assistant']",
            "[data-testid*='assistant' i]"
        ],
        transientWords: ["Cue", "Manus", "Thinking", "Working", "正在思考", "思考中"]
    )

    static let chatGPT = SiteAdapter(
        id: "chatgpt",
        name: "ChatGPT · Dot",
        hostPatterns: ["chatgpt.com", "*.chatgpt.com", "chat.openai.com"],
        messageSelectors: ["main", "[role='main']"],
        assistantSelectors: [
            "[data-message-author-role='assistant']",
            "[data-testid*='conversation-turn' i]"
        ],
        transientWords: ["Thinking", "Working", "Searching", "正在思考"],
        inputSelectors: [
            "div[contenteditable='true'][id='prompt-textarea']",
            "div[contenteditable='true']",
            "textarea"
        ],
        sendSelectors: [
            "button[data-testid='send-button']",
            "button[aria-label*='Send' i]",
            "button[aria-label*='发送' i]"
        ]
    )

    static let doubao = SiteAdapter(
        id: "doubao",
        name: "小豆 · 豆包",
        hostPatterns: ["doubao.com", "*.doubao.com"],
        messageSelectors: ["main", "[role='main']", "[class*='chat' i]"],
        assistantSelectors: [
            "[data-message-author-role='assistant']",
            "[data-role='assistant']",
            "[class*='assistant' i]"
        ],
        transientWords: ["正在思考", "思考中", "正在生成", "生成中"],
        inputSelectors: [
            "textarea[data-testid='chat_input_input']",
            "div[contenteditable='true'][role='textbox']",
            "textarea"
        ],
        sendSelectors: [
            "button[data-testid='chat_input_send_button']",
            "button[aria-label*='发送' i]"
        ]
    )

    /// The fallback: broad selectors that fit most chat pages closely enough to read.
    static let generic = SiteAdapter(
        id: "generic",
        name: "通用",
        hostPatterns: ["*"],
        messageSelectors: [
            "[data-testid*='chat-messages' i]",
            "[data-testid*='message-feed' i]",
            "[data-testid='message-list']",
            "main",
            "[role='main']"
        ],
        assistantSelectors: [
            "[data-message-author-role='assistant']",
            "[data-role='assistant']",
            "[data-testid*='assistant' i]",
            "[class*='assistant' i]"
        ],
        transientWords: []
    )

    static let builtins: [SiteAdapter] = [muse, hark, cue, chatGPT, doubao, generic]

    /// Sites offered in the add/edit dialog, with the address each one opens.
    static let sitePresets: [(name: String, address: String)] = [
        ("Muse", MuseSite.defaultAddress),
        ("Hark", "https://app.hark.com/"),
        ("Cue · Manus", "https://cue.im/"),
        ("小豆 · 豆包", "https://www.doubao.com/"),
        ("ChatGPT · Dot", "https://chatgpt.com/"),
        ("Grok", "https://x.com/i/chat"),
        ("Instinct", "https://app.instinct.com/"),
        ("Gemini", "https://gemini.google.com/"),
        ("Claude", "https://claude.ai/"),
        ("Kimi", "https://www.kimi.com/")
    ]
}

// MARK: - User overrides

extension SiteAdapter {
    /// Where a user's adapter overrides are kept, next to the other local data.
    static var overridesURL: URL {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MuseAccounts", isDirectory: true)
        return directory.appendingPathComponent("site-adapters.json")
    }

    /// The overrides as written on disk, or an empty list when there are none.
    static func overrides() -> [SiteAdapter] {
        guard let data = try? Data(contentsOf: overridesURL) else { return [] }
        return decodeOverrides(data) ?? []
    }

    static func decodeOverrides(_ data: Data) -> [SiteAdapter]? {
        if let list = try? JSONDecoder().decode([SiteAdapter].self, from: data) {
            return list.filter { !$0.id.isEmpty && !$0.name.isEmpty && !$0.hostPatterns.isEmpty }
        }
        // A file wrapped as { "adapters": [...] } is accepted too.
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = object["adapters"],
           let nested = try? JSONSerialization.data(withJSONObject: raw),
           let list = try? JSONDecoder().decode([SiteAdapter].self, from: nested) {
            return list.filter { !$0.id.isEmpty && !$0.name.isEmpty && !$0.hostPatterns.isEmpty }
        }
        return nil
    }

    /// The file's text, so the settings editor can show it as it is.
    static func overridesJSON() -> String {
        guard let data = try? Data(contentsOf: overridesURL),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    static func saveOverrides(_ list: [SiteAdapter]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(list)
        let directory = overridesURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: overridesURL, options: [.atomic, .completeFileProtection])
    }

    /// Saves the editor's JSON after checking it, so a typo never silently disables capture.
    static func saveOverrides(json: String) throws {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            resetOverrides()
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw SiteAdapterError.invalidJSON
        }
        guard let list = decodeOverrides(data) else {
            throw SiteAdapterError.invalidJSON
        }
        try saveOverrides(list)
    }

    static func resetOverrides() {
        try? FileManager.default.removeItem(at: overridesURL)
    }

    /// Built-in presets with the user's overrides replacing or adding to them.
    static func effective() -> [SiteAdapter] {
        var result = builtins
        for override in overrides() {
            if let index = result.firstIndex(where: { $0.id == override.id }) {
                result[index] = override
            } else if let genericIndex = result.firstIndex(where: { $0.id == "generic" }) {
                result.insert(override, at: genericIndex)
            } else {
                result.append(override)
            }
        }
        return result
    }

    /// The adapter for a host, falling back to the generic one.
    static func forHost(_ host: String) -> SiteAdapter {
        let adapters = effective()
        for adapter in adapters where adapter.id != "generic" {
            if adapter.matches(host: host) { return adapter }
        }
        return adapters.first(where: { $0.id == "generic" }) ?? generic
    }

    /// The adapter used to read an address's page.
    static func forAddress(_ address: String) -> SiteAdapter {
        forHost(MuseSite.host(of: address))
    }
}

enum SiteAdapterError: LocalizedError {
    case invalidJSON

    var errorDescription: String? {
        "站点适配规则格式不正确：需要包含 id、name、hostPatterns 的 JSON 数组。"
    }
}
