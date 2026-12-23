import Combine
import Foundation
import Network
import Security
import WebKit

/// 每个账号可以单独设置的代理类型。
enum ProfileProxyKind: String, Codable, CaseIterable, Identifiable {
    case http
    case https
    case socks5

    var id: String { rawValue }

    var title: String {
        switch self {
        case .http: return "HTTP"
        case .https: return "HTTPS"
        case .socks5: return "SOCKS5"
        }
    }
}

/// 一个账号用单个代理，还是用保存好的代理池。
enum ProfileProxySource: String, Codable, CaseIterable, Identifiable {
    case single
    case pool

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: return "单个代理"
        case .pool: return "代理池"
        }
    }
}

/// 代理池给账号使用的方式：固定一个节点，或按顺序轮换。
enum ProfileProxyPoolMode: String, Codable, CaseIterable, Identifiable {
    case fixed
    case rotate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fixed: return "固定节点"
        case .rotate: return "轮换"
        }
    }
}

/// 一个账号的代理设置；地址、端口、账号和密码都随账号保存在钥匙串里。
struct ProfileProxySettings: Codable, Equatable {
    var isEnabled: Bool
    var kind: ProfileProxyKind
    var host: String
    var port: Int?
    var username: String
    var password: String
    var source: ProfileProxySource
    var poolID: UUID?
    var poolMode: ProfileProxyPoolMode
    var fixedNodeID: UUID?

    init(
        isEnabled: Bool = false,
        kind: ProfileProxyKind = .http,
        host: String = "",
        port: Int? = nil,
        username: String = "",
        password: String = "",
        source: ProfileProxySource = .single,
        poolID: UUID? = nil,
        poolMode: ProfileProxyPoolMode = .fixed,
        fixedNodeID: UUID? = nil
    ) {
        self.isEnabled = isEnabled
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.source = source
        self.poolID = poolID
        self.poolMode = poolMode
        self.fixedNodeID = fixedNodeID
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case kind
        case host
        case port
        case username
        case password
        case source
        case poolID
        case poolMode
        case fixedNodeID
    }

    /// 旧版本只存了单个代理的字段；缺少的新字段按默认值补上，已有代理不会丢。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        kind = try container.decodeIfPresent(ProfileProxyKind.self, forKey: .kind) ?? .http
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try container.decodeIfPresent(Int.self, forKey: .port)
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try container.decodeIfPresent(String.self, forKey: .password) ?? ""
        source = try container.decodeIfPresent(ProfileProxySource.self, forKey: .source) ?? .single
        poolID = try container.decodeIfPresent(UUID.self, forKey: .poolID)
        poolMode = try container.decodeIfPresent(ProfileProxyPoolMode.self, forKey: .poolMode) ?? .fixed
        fixedNodeID = try container.decodeIfPresent(UUID.self, forKey: .fixedNodeID)
    }

    /// 去掉首尾空白、粘贴进来的协议头和路径，只留下主机名或 IP。
    static func normalizedHost(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        for prefix in ["http://", "https://", "socks5://", "socks5h://"]
        where lower.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
            break
        }
        if let slash = text.firstIndex(of: "/") {
            text = String(text[..<slash])
        }
        if text.hasPrefix("["), let closing = text.firstIndex(of: "]") {
            text = String(text[text.index(after: text.startIndex)..<closing])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var cleanHost: String {
        Self.normalizedHost(host)
    }

    var resolvedPort: Int? {
        guard let port, (1...65535).contains(port) else { return nil }
        return port
    }

    var usesPool: Bool {
        isEnabled && source == .pool
    }

    var assignedPoolID: UUID? {
        usesPool ? poolID : nil
    }

    var isActive: Bool {
        guard isEnabled else { return false }
        switch source {
        case .single:
            return !cleanHost.isEmpty && resolvedPort != nil
        case .pool:
            return poolID != nil
        }
    }

    var addressText: String {
        switch source {
        case .single:
            let hostText = cleanHost.isEmpty ? "未填写地址" : cleanHost
            let portText = resolvedPort.map(String.init) ?? "未填写端口"
            return "\(kind.title) \(hostText):\(portText)"
        case .pool:
            return "代理池"
        }
    }

    /// 真正参与连接的部分；停用代理后，地址等字段的改动不影响正在用的页面。
    var effective: ProfileProxySettings {
        guard isActive else { return ProfileProxySettings() }
        switch source {
        case .single:
            return ProfileProxySettings(
                isEnabled: true,
                kind: kind,
                host: cleanHost,
                port: resolvedPort,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                source: .single
            )
        case .pool:
            return ProfileProxySettings(
                isEnabled: true,
                source: .pool,
                poolID: poolID,
                poolMode: poolMode,
                fixedNodeID: poolMode == .fixed ? fixedNodeID : nil
            )
        }
    }

    static func == (lhs: ProfileProxySettings, rhs: ProfileProxySettings) -> Bool {
        let left = lhs.effective
        let right = rhs.effective
        return left.source == right.source
            && left.kind == right.kind
            && left.host == right.host
            && left.port == right.port
            && left.username == right.username
            && left.password == right.password
            && left.poolID == right.poolID
            && left.poolMode == right.poolMode
            && left.fixedNodeID == right.fixedNodeID
    }
}

