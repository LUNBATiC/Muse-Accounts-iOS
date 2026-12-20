import Foundation
import Security

/// Uploads and downloads the metadata backup through a WebDAV folder, so a copy can live on
/// a NAS or a cloud disk the user already has. Only the file the app writes is touched.
enum WebDAVClient {
    struct Config {
        var folderURL: String
        var username: String
        var password: String
        var filename: String

        /// The folder with a slash, and the full address of the backup file inside it.
        var fileURL: URL? {
            let trimmedFolder = folderURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedName = filename.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedFolder.isEmpty, !trimmedName.isEmpty else { return nil }
            var text = trimmedFolder
            if !text.hasSuffix("/") { text += "/" }
            text += trimmedName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmedName
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" else {
                return nil
            }
            return url
        }
    }

    enum WebDAVError: LocalizedError {
        case invalidAddress
        case unauthorized
        case noFile
        case server(Int)

        var errorDescription: String? {
            switch self {
            case .invalidAddress:
                "请填写以 https:// 开头的 WebDAV 文件夹地址。"
            case .unauthorized:
                "WebDAV 用户名或应用密码不正确。"
            case .noFile:
                "这个文件夹里还没有备份文件。"
            case .server(let code):
                "WebDAV 服务返回 HTTP \(code)。"
            }
        }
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

    /// Checks the folder: reachable, and whether a backup is already there.
    static func test(_ config: Config) async throws -> String {
        var request = try request(for: config, method: "GET")
        request.setValue("0-", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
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
        let (_, response) = try await URLSession.shared.data(for: request)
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
        let (data, response) = try await URLSession.shared.data(for: request)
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

/// Keeps the WebDAV settings, with the password in the keychain rather than in preferences.
enum WebDAVSettings {
    private static let addressKey = "muse-accounts:ios:webdav-folder:v1"
    private static let userKey = "muse-accounts:ios:webdav-user:v1"
    private static let filenameKey = "muse-accounts:ios:webdav-filename:v1"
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
