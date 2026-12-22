import Foundation
import Security

/// 令牌保存在本机钥匙串里的读写小工具；空值会删掉旧令牌。
private enum SyncSecretStore {
    static func read(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "token",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else { return nil }
        return text
    }

    static func save(_ value: String, service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "token"
        ]
        SecItemDelete(query as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// GitHub Gist 与通用 HTTP 端点共用的错误提示。
enum GistHTTPSyncError: LocalizedError {
    case missingGistToken
    case missingGistAddress
    case missingHTTPAddress
    case invalidGistAddress
    case invalidHTTPAddress
    case unauthorized
    case noBackup
    case notFound
    case badResponse
    case network(String)
    case server(Int, String?)

    var errorDescription: String? {
        switch self {
        case .missingGistToken:
            return "请先填写 GitHub 令牌。"
        case .missingGistAddress:
            return "请先填写 Gist 地址，或先上传一次自动创建。"
        case .missingHTTPAddress:
            return "请先填写 HTTP 端点地址。"
        case .invalidGistAddress:
            return "Gist 地址看不懂，请填 https://gist.github.com/… 或 Gist ID。"
        case .invalidHTTPAddress:
            return "请填写以 http:// 或 https:// 开头的完整地址。"
        case .unauthorized:
            return "令牌不正确，或没有访问权限。"
        case .noBackup:
            return "这里还没有备份，请先上传一次。"
        case .notFound:
            return "找不到这个 Gist。"
        case .badResponse:
            return "服务器返回的内容看不懂。"
        case .network(let message):
            return message
        case .server(let status, let message):
            if let message, !message.isEmpty { return message }
            return "服务器返回 HTTP \(status)。"
        }
    }
}

/// GitHub Gist 同步：第一次上传时自动创建一个私有 Gist，之后更新同一个文件。
/// 上传和下载的都是现有的加密备份字节，只读写这一个 Gist 文件。
enum GistSyncClient {
    static let apiBase = URL(string: "https://api.github.com")!
    static let backupFilename = "Muse-Accounts-Backup.json"

    struct Config {
        var token: String
        var address: String
    }

    struct UploadResult {
        let message: String
        /// 新建 Gist 的地址，用来存回设置；更新已有 Gist 时为空。
        let address: String?
    }

    /// 从 Gist 地址（或只填 ID）里取出 Gist ID。
    static func gistID(from address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            guard let host = url.host, !host.isEmpty else { return nil }
            guard var last = url.pathComponents.last(where: { $0 != "/" && !$0.isEmpty }) else {
                return nil
            }
            if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
            return last.isEmpty ? nil : last
        }
        guard !trimmed.contains("/"), !trimmed.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        return trimmed
    }

    private static func request(
        url: URL,
        method: String = "GET",
        token: String,
        body: [String: Any]? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 45
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Muse-Accounts-iOS", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw GistHTTPSyncError.badResponse
            }
            return (data, http)
        } catch let error as GistHTTPSyncError {
            throw error
        } catch {
            throw GistHTTPSyncError.network("连不上 GitHub：\(error.localizedDescription)")
        }
    }

    private static func githubMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let text = object["message"] as? String, !text.isEmpty { return text }
        if let errors = object["errors"] as? [[String: Any]] {
            let parts = errors.compactMap { $0["message"] as? String }.filter { !$0.isEmpty }
            if !parts.isEmpty { return parts.joined(separator: "；") }
        }
        return nil
    }

    private static func failure(status: Int, data: Data) -> GistHTTPSyncError {
        let message = githubMessage(from: data)
        if status == 401 || (status == 403 && message == nil) {
            return .unauthorized
        }
        return .server(status, message)
    }

    /// 检查令牌；填了 Gist 地址时顺便确认这个 Gist 和备份文件在不在。
    static func test(_ config: Config) async throws -> String {
        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GistHTTPSyncError.missingGistToken }
        let address = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty {
            guard var components = URLComponents(
                url: apiBase.appendingPathComponent("gists"),
                resolvingAgainstBaseURL: false
            ) else { throw GistHTTPSyncError.badResponse }
            components.queryItems = [URLQueryItem(name: "per_page", value: "1")]
            guard let url = components.url else { throw GistHTTPSyncError.badResponse }
            let (data, http) = try await send(request(url: url, token: token))
            switch http.statusCode {
            case 200:
                return "连接成功，第一次上传会自动创建一个私有 Gist。"
            default:
                throw failure(status: http.statusCode, data: data)
            }
        }
        guard let id = gistID(from: address) else {
            throw GistHTTPSyncError.invalidGistAddress
        }
        let url = apiBase.appendingPathComponent("gists").appendingPathComponent(id)
        let (data, http) = try await send(request(url: url, token: token))
        switch http.statusCode {
        case 200:
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let files = object?["files"] as? [String: Any] ?? [:]
            if files[backupFilename] != nil {
                return "连接成功，这个 Gist 里已有备份文件。"
            }
            if files.isEmpty {
                return "连接成功，这个 Gist 里还没有文件，上传时会写入备份。"
            }
            return "连接成功，上传时会写入备份文件。"
        case 404:
            throw GistHTTPSyncError.notFound
        default:
            throw failure(status: http.statusCode, data: data)
        }
    }

    /// 写入备份：已有 Gist 就更新文件，没有（或已经不在了）就新建一个私有 Gist。
    static func upload(_ config: Config, data: Data) async throws -> UploadResult {
        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GistHTTPSyncError.missingGistToken }
        let content = String(decoding: data, as: UTF8.self)
        let address = config.address.trimmingCharacters(in: .whitespacesAndNewlines)

        if !address.isEmpty {
            guard let id = gistID(from: address) else {
                throw GistHTTPSyncError.invalidGistAddress
            }
            let url = apiBase.appendingPathComponent("gists").appendingPathComponent(id)
            let body: [String: Any] = [
                "description": "Muse Accounts 备份",
                "files": [backupFilename: ["content": content]]
            ]
            let (responseData, http) = try await send(
                request(url: url, method: "PATCH", token: token, body: body)
            )
            switch http.statusCode {
            case 200:
                return UploadResult(
                    message: "已上传 \(data.count) 字节到这个 Gist。",
                    address: nil
                )
            case 404:
                // 这个 Gist 已经不在了，按第一次上传重新建一个私有 Gist。
                break
            default:
                throw failure(status: http.statusCode, data: responseData)
            }
        }

        let body: [String: Any] = [
            "description": "Muse Accounts 备份",
            "public": false,
            "files": [backupFilename: ["content": content]]
        ]
        let (responseData, http) = try await send(
            request(
                url: apiBase.appendingPathComponent("gists"),
                method: "POST",
                token: token,
                body: body
            )
        )
        switch http.statusCode {
        case 200, 201:
            guard let object = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any],
                  let id = object["id"] as? String, !id.isEmpty else {
                throw GistHTTPSyncError.badResponse
            }
            let html = (object["html_url"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let newAddress = html.isEmpty ? "https://gist.github.com/\(id)" : html
            return UploadResult(
                message: "已创建私有 Gist 并上传 \(data.count) 字节。",
                address: newAddress
            )
        default:
            throw failure(status: http.statusCode, data: responseData)
        }
    }

    /// 读回备份文件；GitHub 把大文件截断时再按 raw_url 取完整内容。
    static func download(_ config: Config) async throws -> Data {
        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GistHTTPSyncError.missingGistToken }
        let address = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { throw GistHTTPSyncError.missingGistAddress }
        guard let id = gistID(from: address) else {
            throw GistHTTPSyncError.invalidGistAddress
        }
        let url = apiBase.appendingPathComponent("gists").appendingPathComponent(id)
        let (data, http) = try await send(request(url: url, token: token))
        switch http.statusCode {
        case 200:
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw GistHTTPSyncError.badResponse
            }
            let files = object["files"] as? [String: Any] ?? [:]
            guard let file = backupFile(in: files) else {
                throw GistHTTPSyncError.noBackup
            }
            let truncated = (file["truncated"] as? Bool) ?? false
            if truncated,
               let raw = (file["raw_url"] as? String)?
                   .trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return try await downloadRaw(raw, token: token)
            }
            let content = (file["content"] as? String) ?? ""
            guard !content.isEmpty else { throw GistHTTPSyncError.noBackup }
            return Data(content.utf8)
        case 404:
            throw GistHTTPSyncError.notFound
        default:
            throw failure(status: http.statusCode, data: data)
        }
    }

    private static func backupFile(in files: [String: Any]) -> [String: Any]? {
        if let ours = files[backupFilename] as? [String: Any] { return ours }
        guard files.count == 1, let only = files.values.first as? [String: Any] else { return nil }
        return only
    }

    private static func downloadRaw(_ address: String, token: String) async throws -> Data {
        guard let url = URL(string: address),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw GistHTTPSyncError.badResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 45
        request.setValue("Muse-Accounts-iOS", forHTTPHeaderField: "User-Agent")
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix("github.com") || host.hasSuffix("githubusercontent.com") {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, http) = try await send(request)
        guard http.statusCode == 200, !data.isEmpty else {
            throw failure(status: http.statusCode, data: data)
        }
        return data
    }
}

