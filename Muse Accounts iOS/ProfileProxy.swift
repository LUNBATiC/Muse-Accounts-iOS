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

/// 一个账号的代理设置；地址、端口、账号和密码都随账号保存在钥匙串里。
struct ProfileProxySettings: Codable, Equatable {
    var isEnabled: Bool = false
    var kind: ProfileProxyKind = .http
    var host: String = ""
    var port: Int? = nil
    var username: String = ""
    var password: String = ""

    /// 去掉首尾空白、粘贴进来的协议头和路径，只留下主机名或 IP。
    var cleanHost: String {
        var text = host.trimmingCharacters(in: .whitespacesAndNewlines)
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

    var resolvedPort: Int? {
        guard let port, (1...65535).contains(port) else { return nil }
        return port
    }

    var isActive: Bool {
        isEnabled && !cleanHost.isEmpty && resolvedPort != nil
    }

    var addressText: String {
        let hostText = cleanHost.isEmpty ? "未填写地址" : cleanHost
        let portText = resolvedPort.map(String.init) ?? "未填写端口"
        return "\(kind.title) \(hostText):\(portText)"
    }

    /// 真正参与连接的部分；停用代理后，地址等字段的改动不影响正在用的页面。
    var effective: ProfileProxySettings {
        guard isActive else { return ProfileProxySettings() }
        return ProfileProxySettings(
            isEnabled: true,
            kind: kind,
            host: cleanHost,
            port: resolvedPort,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
    }

    static func == (lhs: ProfileProxySettings, rhs: ProfileProxySettings) -> Bool {
        lhs.effective.kind == rhs.effective.kind
            && lhs.effective.host == rhs.effective.host
            && lhs.effective.port == rhs.effective.port
            && lhs.effective.username == rhs.effective.username
            && lhs.effective.password == rhs.effective.password
    }
}

/// 代理设置按账号存进钥匙串：不进资料文件，也不进 iCloud 备份。
@MainActor
final class ProfileProxyStore: ObservableObject {
    static let shared = ProfileProxyStore()

    private let servicePrefix = "com.organizationName.Muse-Accounts-iOS.proxy."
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

/// 一次代理连接测试的结果；失败时把原因交回编辑页显示。
struct ProfileProxyTestResult: Equatable {
    let success: Bool
    let message: String
}

/// 把账号的代理设置接到 URLSession 和账号网页面板上。
@MainActor
enum ProfileProxySupport {
    private struct SessionKey: Hashable {
        let profileID: UUID
        let baseID: ObjectIdentifier
    }

    private static var sessions: [SessionKey: URLSession] = [:]

    /// 账号网页面板：有可用代理时返回一项，停用或没填完整时清空。
    static func proxyConfigurations(for profileID: UUID) -> [Network.ProxyConfiguration] {
        guard let proxy = activeProxy(for: profileID) else { return [] }
        return [proxy]
    }

    /// 协议直连请求用：没有代理时照旧用共享会话；有代理时按账号建一份带代理的会话并复用。
    static func session(
        for profileID: UUID,
        base: URLSessionConfiguration,
        shared: URLSession
    ) -> URLSession {
        guard let proxy = activeProxy(for: profileID) else { return shared }
        let key = SessionKey(profileID: profileID, baseID: ObjectIdentifier(base))
        if let cached = sessions[key] { return cached }
        let configuration = (base.copy() as? URLSessionConfiguration) ?? base
        configuration.proxyConfigurations = [proxy]
        let session = URLSession(configuration: configuration)
        sessions[key] = session
        return session
    }

    /// 给一次性的会话配置挂上代理，例如按账号新建的 WebSocket 会话。
    static func applyProxy(for profileID: UUID, to configuration: URLSessionConfiguration) {
        guard let proxy = activeProxy(for: profileID) else { return }
        configuration.proxyConfigurations = [proxy]
    }

    /// 某个账号的代理变了：让按旧代理建的会话收尾，下一次请求再按新代理重建。
    static func invalidateSessions(for profileID: UUID) {
        let keys = sessions.keys.filter { $0.profileID == profileID }
        for key in keys {
            guard let session = sessions.removeValue(forKey: key) else { continue }
            session.finishTasksAndInvalidate()
        }
    }

    /// 测试当前填写的代理能否连到账号网站；失败时返回原因，不影响已保存的设置。
    static func testConnection(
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
            if (200..<500).contains(http.statusCode) {
                return ProfileProxyTestResult(
                    success: true,
                    message: "连接成功 · HTTP \(http.statusCode) · \(seconds) 秒"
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

    private static func activeProxy(for profileID: UUID) -> Network.ProxyConfiguration? {
        let settings = ProfileProxyStore.shared.settings(for: profileID)
        guard settings.isActive else { return nil }
        return makeProxyConfiguration(from: settings)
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