/// 代理设置按账号存进钥匙串：不进资料文件，也不进 iCloud 备份。
@MainActor
final class ProfileProxyStore: ObservableObject {
    static let shared = ProfileProxyStore()

    private let servicePrefix = "com.lunbatic.MuseTurbo.proxy."
    private let account = "settings"
    private var cache: [UUID: ProfileProxySettings] = [:]

    private init() {}

    private func service(for profileID: UUID) -> String {
        servicePrefix + profileID.uuidString
    }

    func settings(for profileID: UUID?) -> ProfileProxySettings {
        guard let profileID else { return ProfileProxySettings() }
        if let cached = cache[profileID] { return cached }
        let loaded = load(for: profileID)
        cache[profileID] = loaded
        return loaded
    }

    /// 保存这个账号的代理设置；返回代理是否真的变了，好让它的网页按新代理重开。
    @discardableResult
    func save(_ settings: ProfileProxySettings, for profileID: UUID) -> Bool {
        let previous = cache[profileID] ?? load(for: profileID)
        cache[profileID] = settings
        if shouldStore(settings) {
            write(settings, for: profileID)
        } else {
            delete(for: profileID)
        }
        let didChange = previous != settings
        if didChange {
            ProfileProxySupport.invalidateSessions(for: profileID)
        }
        objectWillChange.send()
        return didChange
    }

    func remove(for profileID: UUID) {
        cache[profileID] = nil
        delete(for: profileID)
        ProfileProxySupport.invalidateSessions(for: profileID)
        objectWillChange.send()
    }

    private func shouldStore(_ settings: ProfileProxySettings) -> Bool {
        settings.isEnabled
            || settings.source != .single
            || settings.poolID != nil
            || settings.poolMode != .fixed
            || settings.fixedNodeID != nil
            || !settings.cleanHost.isEmpty
            || settings.resolvedPort != nil
            || !settings.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !settings.password.isEmpty
    }

    private func load(for profileID: UUID) -> ProfileProxySettings {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: profileID),
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let settings = try? JSONDecoder().decode(ProfileProxySettings.self, from: data) else {
            return ProfileProxySettings()
        }
        return settings
    }

    private func write(_ settings: ProfileProxySettings, for profileID: UUID) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: profileID),
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private func delete(for profileID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: profileID),
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 一次代理连接测试的结果；失败时把原因交回编辑页或代理池显示。
struct ProfileProxyTestResult: Equatable {
    let success: Bool
    let message: String
    let latencyMilliseconds: Int?

    init(success: Bool, message: String, latencyMilliseconds: Int? = nil) {
        self.success = success
        self.message = message
        self.latencyMilliseconds = latencyMilliseconds
    }
}

/// 解析一个账号这次该直连、走哪个代理，还是因为代理池不可用而明确失败。
enum ProfileProxyResolution {
    case direct
    case proxy(Network.ProxyConfiguration, nodeID: UUID?)
    case unavailable(String)

