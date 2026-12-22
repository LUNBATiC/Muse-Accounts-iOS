import Combine
import Foundation
import Security

/// 代理池里的一个节点；账号密码和节点设置一起保存在钥匙串里。
struct ProfileProxyNode: Codable, Identifiable, Equatable {
    let id: UUID
    var kind: ProfileProxyKind
    var host: String
    var port: Int
    var username: String
    var password: String

    init(
        id: UUID = UUID(),
        kind: ProfileProxyKind,
        host: String,
        port: Int,
        username: String = "",
        password: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.host = ProfileProxySettings.normalizedHost(host)
        self.port = port
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }

    var resolvedPort: Int? {
        guard (1...65535).contains(port) else { return nil }
        return port
    }

    var isActive: Bool {
        !host.isEmpty && resolvedPort != nil
    }

    var addressText: String {
        let hostText = host.isEmpty ? "未填写地址" : host
        let portText = resolvedPort.map(String.init) ?? "未填写端口"
        return "\(kind.title) \(hostText):\(portText)"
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
        "\(kind.rawValue)|\(host.lowercased())|\(port)|\(username)|\(password)"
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
}

struct ProfileProxySubscriptionImportOutcome {
    let added: Int
    let skipped: Int
    let message: String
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

    private let keychainService = "com.organizationName.Muse-Accounts-iOS.proxy-pools"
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
        pools[index].nodes.remove(at: nodeIndex)
        save()
        ProfileProxySupport.resetHealth(for: nodeID)
        ProfileProxySupport.invalidateSessions(usingProxyPool: poolID)
        MusePagePool.shared.evictPages(usingProxyPool: poolID)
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
            throw ProfileProxySubscriptionError.noNodes("订阅里没有可用的 HTTP/HTTPS/SOCKS5 节点。")
        }

        guard let index = index(of: poolID) else {
            throw ProfileProxySubscriptionError.requestFailed("代理池已不存在。")
        }
        let existingKeys = Set(pools[index].nodes.map(\.dedupKey))
        let existingIDs = Set(pools[index].nodes.map(\.id))
        var seen = existingKeys
        var added: [ProfileProxyNode] = []
        for node in parsed.nodes {
            guard !existingIDs.contains(node.id), seen.insert(node.dedupKey).inserted else { continue }
            added.append(node)
        }
        let duplicateCount = parsed.nodes.count - added.count

        pools[index].nodes.append(contentsOf: added)
        pools[index].subscriptionURL = raw
        save()
        if !added.isEmpty {
            ProfileProxySupport.invalidateSessions(usingProxyPool: poolID)
            MusePagePool.shared.evictPages(usingProxyPool: poolID)
        }

        let skipped = duplicateCount + parsed.skippedLines
        let message: String
        if added.isEmpty {
            message = skipped > 0
                ? "订阅已读取，没有新增节点（跳过 \(skipped) 个重复或不支持的行）。"
                : "订阅已读取，没有新增节点。"
        } else if skipped > 0 {
            message = "已导入 \(added.count) 个节点，跳过 \(skipped) 个重复或不支持的行。"
        } else {
            message = "已导入 \(added.count) 个节点。"
        }
        return ProfileProxySubscriptionImportOutcome(
            added: added.count,
            skipped: skipped,
            message: message
        )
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

/// 解析纯文本或 Base64 的订阅内容：每行一个 http/https/socks5 节点。
enum ProfileProxySubscriptionParser {
    struct ParseResult {
        let nodes: [ProfileProxyNode]
        let skippedLines: Int
    }

    static func parse(data: Data) -> ParseResult {
        guard var text = String(data: data, encoding: .utf8) else {
            return ParseResult(nodes: [], skippedLines: 0)
        }
        if !text.contains("://"), let decoded = decodeBase64(text) {
            text = decoded
        }

        var nodes: [ProfileProxyNode] = []
        var seen = Set<String>()
        var skipped = 0
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            if let node = parseLine(line) {
                if seen.insert(node.dedupKey).inserted {
                    nodes.append(node)
                }
            } else {
                skipped += 1
            }
        }
        return ParseResult(nodes: nodes, skippedLines: skipped)
    }

    private static func parseLine(_ line: String) -> ProfileProxyNode? {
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
