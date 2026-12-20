import Foundation
import Security
import CryptoKit

/// Uploads and downloads the metadata backup through a WebDAV folder, so a copy can live on
/// a NAS or a cloud disk the user already has. Only the file the app writes is touched.
enum WebDAVClient {
    struct Config {
        var folderURL: String
        var username: String
        var password: String
        var filename: String

        /// The folder with a slash, and the full address of the backup file inside it.
        /// https is required, except for a local network address (AList or a NAS),
        /// which may use http.
        var fileURL: URL? {
            let trimmedFolder = folderURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedName = filename.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedFolder.isEmpty, !trimmedName.isEmpty else { return nil }
            var text = trimmedFolder
            if !text.hasSuffix("/") { text += "/" }
            text += trimmedName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmedName
            guard let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(),
                  let host = url.host?.lowercased(),
                  !host.isEmpty else {
                return nil
            }
            if scheme == "https" { return url }
            if scheme == "http", isLocalHost(host) { return url }
            return nil
        }
    }

    /// A server certificate that changed since it was first trusted.
    struct CertificateChange {
        let key: String
        let host: String
        let fingerprint: String
    }

    enum WebDAVError: LocalizedError {
        case invalidAddress
        case unauthorized
        case noFile
        case server(Int)
        case untrustedCertificate
        case certificateChanged(CertificateChange)

        var errorDescription: String? {
            switch self {
            case .invalidAddress:
                "请填写以 https:// 开头的 WebDAV 文件夹地址（局域网地址也可以用 http://）。"
            case .unauthorized:
                "WebDAV 用户名或应用密码不正确。"
            case .noFile:
                "这个文件夹里还没有备份文件。"
            case .server(let code):
                "WebDAV 服务返回 HTTP \(code)。"
            case .untrustedCertificate:
                "服务器证书不受信任（自签证书），打开「信任此服务器的自签证书」开关后再试，或换用带有效证书的地址。"
            case .certificateChanged:
                "服务器证书和上次保存的不一样。确认是这台服务器更新了证书后，点「信任新证书」再试一次。"
            }
        }
    }