/// 通用 HTTP 端点同步：PUT 上传、GET 下载，令牌可选，以 Bearer 放进请求头。
/// 上传和下载的同样是现有的加密备份字节，只读写这一个地址。
enum HTTPSyncClient {
    struct Config {
        var token: String
        var address: String
    }

    static func endpointURL(from address: String) -> URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static func request(url: URL, method: String, token: String, body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 45
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("Muse-Accounts-iOS", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw GistHTTPSyncError.badResponse
            }
            return (data, http)
        } catch let error as GistHTTPSyncError {
            throw error
        } catch {
            throw GistHTTPSyncError.network("连不上 HTTP 端点：\(error.localizedDescription)")
        }
    }

    private static func failure(status: Int) -> GistHTTPSyncError {
        if status == 401 || status == 403 { return .unauthorized }
        return .server(status, nil)
    }

    static func test(_ config: Config) async throws -> String {
        let address = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { throw GistHTTPSyncError.missingHTTPAddress }
        guard let url = endpointURL(from: address) else {
            throw GistHTTPSyncError.invalidHTTPAddress
        }
        let (data, http) = try await send(request(url: url, method: "GET", token: config.token))
        switch http.statusCode {
        case 200, 206:
            return "连接成功，端点已有一份 \(data.count) 字节的备份。"
        case 204:
            return "连接成功，端点已经连通，还没有备份。"
        case 404:
            return "连接成功，端点还没有备份，可以直接上传。"
        default:
            throw failure(status: http.statusCode)
        }
    }

    static func upload(_ config: Config, data: Data) async throws -> String {
        let address = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { throw GistHTTPSyncError.missingHTTPAddress }
        guard let url = endpointURL(from: address) else {
            throw GistHTTPSyncError.invalidHTTPAddress
        }
        let (_, http) = try await send(request(url: url, method: "PUT", token: config.token, body: data))
        if (200..<300).contains(http.statusCode) {
            return "已上传 \(data.count) 字节到 HTTP 端点。"
        }
        throw failure(status: http.statusCode)
    }

    static func download(_ config: Config) async throws -> Data {
        let address = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { throw GistHTTPSyncError.missingHTTPAddress }
        guard let url = endpointURL(from: address) else {
            throw GistHTTPSyncError.invalidHTTPAddress
        }
        let (data, http) = try await send(request(url: url, method: "GET", token: config.token))
        switch http.statusCode {
        case 200, 206:
            guard !data.isEmpty else { throw GistHTTPSyncError.noBackup }
            return data
        case 204, 404:
            throw GistHTTPSyncError.noBackup
        default:
            throw failure(status: http.statusCode)
        }
    }
}