    var nodeID: UUID? {
        if case .proxy(_, let nodeID) = self { return nodeID }
        return nil
    }

    var errorMessage: String? {
        if case .unavailable(let message) = self { return message }
        return nil
    }
}

/// 把账号的代理设置、代理池和失败冷却接到 URLSession 和账号网页面板上。
@MainActor
enum ProfileProxySupport {
    /// 连续失败多少次后让节点进入冷却。
    static let consecutiveFailureLimit = 2
    /// 节点冷却多久；期间换下一个可用节点。
    static let cooldownDuration: TimeInterval = 30

    private struct SessionKey: Hashable {
        let profileID: UUID
        let baseID: ObjectIdentifier
        let nodeID: UUID?
        let unavailable: Bool
    }

    private static var sessions: [SessionKey: URLSession] = [:]
    private static var failureCounts: [UUID: Int] = [:]
    private static var cooldownUntil: [UUID: Date] = [:]
    private static var rotationIndices: [UUID: Int] = [:]

    /// 给账号网页面板和健康检查解析这次要用哪一个代理节点。
    static func resolve(for profileID: UUID) -> ProfileProxyResolution {
        let settings = ProfileProxyStore.shared.settings(for: profileID)
        guard settings.isEnabled else { return .direct }

        switch settings.source {
        case .single:
            guard let proxy = makeProxyConfiguration(from: settings) else { return .direct }
            return .proxy(proxy, nodeID: nil)
        case .pool:
            guard let poolID = settings.poolID else {
                return .unavailable("这个账号还没有选择代理池，未直连。")
            }
            guard let pool = ProfileProxyPoolStore.shared.pool(with: poolID) else {
                return .unavailable("指定的代理池不存在，未直连。")
            }
            guard !pool.nodes.isEmpty else {
                return .unavailable("代理池「\(pool.name)」还没有节点，未直连。")
            }
            if let error = poolAvailabilityError(settings: settings, pool: pool) {
                return .unavailable(error)
            }
            guard let node = selectNode(from: pool, profileID: profileID, settings: settings),
                  let proxy = makeProxyConfiguration(from: node) else {
                return .unavailable("代理池「\(pool.name)」全部节点都在冷却或不可用，未直连。")
            }
            return .proxy(proxy, nodeID: node.id)
        }
    }

    /// WebSocket 客户端在真正建连前先看代理池是不是已经全部冷却，避免误直连。
    static func poolUnavailableMessage(for profileID: UUID) -> String? {
        let settings = ProfileProxyStore.shared.settings(for: profileID)
        guard settings.isEnabled, settings.source == .pool else { return nil }
        guard let poolID = settings.poolID else {
            return "这个账号还没有选择代理池，未直连。"
        }
        guard let pool = ProfileProxyPoolStore.shared.pool(with: poolID) else {
            return "指定的代理池不存在，未直连。"
        }
        guard !pool.nodes.isEmpty else {
            return "代理池「\(pool.name)」还没有节点，未直连。"
        }
        return poolAvailabilityError(settings: settings, pool: pool)
    }

    /// 协议直连请求用：没有代理时照旧用共享会话；有代理时按账号和节点建会话并复用。
    static func session(
        for profileID: UUID,
        base: URLSessionConfiguration,
        shared: URLSession
    ) -> URLSession {
        let resolution = resolve(for: profileID)
        switch resolution {
        case .direct:
            return shared
        case .proxy(let proxy, let nodeID):
            let key = SessionKey(
                profileID: profileID,
                baseID: ObjectIdentifier(base),
                nodeID: nodeID,
                unavailable: false
            )
            if let cached = sessions[key] { return cached }
            let configuration = (base.copy() as? URLSessionConfiguration) ?? base
            configuration.proxyConfigurations = [proxy]
            let session: URLSession
            if let nodeID {
                let observer = ProfileProxySessionObserver(nodeID: nodeID)
                session = URLSession(
                    configuration: configuration,
                    delegate: observer,
                    delegateQueue: nil
                )
            } else {
                session = URLSession(configuration: configuration)
            }
            sessions[key] = session
            return session
        case .unavailable(let message):
            let key = SessionKey(
                profileID: profileID,
                baseID: ObjectIdentifier(base),
                nodeID: nil,
                unavailable: true
            )
            if let cached = sessions[key] { return cached }
            let configuration = (base.copy() as? URLSessionConfiguration) ?? base
            configuration.proxyConfigurations = [unavailableProxyConfiguration()]
            var classes = configuration.protocolClasses ?? []
            classes.insert(ProfileProxyUnavailableURLProtocol.self, at: 0)
            configuration.protocolClasses = classes
            var headers = configuration.httpAdditionalHeaders ?? [:]
            headers["X-Muse-Proxy-Pool-Error"] = message
            configuration.httpAdditionalHeaders = headers
            let session = URLSession(configuration: configuration)
            sessions[key] = session
            return session
        }
    }

