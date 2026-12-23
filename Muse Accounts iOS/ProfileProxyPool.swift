import Combine
import Foundation
import Security

/// 只能靠本地转发内核使用的订阅节点协议；iOS 目前不能直接把它们当 HTTP/SOCKS5 代理连接。
enum ProfileProxyLocalProtocol: String, Codable, CaseIterable, Identifiable {
    case vmess
    case vless
    case ss
    case trojan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vmess: return "VMess"
        case .vless: return "VLESS"
        case .ss: return "SS"
        case .trojan: return "Trojan"
        }
    }
}

/// 代理池里的一个节点；账号密码和节点设置一起保存在钥匙串里。
struct ProfileProxyNode: Codable, Identifiable, Equatable {
    let id: UUID
    var kind: ProfileProxyKind
    var host: String
    var port: Int
    var username: String
    var password: String
    /// 订阅里的 vmess/vless/ss/trojan 节点会带上协议标记，单独列出并标「需本地转发」。
    var localProtocol: ProfileProxyLocalProtocol?
    /// 订阅里的原始节点链接，留给以后接上本地转发内核时使用。
    var forwardURL: String?

    init(
        id: UUID = UUID(),
        kind: ProfileProxyKind,
        host: String,
        port: Int,
        username: String = "",
        password: String = "",
        localProtocol: ProfileProxyLocalProtocol? = nil,
        forwardURL: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.host = ProfileProxySettings.normalizedHost(host)
        self.port = port
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
        self.localProtocol = localProtocol
        self.forwardURL = forwardURL
    }

    var resolvedPort: Int? {
        guard (1...65535).contains(port) else { return nil }
        return port
    }

    var isActive: Bool {
        !host.isEmpty && resolvedPort != nil
    }

    /// 是否需要本地转发内核才能使用；这类节点不会直接参与账号连接。
    var isLocalForward: Bool {
        localProtocol != nil
    }

    var protocolTitle: String {
        localProtocol?.title ?? kind.title
    }

    var addressText: String {
        let hostText = host.isEmpty ? "未填写地址" : host
        let portText = resolvedPort.map(String.init) ?? "未填写端口"
        return "\(protocolTitle) \(hostText):\(portText)"
    }

    var settings: ProfileProxySettings {
        ProfileProxySettings(
            isEnabled: true,
            kind: kind,
            host: host,
            port: resolvedPort,
            username: username,
            password: password,
            source: .single
        )
    }

    var dedupKey: String {
        if let localProtocol {
            return "local|\(localProtocol.rawValue)|\(host.lowercased())|\(port)|\(username)|\(password)"
        }
        return "\(kind.rawValue)|\(host.lowercased())|\(port)|\(username)|\(password)"
    }
}

/// 一组可保存的代理节点；订阅地址也随代理池保存，方便下次重新导入。
struct ProfileProxyPool: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var nodes: [ProfileProxyNode]
    var subscriptionURL: String

    init(
        id: UUID = UUID(),
        name: String,
        nodes: [ProfileProxyNode] = [],
        subscriptionURL: String = ""
    ) {
        self.id = id
        self.name = name
        self.nodes = nodes
        self.subscriptionURL = subscriptionURL
    }

    /// iOS 能直接使用的 HTTP/HTTPS/SOCKS5 节点。
    var directNodes: [ProfileProxyNode] {
        nodes.filter { !$0.isLocalForward }
    }

    /// 订阅里识别出的 vmess/vless/ss/trojan 节点，需要本地转发内核才能使用。
    var localForwardNodes: [ProfileProxyNode] {
        nodes.filter { $0.isLocalForward }
    }
}

struct ProfileProxySubscriptionImportOutcome {
    let added: Int
    let skipped: Int
    let message: String
    /// 有无法解析的行或只导入了需本地转发的节点时提示，用来把导入结果标成提醒色。
    let hasWarnings: Bool
}

enum ProfileProxySubscriptionError: LocalizedError {
    case invalidURL
    case requestFailed(String)
    case noNodes(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "请填写以 http:// 或 https:// 开头的订阅地址。"
        case .requestFailed(let message):
            return message
        case .noNodes(let message):
            return message
        }
    }
}

