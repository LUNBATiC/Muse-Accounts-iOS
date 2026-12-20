import Foundation
import Security

/// Talks to the sync server at sync.shayin.cc.cd, so accounts can be restored
/// after the app is deleted, even on a self-signed install.
enum SyncClient {
    static let baseURL = URL(string: "https://sync.shayin.cc.cd")!

    struct AuthResponse: Codable {
        let token: String
        let expires_at: String
        let email: String
    }

    struct DataResponse: Codable {
        let data: JSONValue?
        let updated_at: String?
    }

    struct ErrorResponse: Codable {
        let error: String
    }

    struct Payload: Codable {
        let accounts: [MuseProfile]
        let settings: AppSettingsBackup?
        let v: Int = 1
    }

    enum JSONValue: Codable {
        case object([String: JSONValue])
        case array([JSONValue])
        case string(String)
        case number(Double)
        case bool(Bool)
        case null

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { self = .null }
            else if let value = try? container.decode(Bool.self) { self = .bool(value) }
            else if let value = try? container.decode(Double.self) { self = .number(value) }
            else if let value = try? container.decode(String.self) { self = .string(value) }
            else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
            else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
            else { throw CocoaError(.coderReadCorrupt) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .object(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .number(let value): try container.encode(value)
            case .bool(let value): try container.encode(value)
            case .null: try container.encodeNil()
            }
        }

        var anyValue: Any {
            switch self {
            case .object(let dict): return dict.mapValues(\.anyValue)
            case .array(let array): return array.map(\.anyValue)
            case .string(let value): return value
            case .number(let value): return value
            case .bool(let value): return value
            case .null: return NSNull()
            }
        }
    }

    // MARK: - Token in the keychain

    private static let tokenService = "com.organizationName.Muse-Accounts-iOS.sync"
    private static let tokenAccount = "authToken"
    private static let emailAccount = "authEmail"

    private static func keychainQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecAttrAccount as String: account
        ]
    }

    /// How long a saved login is expected to last before it has to be renewed.
    static let tokenLifetimeDays = 30

    private static let loginDateKey = "muse-accounts:ios:sync-login-date:v1"

    static func saveToken(_ token: String, email: String) {
        saveValue(token, account: tokenAccount)
        saveValue(email, account: emailAccount)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: loginDateKey)
    }

    static func clearToken() {
        SecItemDelete(keychainQuery(account: tokenAccount) as CFDictionary)
        SecItemDelete(keychainQuery(account: emailAccount) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: loginDateKey)
    }

    /// When the saved login was made, so the settings page can say when it expires.
    static func loginDate() -> Date? {
        let stamp = UserDefaults.standard.double(forKey: loginDateKey)
        guard stamp > 0 else { return nil }
        return Date(timeIntervalSince1970: stamp)
    }

    static func tokenExpiresAt() -> Date? {
        guard let loginDate = loginDate() else { return nil }
        return Calendar.current.date(byAdding: .day, value: tokenLifetimeDays, to: loginDate)
    }

    private static func saveValue(_ value: String, account: String) {
        let query = keychainQuery(account: account)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func readValue(account: String) -> String? {
        var query = keychainQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func storedToken() -> String? {
        readValue(account: tokenAccount)
    }

    static func storedEmail() -> String? {
        readValue(account: emailAccount)
    }

    // MARK: - Requests

    private static func authRequest(path: String, email: String, password: String) async throws -> AuthResponse {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": password])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 201 else {
            throw SyncFailure(message: errorMessage(from: data, status: status))
        }
        return try JSONDecoder().decode(AuthResponse.self, from: data)
    }

    static func register(email: String, password: String) async throws -> AuthResponse {
        try await authRequest(path: "/api/auth/register", email: email, password: password)
    }

    static func login(email: String, password: String) async throws -> AuthResponse {
        try await authRequest(path: "/api/auth/login", email: email, password: password)
    }

    /// What the server holds: the saved backup and when it was last changed.
    struct RemoteData {
        let payload: Payload?
        let updatedAt: Date?
    }

    private static let isoFormatter = ISO8601DateFormatter()

    static func fetchRemoteData() async throws -> RemoteData {
        guard let token = storedToken() else { return RemoteData(payload: nil, updatedAt: nil) }
        var request = URLRequest(url: baseURL.appendingPathComponent("/api/data"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            clearToken()
            throw SyncFailure(message: "登录已过期，请重新登录")
        }
        guard status == 200 else {
            throw SyncFailure(message: errorMessage(from: data, status: status))
        }
        guard let body = try? JSONDecoder().decode(DataResponse.self, from: data) else {
            return RemoteData(payload: nil, updatedAt: nil)
        }
        let updatedAt = body.updated_at.flatMap { isoFormatter.date(from: $0) }
        guard let rawData = body.data else {
            return RemoteData(payload: nil, updatedAt: updatedAt)
        }
        let rawValue = rawData.anyValue
        guard !(rawValue is NSNull) else {
            return RemoteData(payload: nil, updatedAt: updatedAt)
        }
        // 云端字段可能是密文，先在这台手机上解开，再按原来的结构解码。
        let openedValue = try SyncVault.openedPayloadObject(rawValue)
        let payloadData = try JSONSerialization.data(withJSONObject: openedValue)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return RemoteData(payload: try decoder.decode(Payload.self, from: payloadData), updatedAt: updatedAt)
    }

    static func fetchPayload() async throws -> Payload? {
        try await fetchRemoteData().payload
    }

    static func upload(_ payload: Payload) async throws {
        guard let token = storedToken() else { throw SyncFailure(message: "请先登录云同步") }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payloadData = try encoder.encode(payload)
        let payloadObject = try JSONSerialization.jsonObject(with: payloadData)
        // 设了加密口令时，备注和预览离开手机前就是密文。
        let sealedObject = try SyncVault.sealedPayloadObject(payloadObject)
        let body = try JSONSerialization.data(withJSONObject: ["data": sealedObject])
        var request = URLRequest(url: baseURL.appendingPathComponent("/api/data"))
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            clearToken()
            throw SyncFailure(message: "登录已过期，请重新登录")
        }
        guard status == 200 else {
            throw SyncFailure(message: errorMessage(from: data, status: status))
        }
    }

    private static func errorMessage(from data: Data, status: Int) -> String {
        if let error = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
            return error.error
        }
        return "同步失败（\(status)）"
    }
}

struct SyncFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