    /// 给一次性的会话配置挂上代理，例如按账号新建的 WebSocket 会话。
    @discardableResult
    static func applyProxy(
        for profileID: UUID,
        to configuration: URLSessionConfiguration
    ) -> ProfileProxyResolution {
        let resolution = resolve(for: profileID)
        switch resolution {
        case .proxy(let proxy, _):
            configuration.proxyConfigurations = [proxy]
        case .unavailable:
            configuration.proxyConfigurations = [unavailableProxyConfiguration()]
        case .direct:
            break
        }
        return resolution
    }

    /// 某个账号的代理变了：让按旧代理建的会话收尾，下一次请求再按新代理重建。
    static func invalidateSessions(for profileID: UUID) {
        let keys = sessions.keys.filter { $0.profileID == profileID }
        for key in keys {
            guard let session = sessions.removeValue(forKey: key) else { continue }
            session.finishTasksAndInvalidate()
        }
        rotationIndices[profileID] = nil
    }

    /// 代理池本身变了：只让正在用这个池的账号会话收尾，其他账号照旧。
    static func invalidateSessions(usingProxyPool poolID: UUID) {
        let keys = sessions.keys.filter { key in
            ProfileProxyStore.shared.settings(for: key.profileID).assignedPoolID == poolID
        }
        for key in keys {
            guard let session = sessions.removeValue(forKey: key) else { continue }
            session.finishTasksAndInvalidate()
        }
        let profileIDs = rotationIndices.keys.filter { profileID in
            ProfileProxyStore.shared.settings(for: profileID).assignedPoolID == poolID
        }
        for profileID in profileIDs {
            rotationIndices[profileID] = nil
        }
    }

    static func recordFailure(for nodeID: UUID?) {
        guard let nodeID else { return }
        let count = (failureCounts[nodeID] ?? 0) + 1
        if count >= consecutiveFailureLimit {
            failureCounts[nodeID] = nil
            cooldownUntil[nodeID] = Date().addingTimeInterval(cooldownDuration)
        } else {
            failureCounts[nodeID] = count
        }
    }

    static func recordSuccess(for nodeID: UUID?) {
        guard let nodeID else { return }
        failureCounts[nodeID] = nil
        cooldownUntil[nodeID] = nil
    }

    static func resetHealth(for nodeID: UUID) {
        failureCounts[nodeID] = nil
        cooldownUntil[nodeID] = nil
    }

    static func isCoolingDown(_ nodeID: UUID) -> Bool {
        guard let until = cooldownUntil[nodeID] else { return false }
        if until > Date() { return true }
        cooldownUntil[nodeID] = nil
        return false
    }

    static func cooldownRemaining(_ nodeID: UUID) -> TimeInterval {
        guard let until = cooldownUntil[nodeID], until > Date() else { return 0 }
        return until.timeIntervalSinceNow
    }

    /// 测试当前填写的单个代理能否连到账号网站；失败时返回原因，不影响已保存的设置。
    static func testConnection(
        settings: ProfileProxySettings,
        targetAddress: String?
    ) async -> ProfileProxyTestResult {
        await runProxyTest(settings: settings, targetAddress: targetAddress)
    }

