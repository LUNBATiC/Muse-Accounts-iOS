import Foundation

struct MuseProfile: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var note: String
    var group: String
    var isFavorite: Bool
    var hasBeenOpened: Bool
    var lastOpenedAt: Date?
    var avatarData: Data?
    var latestMessagePreview: String?
    var latestMessagePreviewUpdatedAt: Date?
    var isMessagePreviewHidden: Bool
    var siteAddress: String
    var pinnedAt: Date?
    var isArchived: Bool
    /// Set when the account's Muse page went back to its sign-in page, so the
    /// card can ask for a fresh sign-in without clearing the saved session.
    var needsReLogin: Bool
    /// 停在的登录页地址；只有标记为需重新登录且知道停在哪一页时才有。
    var loginPageAddress: String?

    /// 页面上读到的额度／用量那一行，例如「已使用 42%」；读不到时为空。
    var quotaText: String?
    var quotaUpdatedAt: Date?
    /// Cue / Manus 的官方 Agent 与本地保存的自定义角色。
    var cueAgents: [CueAgentProfile]
    /// 当前选中的 Cue Agent / 自定义角色。
    var activeCueAgentUID: String?
    /// 这个账号网页使用的时区（例如 Asia/Shanghai）；为空时保持现在的行为。
    var webTimeZone: String
    /// 这个账号网页使用的语言（例如 zh-CN）；为空时保持现在的行为。
    var webLanguage: String
    /// 这个账号网页的浏览器标识（User-Agent）；为空时使用网页视图默认。
    var webUserAgent: String

    init(
        id: UUID = UUID(),
        name: String,
        note: String = "",
        group: String = "",
        isFavorite: Bool = false,
        hasBeenOpened: Bool = false,
        lastOpenedAt: Date? = nil,
        avatarData: Data? = nil,
        latestMessagePreview: String? = nil,
        latestMessagePreviewUpdatedAt: Date? = nil,
        isMessagePreviewHidden: Bool = false,
        siteAddress: String = MuseSite.defaultAddress,
        pinnedAt: Date? = nil,
        isArchived: Bool = false,
        needsReLogin: Bool = false,
        loginPageAddress: String? = nil,
        quotaText: String? = nil,
        quotaUpdatedAt: Date? = nil,
        cueAgents: [CueAgentProfile] = [],
        activeCueAgentUID: String? = nil,
        webTimeZone: String = "",
        webLanguage: String = "",
        webUserAgent: String = ""
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.group = group
        self.isFavorite = isFavorite
        self.hasBeenOpened = hasBeenOpened
        self.lastOpenedAt = lastOpenedAt
        self.avatarData = avatarData
        self.latestMessagePreview = latestMessagePreview
        self.latestMessagePreviewUpdatedAt = latestMessagePreviewUpdatedAt
        self.isMessagePreviewHidden = isMessagePreviewHidden
        self.siteAddress = MuseSite.validated(siteAddress) ?? MuseSite.defaultAddress
        self.pinnedAt = pinnedAt
        self.isArchived = isArchived
        self.needsReLogin = needsReLogin
        self.loginPageAddress = loginPageAddress
        self.quotaText = quotaText
        self.quotaUpdatedAt = quotaUpdatedAt
        self.cueAgents = cueAgents
        self.activeCueAgentUID = activeCueAgentUID
        self.webTimeZone = ProfileWebIdentity.normalizedTimeZone(webTimeZone)
        self.webLanguage = ProfileWebIdentity.normalizedLanguage(webLanguage)
        self.webUserAgent = ProfileWebIdentity.normalizedUserAgent(webUserAgent)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case note
        case group
        case isFavorite
        case hasBeenOpened
        case lastOpenedAt
        case avatarData
        case latestMessagePreview
        case latestMessagePreviewUpdatedAt
        case isMessagePreviewHidden
        case siteAddress
        case pinnedAt
        case isArchived
        case needsReLogin
        case loginPageAddress
        case quotaText
        case quotaUpdatedAt
        case cueAgents
        case activeCueAgentUID
        case webTimeZone
        case webLanguage
        case webUserAgent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        note = try container.decode(String.self, forKey: .note)
        group = try container.decode(String.self, forKey: .group)
        isFavorite = try container.decode(Bool.self, forKey: .isFavorite)
        hasBeenOpened = try container.decode(Bool.self, forKey: .hasBeenOpened)
        lastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        avatarData = try container.decodeIfPresent(Data.self, forKey: .avatarData)
        latestMessagePreview = try container.decodeIfPresent(String.self, forKey: .latestMessagePreview)
        latestMessagePreviewUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .latestMessagePreviewUpdatedAt)
        isMessagePreviewHidden = try container.decodeIfPresent(Bool.self, forKey: .isMessagePreviewHidden) ?? false
        let storedSite = try container.decodeIfPresent(String.self, forKey: .siteAddress) ?? ""
        siteAddress = MuseSite.validated(storedSite) ?? MuseSite.defaultAddress
        pinnedAt = try container.decodeIfPresent(Date.self, forKey: .pinnedAt)
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        needsReLogin = try container.decodeIfPresent(Bool.self, forKey: .needsReLogin) ?? false
        loginPageAddress = try container.decodeIfPresent(String.self, forKey: .loginPageAddress)
        quotaText = try container.decodeIfPresent(String.self, forKey: .quotaText)
        quotaUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .quotaUpdatedAt)
        cueAgents = try container.decodeIfPresent([CueAgentProfile].self, forKey: .cueAgents) ?? []
        activeCueAgentUID = try container.decodeIfPresent(String.self, forKey: .activeCueAgentUID)
        webTimeZone = try container.decodeIfPresent(String.self, forKey: .webTimeZone) ?? ""
        webLanguage = try container.decodeIfPresent(String.self, forKey: .webLanguage) ?? ""
        webUserAgent = try container.decodeIfPresent(String.self, forKey: .webUserAgent) ?? ""
    }
}