/// GitHub Gist 的令牌和地址：令牌在钥匙串，地址在本地偏好。
enum GistSyncSettings {
    private static let addressKey = "muse-accounts:ios:gist-sync-address:v1"
    private static let tokenService = "com.organizationName.Muse-Accounts-iOS.gist-sync"

    static var token: String {
        get { SyncSecretStore.read(service: tokenService) ?? "" }
        set { SyncSecretStore.save(newValue, service: tokenService) }
    }

    static var address: String {
        get { UserDefaults.standard.string(forKey: addressKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: addressKey) }
    }

    static var config: GistSyncClient.Config {
        GistSyncClient.Config(token: token, address: address)
    }
}

/// 通用 HTTP 端点的令牌和地址：令牌在钥匙串，地址在本地偏好。
enum HTTPSyncSettings {
    private static let addressKey = "muse-accounts:ios:http-sync-address:v1"
    private static let tokenService = "com.organizationName.Muse-Accounts-iOS.http-sync"

    static var token: String {
        get { SyncSecretStore.read(service: tokenService) ?? "" }
        set { SyncSecretStore.save(newValue, service: tokenService) }
    }

    static var address: String {
        get { UserDefaults.standard.string(forKey: addressKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: addressKey) }
    }

    static var config: HTTPSyncClient.Config {
        HTTPSyncClient.Config(token: token, address: address)
    }
}