    /// 测试代理池里的一个节点；成功会清掉失败记录，连续失败会进入冷却。
    static func testNode(
        _ node: ProfileProxyNode,
        targetAddress: String? = nil
    ) async -> ProfileProxyTestResult {
        if let localProtocol = node.localProtocol {
            return ProfileProxyTestResult(
                success: false,
                message: "需本地转发：\(localProtocol.title) 节点要等本地转发内核接上后才能使用；iOS 目前只能直连 HTTP/HTTPS/SOCKS5。"
            )
        }
        let result = await runProxyTest(
            settings: node.settings,
            targetAddress: targetAddress ?? "https://muse.ai/"
        )
        if result.success {
            recordSuccess(for: node.id)
        } else {
            recordFailure(for: node.id)
        }
        return result
    }

    private static func runProxyTest(
        settings: ProfileProxySettings,
        targetAddress: String?
    ) async -> ProfileProxyTestResult {
        guard let proxy = makeProxyConfiguration(from: settings) else {
            return ProfileProxyTestResult(
                success: false,
                message: "请先填写代理地址和 1–65535 的端口。"
            )
        }

        let target = targetAddress
            .flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { url -> URL? in
                let scheme = url.scheme?.lowercased() ?? ""
                return scheme == "http" || scheme == "https" ? url : nil
            }
            ?? URL(string: "https://muse.ai/")!

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.proxyConfigurations = [proxy]

        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: target)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(
            "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("Muse Accounts proxy check", forHTTPHeaderField: "User-Agent")

        let started = Date()
        do {
            let (_, response) = try await session.data(for: request)
            let elapsed = Date().timeIntervalSince(started)
            guard let http = response as? HTTPURLResponse else {
                return ProfileProxyTestResult(success: false, message: "代理返回了无效响应。")
            }
            let seconds = String(format: "%.2f", elapsed)
            let milliseconds = max(0, Int((elapsed * 1000).rounded()))
            if http.statusCode == 407 {
                return ProfileProxyTestResult(
                    success: false,
                    message: "代理认证失败：HTTP 407 · \(seconds) 秒"
                )
            }
            if (200..<500).contains(http.statusCode) {
                return ProfileProxyTestResult(
                    success: true,
                    message: "连接成功 · HTTP \(http.statusCode) · \(seconds) 秒",
                    latencyMilliseconds: milliseconds
                )
            }
            return ProfileProxyTestResult(
                success: false,
                message: "连接失败：HTTP \(http.statusCode) · \(seconds) 秒"
            )
        } catch {
            let nsError = error as NSError
            let hint: String
            switch nsError.code {
            case NSURLErrorTimedOut:
                hint = "连接超时"
            case NSURLErrorCannotConnectToHost:
                hint = "无法连接目标或代理"
            case NSURLErrorUserAuthenticationRequired:
                hint = "代理认证失败"
            case NSURLErrorNotConnectedToInternet:
                hint = "设备未联网"
            default:
                hint = "连接失败"
            }
            return ProfileProxyTestResult(
                success: false,
                message: "\(hint)：\(nsError.localizedDescription)"
            )
        }
    }

    private static func poolAvailabilityError(
        settings: ProfileProxySettings,
        pool: ProfileProxyPool
    ) -> String? {
        let directNodes = pool.directNodes
        let localCount = pool.nodes.count - directNodes.count
        if settings.poolMode == .fixed {
            guard let fixedID = settings.fixedNodeID else {
                return "这个账号还没有选择固定节点，未直连。"
            }
            guard let fixed = pool.nodes.first(where: { $0.id == fixedID }) else {
                return "固定节点已不存在，未直连。"
            }
            if let protocolName = fixed.localProtocol?.title {
                return "固定节点是 \(protocolName) 节点，需本地转发：iOS 目前只能直连 HTTP/HTTPS/SOCKS5，要等本地转发内核接上才能用，未直连。"
            }
        }
        if directNodes.contains(where: { isNodeUsable($0) }) {
            return nil
        }
        if directNodes.isEmpty {
            if localCount > 0 {
                return "代理池「\(pool.name)」里的节点都需本地转发：iOS 目前只能直连 HTTP/HTTPS/SOCKS5，要等本地转发内核接上才能用，未直连。"
            }
            return "代理池「\(pool.name)」还没有节点，未直连。"
        }
        return "代理池「\(pool.name)」全部节点都在冷却或不可用，未直连。"
    }