/// 代理池按整份配置存进钥匙串，和每个账号自己的代理设置分开。
@MainActor
final class ProfileProxyPoolStore: ObservableObject {
    static let shared = ProfileProxyPoolStore()

    private let keychainService = "com.lunbatic.MuseTurbo.proxy-pools"
    private let keychainAccount = "pools"

    @Published private(set) var pools: [ProfileProxyPool] = []

    private init() {
        load()
    }

    var totalNodeCount: Int {
        pools.reduce(0) { $0 + $1.nodes.count }
    }

    func pool(with id: UUID?) -> ProfileProxyPool? {
        guard let id else { return nil }
        return pools.first { $0.id == id }
    }

    private func index(of id: UUID) -> Int? {
        pools.firstIndex { $0.id == id }
    }

    @discardableResult
    func addPool(named rawName: String) -> ProfileProxyPool? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let pool = ProfileProxyPool(name: name)
        pools.append(pool)
        save()
        return pool
    }

    func deletePool(_ id: UUID) {
        guard let index = index(of: id) else { return }
        let nodeIDs = pools[index].nodes.map(\.id)
        pools.remove(at: index)
        save()
        for nodeID in nodeIDs {
            ProfileProxySupport.resetHealth(for: nodeID)
        }
        ProfileProxySupport.invalidateSessions(usingProxyPool: id)
        MusePagePool.shared.evictPages(usingProxyPool: id)
    }

    @discardableResult
    func addNode(
        to poolID: UUID,
        kind: ProfileProxyKind,
        host: String,
        port: Int,
        username: String,
        password: String
    ) -> ProfileProxyNode? {
        guard let index = index(of: poolID) else { return nil }
        let node = ProfileProxyNode(
            kind: kind,
            host: host,
            port: port,
            username: username,
            password: password
        )
        guard node.isActive else { return nil }
        pools[index].nodes.append(node)
        save()
        ProfileProxySupport.invalidateSessions(usingProxyPool: poolID)
        MusePagePool.shared.evictPages(usingProxyPool: poolID)
        return node
    }

    func removeNode(_ nodeID: UUID, from poolID: UUID) {
        guard let index = index(of: poolID),
              let nodeIndex = pools[index].nodes.firstIndex(where: { $0.id == nodeID }) else {
            return
        }
        let removed = pools[index].nodes.remove(at: nodeIndex)
        let hasDirectNodes = !pools[index].directNodes.isEmpty
        save()
        ProfileProxySupport.resetHealth(for: nodeID)
        // 删除需本地转发的节点不影响正在用的 HTTP/SOCKS5 会话；池里已没有可直接使用的节点时才刷新兜底提示。
        if !removed.isLocalForward || !hasDirectNodes {
            ProfileProxySupport.invalidateSessions(usingProxyPool: poolID)
            MusePagePool.shared.evictPages(usingProxyPool: poolID)
        }
    }

    func importSubscription(
        urlString: String,
        into poolID: UUID
    ) async throws -> ProfileProxySubscriptionImportOutcome {
        let raw = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            throw ProfileProxySubscriptionError.invalidURL
        }
        guard let currentIndex = index(of: poolID) else {
            throw ProfileProxySubscriptionError.requestFailed("代理池已不存在。")
        }
        if pools[currentIndex].subscriptionURL != raw {
            pools[currentIndex].subscriptionURL = raw
            save()
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Muse-Accounts proxy subscription", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ProfileProxySubscriptionError.requestFailed(
                "无法读取订阅：\(error.localizedDescription)"
            )
        }

        if data.count > 2_000_000 {
            throw ProfileProxySubscriptionError.requestFailed("订阅内容太大（超过 2 MB）。")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ProfileProxySubscriptionError.requestFailed("订阅地址返回 HTTP \(status)。")
        }

        let parsed = ProfileProxySubscriptionParser.parse(data: data)
        guard !parsed.nodes.isEmpty else {
            let unparsedNote = Self.unparsedNote(
                lines: parsed.unparsedLines,
                samples: parsed.unparsedSamples
            )
            let detail = unparsedNote.map { "\($0) " } ?? ""
            throw ProfileProxySubscriptionError.noNodes(
                "订阅里没有识别出节点。\(detail)支持 http、https、socks5、socks5h、vmess、vless、ss、trojan。"
            )
        }

        guard let index = index(of: poolID) else {
            throw ProfileProxySubscriptionError.requestFailed("代理池已不存在。")
        }
        let hadDirectNodes = !pools[index].directNodes.isEmpty
        let existingKeys = Set(pools[index].nodes.map(\.dedupKey))
        let existingIDs = Set(pools[index].nodes.map(\.id))
        var seen = existingKeys
        var added: [ProfileProxyNode] = []
        for node in parsed.nodes {
            guard !existingIDs.contains(node.id), seen.insert(node.dedupKey).inserted else { continue }
            added.append(node)
        }
        let duplicateCount = parsed.nodes.count - added.count + parsed.duplicateLines
        let directAdded = added.filter { !$0.isLocalForward }.count
        let localAdded = added.count - directAdded

        pools[index].nodes.append(contentsOf: added)
        pools[index].subscriptionURL = raw
        save()
        let availabilityChanged = !hadDirectNodes && !added.isEmpty
        if directAdded > 0 || availabilityChanged {
            ProfileProxySupport.invalidateSessions(usingProxyPool: poolID)
            MusePagePool.shared.evictPages(usingProxyPool: poolID)
        }

        var parts: [String] = []
        if added.isEmpty {
            parts.append("订阅已读取，没有新增节点。")
        } else if localAdded > 0 && directAdded > 0 {
            parts.append("已导入 \(added.count) 个节点：\(directAdded) 个可直接使用，\(localAdded) 个需本地转发。")
            parts.append("iOS 目前只能直连 HTTP/HTTPS/SOCKS5，需本地转发的节点要等本地转发内核接上后才能使用。")
        } else if localAdded > 0 {
            parts.append("已导入 \(localAdded) 个需本地转发的节点（vmess/vless/ss/trojan）。")
            parts.append("iOS 目前只能直连 HTTP/HTTPS/SOCKS5，这些节点要等本地转发内核接上后才能使用。")
        } else {
            parts.append("已导入 \(directAdded) 个节点。")
        }
        if duplicateCount > 0 {
            parts.append("跳过 \(duplicateCount) 个重复节点。")
        }
        if let unparsedNote = Self.unparsedNote(
            lines: parsed.unparsedLines,
            samples: parsed.unparsedSamples
        ) {
            parts.append(unparsedNote)
        }
        let skipped = duplicateCount + parsed.unparsedLines
        return ProfileProxySubscriptionImportOutcome(
            added: added.count,
            skipped: skipped,
            message: parts.joined(separator: " "),
            hasWarnings: parsed.unparsedLines > 0 || localAdded > 0
        )
    }

    private static func unparsedNote(lines: Int, samples: [String]) -> String? {
        guard lines > 0 else { return nil }
        let previews = samples.prefix(2).map { sample -> String in
            let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count > 36 ? String(trimmed.prefix(36)) + "…" : trimmed
        }
        let exampleText = previews.isEmpty ? "" : "（例如：\(previews.joined(separator: "、"))）"
        return "有 \(lines) 行无法解析，已跳过\(exampleText)。"
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(pools) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private func load() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let stored = try? JSONDecoder().decode([ProfileProxyPool].self, from: data) else {
            return
        }
        pools = stored
    }
}