    /// Local network hosts that may use plain http: localhost, .local names and private IP ranges.
    private static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" { return true }
        if host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        let first = octets[0]
        let second = octets[1]
        if first == 127 || first == 10 { return true }
        if first == 192 && second == 168 { return true }
        if first == 169 && second == 254 { return true }
        if first == 172 && (16...31).contains(second) { return true }
        return false
    }

    private static func request(for config: Config, method: String) throws -> URLRequest {
        guard let url = config.fileURL else { throw WebDAVError.invalidAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        if !config.username.isEmpty || !config.password.isEmpty {
            let pair = "\(config.username):\(config.password)"
            let encoded = Data(pair.utf8).base64EncodedString()
            request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("Muse-Accounts-iOS", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// Sends one request through a session that only handles this host's certificate trust.
    private static func send(_ request: URLRequest, config: Config) async throws -> (Data, URLResponse) {
        guard let url = config.fileURL,
              let host = url.host?.lowercased(),
              let key = hostKey(for: url) else {
            throw WebDAVError.invalidAddress
        }
        WebDAVTrustState.shared.clearPending(for: key)
        let delegate = WebDAVTrustDelegate(
            expectedHost: host,
            expectedKey: key,
            allowSelfSigned: WebDAVSettings.allowSelfSigned
        )
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            return try await session.data(for: request)
        } catch {
            if let pending = WebDAVTrustState.shared.pending(for: key) {
                throw WebDAVError.certificateChanged(pending)
            }
            throw mapped(error)
        }
    }

    /// Names the saved certificate pin by the file's host and port.
    private static func hostKey(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        return "\(host):\(port)"
    }

    /// Turns a TLS failure into a plain-language reason.
    private static func mapped(_ error: Error) -> Error {
        guard let urlError = error as? URLError else { return error }
        switch urlError.code {
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return WebDAVError.untrustedCertificate
        default:
            return error
        }
    }

    /// Forgets the new certificate the server now offers, for the next attempt.
    static func trustChangedCertificate(_ change: CertificateChange) {
        WebDAVPinStore.save(change.fingerprint, for: change.key)
        WebDAVTrustState.shared.clearPending(for: change.key)
    }

    /// Whether any server's certificate is currently remembered on this device.
    static var hasPinnedCertificate: Bool {
        WebDAVPinStore.hasSavedFingerprint()
    }

    /// The hosts whose self-signed certificates are remembered on this device.
    static var trustedHosts: [String] {
        WebDAVPinStore.savedHosts()
    }

    /// Forgets every remembered certificate, so the next connection asks again.
    static func forgetTrustedCertificates() {
        WebDAVPinStore.removeAll()
        WebDAVTrustState.shared.clearPendingAll()
    }

    /// Keeps the old certificate pin when the user does not trust the new one.
    static func cancelChangedCertificate(_ change: CertificateChange) {
        WebDAVTrustState.shared.clearPending(for: change.key)
    }

    /// Checks the folder: reachable, and whether a backup is already there.
    static func test(_ config: Config) async throws -> String {
        var request = try request(for: config, method: "GET")
        request.setValue("0-", forHTTPHeaderField: "Range")
        let (data, response) = try await send(request, config: config)
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.server(0)
        }
        switch http.statusCode {
        case 200, 206:
            return "连接成功，云端已有一份 \(data.count) 字节的备份。"
        case 401, 403:
            throw WebDAVError.unauthorized
        case 404:
            return "连接成功，这个文件夹里还没有备份，可以直接上传。"
        default:
            throw WebDAVError.server(http.statusCode)
        }
    }

    /// Writes the backup file, replacing the one already there.
    static func upload(_ config: Config, data: Data) async throws -> String {
        var request = try request(for: config, method: "PUT")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let (_, response) = try await send(request, config: config)
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.server(0)
        }
        switch http.statusCode {
        case 200, 201, 204:
            return "已上传 \(data.count) 字节到 WebDAV。"
        case 401, 403:
            throw WebDAVError.unauthorized
        default:
            throw WebDAVError.server(http.statusCode)
        }
    }

    static func download(_ config: Config) async throws -> Data {
        let request = try request(for: config, method: "GET")
        let (data, response) = try await send(request, config: config)
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.server(0)
        }
        switch http.statusCode {
        case 200:
            guard !data.isEmpty else { throw WebDAVError.noFile }
            return data
        case 401, 403:
            throw WebDAVError.unauthorized
        case 404:
            throw WebDAVError.noFile
        default:
            throw WebDAVError.server(http.statusCode)
        }
    }
}

/// Checks the server certificate of the one configured WebDAV host when the user
/// allows a self-signed certificate, and remembers the certificate it first trusted.
private final class WebDAVTrustDelegate: NSObject, URLSessionDelegate {
    let expectedHost: String
    let expectedKey: String
    let allowSelfSigned: Bool