    private static func selectNode(
        from pool: ProfileProxyPool,
        profileID: UUID,
        settings: ProfileProxySettings
    ) -> ProfileProxyNode? {
        // 需本地转发的节点不参与连接，账号只会在 HTTP/HTTPS/SOCKS5 节点里选。
        let directNodes = pool.directNodes
        switch settings.poolMode {
        case .fixed:
            if let fixedID = settings.fixedNodeID,
               let fixedIndex = directNodes.firstIndex(where: { $0.id == fixedID }) {
                let fixed = directNodes[fixedIndex]
                if isNodeUsable(fixed) { return fixed }
                for offset in 1..<directNodes.count {
                    let node = directNodes[(fixedIndex + offset) % directNodes.count]
                    if isNodeUsable(node) { return node }
                }
                return nil
            }
            return directNodes.first(where: { isNodeUsable($0) })
        case .rotate:
            let count = directNodes.count
            guard count > 0 else { return nil }
            let start = rotationIndices[profileID] ?? 0
            for offset in 0..<count {
                let index = (start + offset) % count
                let node = directNodes[index]
                if isNodeUsable(node) {
                    rotationIndices[profileID] = (index + 1) % count
                    return node
                }
            }
            return nil
        }
    }

    private static func isNodeUsable(_ node: ProfileProxyNode) -> Bool {
        makeProxyConfiguration(from: node) != nil && !isCoolingDown(node.id)
    }

    /// 兜底代理指向本机未监听的端口：即使调用方忽略“不可用”结果，WebSocket 也不会偷偷直连。
    private static func unavailableProxyConfiguration() -> Network.ProxyConfiguration {
        let port = NWEndpoint.Port(rawValue: 1)!
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: port)
        return Network.ProxyConfiguration(httpCONNECTProxy: endpoint)
    }

    private static func makeProxyConfiguration(
        from node: ProfileProxyNode
    ) -> Network.ProxyConfiguration? {
        guard !node.isLocalForward else { return nil }
        return makeProxyConfiguration(from: node.settings)
    }

    private static func makeProxyConfiguration(
        from settings: ProfileProxySettings
    ) -> Network.ProxyConfiguration? {
        let host = settings.cleanHost
        guard !host.isEmpty, let port = settings.resolvedPort else { return nil }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return nil }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)

        var proxy: Network.ProxyConfiguration
        switch settings.kind {
        case .socks5:
            proxy = Network.ProxyConfiguration(socksv5Proxy: endpoint)
        case .http, .https:
            proxy = Network.ProxyConfiguration(httpCONNECTProxy: endpoint)
        }

        let username = settings.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !username.isEmpty || !settings.password.isEmpty {
            proxy.applyCredential(username: username, password: settings.password)
        }
        return proxy
    }
}

/// 会话级观察：一次请求失败记到这个节点头上，成功就清掉连续失败记录。
private final class ProfileProxySessionObserver: NSObject, URLSessionTaskDelegate {
    private let nodeID: UUID

    init(nodeID: UUID) {
        self.nodeID = nodeID
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return
            default:
                break
            }
        }
        if let error,
           let nsError = error as? NSError,
           nsError.domain == NSURLErrorDomain,
           nsError.code == NSURLErrorCancelled {
            return
        }
        let nodeID = nodeID
        let failed = error != nil
        Task { @MainActor in
            if failed {
                ProfileProxySupport.recordFailure(for: nodeID)
            } else {
                ProfileProxySupport.recordSuccess(for: nodeID)
            }
        }
    }
}

/// 代理池连一个可用节点都没有时，让请求明确失败而不是偷偷直连。
private final class ProfileProxyUnavailableURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let message = request.value(forHTTPHeaderField: "X-Muse-Proxy-Pool-Error")
            ?? "代理池全部节点暂不可用，未直连。"
        let error = NSError(
            domain: "ProfileProxyPool",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
        client?.urlProtocol(self, didFailWithError: error)
    }

    override func stopLoading() {}
}