/// 解析纯文本或 Base64 的订阅内容：识别 http/https/socks5 节点，以及 vmess/vless/ss/trojan 节点。
enum ProfileProxySubscriptionParser {
    struct ParseResult {
        let nodes: [ProfileProxyNode]
        let duplicateLines: Int
        let unparsedLines: Int
        let unparsedSamples: [String]
    }

    private static let maxUnparsedSamples = 3

    static func parse(data: Data) -> ParseResult {
        guard var text = String(data: data, encoding: .utf8) else {
            return ParseResult(nodes: [], duplicateLines: 0, unparsedLines: 0, unparsedSamples: [])
        }
        if !text.contains("://"), let decoded = decodeBase64(text) {
            text = decoded
        }

        var nodes: [ProfileProxyNode] = []
        var seen = Set<String>()
        var duplicateLines = 0
        var unparsedLines = 0
        var unparsedSamples: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            if let node = parseLine(line) {
                if seen.insert(node.dedupKey).inserted {
                    nodes.append(node)
                } else {
                    duplicateLines += 1
                }
            } else {
                unparsedLines += 1
                if unparsedSamples.count < maxUnparsedSamples {
                    unparsedSamples.append(line)
                }
            }
        }
        return ParseResult(
            nodes: nodes,
            duplicateLines: duplicateLines,
            unparsedLines: unparsedLines,
            unparsedSamples: unparsedSamples
        )
    }

    private static func parseLine(_ line: String) -> ProfileProxyNode? {
        let lower = line.lowercased()
        if lower.hasPrefix("vmess://") {
            return parseVmess(line)
        }
        if lower.hasPrefix("vless://") {
            return parseForwardURL(line, localProtocol: .vless)
        }
        if lower.hasPrefix("trojan://") {
            return parseForwardURL(line, localProtocol: .trojan)
        }
        if lower.hasPrefix("ss://") {
            return parseShadowsocks(line)
        }

        if let components = URLComponents(string: line),
           let scheme = components.scheme?.lowercased(),
           ["http", "https", "socks5", "socks5h"].contains(scheme) {
            let kind: ProfileProxyKind
            switch scheme {
            case "socks5", "socks5h":
                kind = .socks5
            case "https":
                kind = .https
            default:
                kind = .http
            }
            guard let host = components.host,
                  let port = components.port,
                  (1...65535).contains(port) else {
                return nil
            }
            let normalized = ProfileProxySettings.normalizedHost(host)
            guard !normalized.isEmpty else { return nil }
            return ProfileProxyNode(
                kind: kind,
                host: normalized,
                port: port,
                username: components.user ?? "",
                password: components.password ?? ""
            )
        }

        // 没有写协议的订阅偶尔只给 host:port，按 HTTP 代理接住。
        guard let components = URLComponents(string: "http://\(line)"),
              let host = components.host,
              let port = components.port,
              (1...65535).contains(port) else {
            return nil
        }
        let normalized = ProfileProxySettings.normalizedHost(host)
        guard !normalized.isEmpty else { return nil }
        return ProfileProxyNode(
            kind: .http,
            host: normalized,
            port: port,
            username: components.user ?? "",
            password: components.password ?? ""
        )
    }

    private static func makeForwardNode(
        localProtocol: ProfileProxyLocalProtocol,
        host: String,
        port: Int,
        credential: String,
        link: String
    ) -> ProfileProxyNode? {
        let normalized = ProfileProxySettings.normalizedHost(host)
        let trimmedCredential = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              (1...65535).contains(port),
              !trimmedCredential.isEmpty else {
            return nil
        }
        return ProfileProxyNode(
            kind: .http,
            host: normalized,
            port: port,
            username: trimmedCredential,
            password: "",
            localProtocol: localProtocol,
            forwardURL: link
        )
    }

    /// vmess:// 一般是 base64 的 JSON（add/port/id），少数订阅写成 uuid@host:port 的链接。
    private static func parseVmess(_ line: String) -> ProfileProxyNode? {
        guard let schemeRange = line.range(of: "://") else { return nil }
        var payload = String(line[schemeRange.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return nil }
        if let hash = payload.firstIndex(of: "#") {
            payload = String(payload[..<hash])
        }
        let candidate = payload.removingPercentEncoding ?? payload
        if let decoded = decodeBase64(candidate),
           let jsonData = decoded.data(using: .utf8),
           let rawObject = try? JSONSerialization.jsonObject(with: jsonData),
           let object = rawObject as? [String: Any] {
            let host = stringValue(object["add"]) ?? ""
            let port = intValue(object["port"]) ?? 0
            let uuid = stringValue(object["id"]) ?? ""
            if let node = makeForwardNode(
                localProtocol: .vmess,
                host: host,
                port: port,
                credential: uuid,
                link: line
            ) {
                return node
            }
        }
        return parseForwardURL(line, localProtocol: .vmess)
    }

    /// vless://uuid@host:port、trojan://password@host:port 以及链接写法的 vmess。
    private static func parseForwardURL(
        _ line: String,
        localProtocol: ProfileProxyLocalProtocol
    ) -> ProfileProxyNode? {
        guard let schemeRange = line.range(of: "://") else { return nil }
        var body = String(line[schemeRange.upperBound...])
        if let hash = body.firstIndex(of: "#") {
            body = String(body[..<hash])
        }
        if let question = body.firstIndex(of: "?") {
            body = String(body[..<question])
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = body.lastIndex(of: "@") else { return nil }
        let rawCredential = String(body[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
        let credential = rawCredential.removingPercentEncoding ?? rawCredential
        let hostPart = String(body[body.index(after: at)...])
        guard let endpoint = parseHostPort(hostPart) else { return nil }
        return makeForwardNode(
            localProtocol: localProtocol,
            host: endpoint.host,
            port: endpoint.port,
            credential: credential,
            link: line
        )
    }

    /// ss:// 支持 SIP002（Base64 或明文 method:password@host:port）和旧版整段 Base64。
    private static func parseShadowsocks(_ line: String) -> ProfileProxyNode? {
        guard let schemeRange = line.range(of: "://") else { return nil }
        var body = String(line[schemeRange.upperBound...])
        if let hash = body.firstIndex(of: "#") {
            body = String(body[..<hash])
        }
        if let question = body.firstIndex(of: "?") {
            body = String(body[..<question])
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        if let at = body.lastIndex(of: "@") {
            let userPart = String(body[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
            var hostPart = String(body[body.index(after: at)...])
            if let slash = hostPart.firstIndex(of: "/") {
                hostPart = String(hostPart[..<slash])
            }
            guard let endpoint = parseHostPort(hostPart),
                  let credential = decodeShadowsocksCredential(userPart) else {
                return nil
            }
            return makeForwardNode(
                localProtocol: .ss,
                host: endpoint.host,
                port: endpoint.port,
                credential: credential,
                link: line
            )
        }

        // 旧格式：ss://base64(method:password@host:port)
        guard let decoded = decodeBase64(body) else { return nil }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.lastIndex(of: "@") else { return nil }
        let credential = String(trimmed[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
        let hostPart = String(trimmed[trimmed.index(after: at)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoint = parseHostPort(hostPart) else { return nil }
        return makeForwardNode(
            localProtocol: .ss,
            host: endpoint.host,
            port: endpoint.port,
            credential: credential,
            link: line
        )
    }

    private static func decodeShadowsocksCredential(_ raw: String) -> String? {
        let unescaped = raw.removingPercentEncoding ?? raw
        if let decoded = decodeBase64(unescaped), decoded.contains(":") {
            return decoded
        }
        if unescaped.contains(":") {
            return unescaped
        }
        return nil
    }

    private static func parseHostPort(_ raw: String) -> (host: String, port: Int)? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = text.firstIndex(of: "/") {
            text = String(text[..<slash])
        }
        let host: String
        let portText: String
        if text.hasPrefix("["), let closing = text.firstIndex(of: "]") {
            host = String(text[text.index(after: text.startIndex)..<closing])
            let rest = text[text.index(after: closing)...]
            guard rest.hasPrefix(":") else { return nil }
            portText = String(rest.dropFirst())
        } else if let colon = text.lastIndex(of: ":") {
            host = String(text[..<colon])
            portText = String(text[text.index(after: colon)...])
        } else {
            return nil
        }
        guard let port = Int(portText), (1...65535).contains(port) else { return nil }
        let normalized = ProfileProxySettings.normalizedHost(host)
        guard !normalized.isEmpty else { return nil }
        return (normalized, port)
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber:
            return number.intValue
        case let string as String:
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    private static func decodeBase64(_ text: String) -> String? {
        let cleaned = text.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !cleaned.isEmpty else { return nil }
        var candidate = cleaned
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while candidate.count % 4 != 0 {
            candidate += "="
        }
        guard let data = Data(base64Encoded: candidate) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