enum MuseSite {
    static let defaultAddress = "https://muse.ai/"

    /// Returns the address when it is a usable https URL, otherwise nil.
    static func validated(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func isMuse(_ address: String) -> Bool {
        let host = host(of: address)
        return host == "muse.ai" || host == "www.muse.ai"
    }

    static func isHark(_ address: String) -> Bool {
        let host = host(of: address)
        return host == "hark.com" || host.hasSuffix(".hark.com")
    }

    static func isCue(_ address: String) -> Bool {
        let host = host(of: address)
        return host == "cue.im"
            || host.hasSuffix(".cue.im")
            || host == "manus.im"
            || host.hasSuffix(".manus.im")
    }

    static func isDot(_ address: String) -> Bool {
        let host = host(of: address)
        return host == "chatgpt.com"
            || host.hasSuffix(".chatgpt.com")
            || host == "chat.openai.com"
    }

    static func isDoubao(_ address: String) -> Bool {
        let host = host(of: address)
        return host == "doubao.com" || host.hasSuffix(".doubao.com")
    }

    /// Reads the host without building a URL object every time a card is drawn.
    static func host(of address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeRange = trimmed.range(of: "://") else {
            return trimmed.lowercased()
        }
        var rest = trimmed[schemeRange.upperBound...]
        if let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            rest = rest[..<end]
        }
        if let at = rest.lastIndex(of: "@") {
            rest = rest[rest.index(after: at)...]
        }
        if let port = rest.firstIndex(of: ":") {
            rest = rest[..<port]
        }
        return rest.lowercased()
    }
}

extension MuseProfile {
    var isMuseSite: Bool { MuseSite.isMuse(siteAddress) }

    var isHarkSite: Bool { MuseSite.isHark(siteAddress) }

    var isCueSite: Bool { MuseSite.isCue(siteAddress) }

    var isDotSite: Bool { MuseSite.isDot(siteAddress) }

    var isDoubaoSite: Bool { MuseSite.isDoubao(siteAddress) }

    /// 当前选中的 Cue Agent；记录失效时回到列表里的第一个。
    var activeCueAgent: CueAgentProfile? {
        if let uid = activeCueAgentUID,
           let agent = cueAgents.first(where: { $0.agentUID == uid }) {
            return agent
        }
        return cueAgents.first
    }

    var siteHost: String { MuseSite.host(of: siteAddress) }

    /// 停在的登录页域名，卡片上只显示这一段；没有记录或标记已清除时为空。
    var loginPageHost: String? {
        guard needsReLogin,
              let address = loginPageAddress,
              let host = URL(string: address)?.host,
              !host.isEmpty else { return nil }
        return host.lowercased()
    }

    /// 用量文字里的百分比，例如「已使用 42%」→ 0.42；没有用量记录或读不出时为 nil。
    var quotaPercent: Double? {
        guard let text = quotaText else { return nil }
        // 用量详情里还有重置日期之类的数字，所以先找带 % 的那个数。
        // 直接扫描文字，避免每张卡片每次刷新都编译一次正则。
        let scalars = Array(text.unicodeScalars)
        var firstNumber: Double?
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
                let value = Double(token)
                var lookahead = cursor
                while lookahead < scalars.count,
                      CharacterSet.whitespacesAndNewlines.contains(scalars[lookahead]) {
                    lookahead += 1
                }
                if lookahead < scalars.count, scalars[lookahead] == "%" {
                    return value.map { min(max($0 / 100, 0), 1) }
                }
                if firstNumber == nil {
                    firstNumber = value
                }
                index = cursor
            } else {
                index += 1
            }
        }
        guard var value = firstNumber else { return nil }
        if !text.contains("%"),
           text.contains("余 ") || text.contains("剩余") {
            // 只读到剩余积分、没有总上限时，不知道已用比例，不把它当成百分比。
            return nil
        }
        if text.contains("%") || value > 1 {
            value /= 100
        }
        return min(max(value, 0), 1)
    }

    /// Matches the same fields the desktop launcher searches, plus the profile's workspace.
    func matchesSearch(_ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return name.range(of: query, options: options) != nil
            || note.range(of: query, options: options) != nil
            || group.range(of: query, options: options) != nil
    }
}