    init(expectedHost: String, expectedKey: String, allowSelfSigned: Bool) {
        self.expectedHost = expectedHost
        self.expectedKey = expectedKey
        self.allowSelfSigned = allowSelfSigned
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard allowSelfSigned,
              challenge.protectionSpace.host.lowercased() == expectedHost else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        SecTrustSetAnchorCertificates(trust, [leaf] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        if !SecTrustEvaluateWithError(trust, nil) {
            SecTrustSetPolicies(trust, SecPolicyCreateBasicX509())
            guard SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
        }
        let fingerprint = WebDAVPinStore.fingerprint(of: leaf)
        if let pinned = WebDAVPinStore.savedFingerprint(for: expectedKey) {
            guard pinned == fingerprint else {
                WebDAVTrustState.shared.setPending(
                    WebDAVClient.CertificateChange(
                        key: expectedKey,
                        host: challenge.protectionSpace.host,
                        fingerprint: fingerprint
                    ),
                    for: expectedKey
                )
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
        } else {
            WebDAVPinStore.save(fingerprint, for: expectedKey)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

/// The certificate the user did not trust yet, waiting for confirmation.
private final class WebDAVTrustState {
    static let shared = WebDAVTrustState()
    private let lock = NSLock()
    private var pendingByKey: [String: WebDAVClient.CertificateChange] = [:]

    func setPending(_ change: WebDAVClient.CertificateChange, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        pendingByKey[key] = change
    }

    func pending(for key: String) -> WebDAVClient.CertificateChange? {
        lock.lock()
        defer { lock.unlock() }
        return pendingByKey[key]
    }

    func clearPending(for key: String) {
        lock.lock()
        defer { lock.unlock() }
        pendingByKey[key] = nil
    }

    func clearPendingAll() {
        lock.lock()
        defer { lock.unlock() }
        pendingByKey.removeAll()
    }
}

/// Keeps the SHA-256 fingerprint of each WebDAV host's certificate in the keychain.
private enum WebDAVPinStore {
    private static let service = "com.lunbatic.muse-accounts.webdav-trust"

    static func fingerprint(of certificate: SecCertificate) -> String {
        let data = SecCertificateCopyData(certificate) as Data
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func savedFingerprint(for key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ fingerprint: String, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(fingerprint.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Whether at least one host's certificate is remembered.
    static func hasSavedFingerprint() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// Every host whose certificate is remembered, sorted for a stable list.
    static func savedHosts() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else {
            return []
        }
        let items = result as? [[String: Any]] ?? []
        let hosts = items.compactMap { $0[kSecAttrAccount as String] as? String }
        return hosts.sorted()
    }

    /// Removes every remembered fingerprint under this service.
    static func removeAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Keeps the WebDAV settings, with the password in the keychain rather than in preferences.
enum WebDAVSettings {
    private static let addressKey = "muse-accounts:ios:webdav-folder:v1"
    private static let userKey = "muse-accounts:ios:webdav-user:v1"
    private static let filenameKey = "muse-accounts:ios:webdav-filename:v1"
    private static let allowSelfSignedKey = "muse-accounts:ios:webdav-allow-self-signed:v1"
    private static let lastSyncKey = "muse-accounts:ios:webdav-last-sync:v1"
    private static let passwordService = "com.lunbatic.muse-accounts.webdav"
    private static let passwordAccount = "password"

    static var folder: String {
        get { UserDefaults.standard.string(forKey: addressKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: addressKey) }
    }

    static var username: String {
        get { UserDefaults.standard.string(forKey: userKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: userKey) }
    }

    static var filename: String {
        get {
            let stored = UserDefaults.standard.string(forKey: filenameKey) ?? ""
            return stored.isEmpty ? "Muse-Accounts-Backup.json" : stored
        }
        set { UserDefaults.standard.set(newValue, forKey: filenameKey) }
    }

    /// Trusts a self-signed certificate for the configured WebDAV address only.
    static var allowSelfSigned: Bool {
        get { UserDefaults.standard.bool(forKey: allowSelfSignedKey) }
        set { UserDefaults.standard.set(newValue, forKey: allowSelfSignedKey) }
    }

    /// When the last upload or download succeeded, if one ever has.
    static var lastSyncAt: Date? {
        get {
            let stored = UserDefaults.standard.double(forKey: lastSyncKey)
            return stored > 0 ? Date(timeIntervalSince1970: stored) : nil
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: lastSyncKey)
            } else {
                UserDefaults.standard.removeObject(forKey: lastSyncKey)
            }
        }
    }

    static var password: String {
        get {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: passwordService,
                kSecAttrAccount as String: passwordAccount,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data else {
                query.removeAll()
                return ""
            }
            return String(data: data, encoding: .utf8) ?? ""
        }
        set {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: passwordService,
                kSecAttrAccount as String: passwordAccount
            ]
            SecItemDelete(query as CFDictionary)
            guard !newValue.isEmpty else { return }
            var addQuery = query
            addQuery[kSecValueData as String] = Data(newValue.utf8)
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    static var config: WebDAVClient.Config {
        WebDAVClient.Config(
            folderURL: folder,
            username: username,
            password: password,
            filename: filename
        )
    }

    static var isConfigured: Bool {
        !folder.isEmpty && !filename.isEmpty
    }
}
