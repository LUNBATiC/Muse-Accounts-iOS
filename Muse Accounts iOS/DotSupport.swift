import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

enum DotHTTPError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            return message
        }
    }
}

/// Dot 的 JSON 读取小工具：数字字段也接受接口偶尔返回的字符串数字。
enum DotJSON {
    static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func number(_ value: Any?) -> Double? {
        guard let value, !(value is Bool) else { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let number = Double(trimmed), number.isFinite else {
                return nil
            }
            return number
        }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func objectArray(_ value: Any?) -> [[String: Any]] {
        (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    static func object(from data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func string(from object: Any) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .fragmentsAllowed]
        ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func snippet(_ data: Data, limit: Int = 180) -> String {
        guard let text = String(data: data, encoding: .utf8) else { return "" }
        let collapsed = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(collapsed.prefix(limit))
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoFormatterPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let httpFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    /// 支持秒或毫秒时间戳，以及常见的 ISO 与 HTTP 日期文字。
    static func date(_ value: Any?) -> Date? {
        guard let value else { return nil }
        if let number = number(value) {
            return epochDate(number)
        }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let parsed = isoFormatter.date(from: trimmed) { return parsed }
            if let parsed = isoFormatterPlain.date(from: trimmed) { return parsed }
            if let parsed = httpFormatter.date(from: trimmed) { return parsed }
        }
        return nil
    }

    static func epochDate(_ raw: Double) -> Date? {
        guard raw.isFinite, raw > 0 else { return nil }
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        guard seconds > 1_000_000_000, seconds < 10_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

/// Dot 的令牌按账号保存在这台手机的钥匙串里，不进资料备份。
@MainActor
enum DotKeychain {
    static let service = "com.organizationName.Muse-Accounts-iOS.dot"

    private static func account(_ profileID: UUID) -> String {
        profileID.uuidString
    }

    static func loadTokens(for profileID: UUID) -> DotTokens? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(profileID),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(DotTokens.self, from: data)
    }

    static func saveTokens(_ tokens: DotTokens, for profileID: UUID) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(profileID)
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func deleteTokens(for profileID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(profileID)
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func hasTokens(for profileID: UUID) -> Bool {
        loadTokens(for: profileID) != nil
    }
}

/// OAuth PKCE：随机 verifier、S256 challenge 与 state，全部只留在这台手机上。
enum DotPKCE {
    static func codeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    static func state() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum DotCallbackResult {
    case code(String)
    case cancelled
    case failed(String)
}

enum DotLoginOutcome {
    case success(DotTokens)
    case cancelled
    case failed(String)
}

enum DotTokenOutcome {
    case success(DotTokens)
    case needsAuth(String)
    case failed(String)
}

/// 让系统浏览器（ASWebAuthenticationSession）挂在当前窗口上。
@MainActor
final class DotAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = DotAuthPresenter()
    var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }),
           let window = active.windows.first(where: { $0.isKeyWindow }) ?? active.windows.first {
            return window
        }
        if let window = scenes.flatMap(\.windows).first {
            return window
        }
        return ASPresentationAnchor()
    }
}

/// Dot 的系统浏览器登录：OAuth PKCE 与回调，换到的令牌只存进这个账号的钥匙串。
@MainActor
enum DotOAuth {
    static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    static let callbackScheme = "museaccounts"
    static let redirectURI = "museaccounts://dot/callback"
    static let scope = "openid profile email offline_access"
    static let authorizationEndpoint = "https://auth.openai.com/oauth/authorize"
    static let tokenEndpoint = "https://auth.openai.com/oauth/token"

    static func authorizationURL(verifier: String, state: String) -> URL? {
        guard var components = URLComponents(string: authorizationEndpoint) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: DotPKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        return components.url
    }

    /// 打开系统浏览器登录，等回调后换令牌并写进钥匙串；用户取消时返回 .cancelled。
    static func login(profileID: UUID) async -> DotLoginOutcome {
        let verifier = DotPKCE.codeVerifier()
        let state = DotPKCE.state()
        guard let url = authorizationURL(verifier: verifier, state: state) else {
            return .failed("Dot 登录地址无效")
        }
        let callback: DotCallbackResult = await withCheckedContinuation { continuation in
            let authSession = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { callbackURL, error in
                Task { @MainActor in
                    if let error = error as? ASWebAuthenticationSessionError,
                       error.code == .canceledLogin {
                        continuation.resume(returning: .cancelled)
                    } else if let error {
                        continuation.resume(
                            returning: .failed("Dot 登录失败：\(error.localizedDescription)")
                        )
                    } else if let callbackURL {
                        continuation.resume(
                            returning: parseCallback(callbackURL, expectedState: state)
                        )
                    } else {
                        continuation.resume(returning: .failed("Dot 登录没有回调"))
                    }
                }
            }
            authSession.presentationContextProvider = DotAuthPresenter.shared
            authSession.prefersEphemeralWebBrowserSession = false
            DotAuthPresenter.shared.session = authSession
            if !authSession.start() {
                DotAuthPresenter.shared.session = nil
                continuation.resume(returning: .failed("无法打开系统浏览器登录"))
            }
        }
        DotAuthPresenter.shared.session = nil
        switch callback {
        case .cancelled:
            return .cancelled
        case .failed(let message):
            return .failed(message)
        case .code(let code):
            switch await exchange(code: code, verifier: verifier, profileID: profileID) {
            case .success(let tokens):
                DotKeychain.saveTokens(tokens, for: profileID)
                return .success(tokens)
            case .needsAuth(let message), .failed(let message):
                return .failed(message)
            }
        }
    }

    /// 处理回调地址：校验 state，读出授权码或错误。
    private static func parseCallback(_ url: URL, expectedState: String) -> DotCallbackResult {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failed("Dot 登录回调无效")
        }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value { values[item.name] = value }
        }
        if let error = values["error"], !error.isEmpty {
            let description = values["error_description"]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failed(
                description.isEmpty ? "Dot 登录失败：\(error)" : "Dot 登录失败：\(description)"
            )
        }
        let returnedState = values["state"] ?? ""
        guard !returnedState.isEmpty, returnedState == expectedState else {
            return .failed("Dot 登录回调的 state 不匹配")
        }
        guard let code = values["code"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
            return .failed("Dot 登录没有返回授权码")
        }
        return .code(code)
    }

    static func exchange(
        code: String,
        verifier: String,
        profileID: UUID
    ) async -> DotTokenOutcome {
        let body: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", verifier)
        ]
        return await requestTokens(body: body, profileID: profileID, label: "Dot 换取令牌")
    }

    static func refresh(_ tokens: DotTokens, profileID: UUID) async -> DotTokenOutcome {
        guard let refreshToken = tokens.refreshToken?
            .trimmingCharacters(in: .whitespacesAndNewlines), !refreshToken.isEmpty else {
            return .needsAuth("Dot 登录已过期")
        }
        let body: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("client_id", clientID),
            ("refresh_token", refreshToken),
            ("scope", scope)
        ]
        switch await requestTokens(body: body, profileID: profileID, label: "Dot 刷新令牌") {
        case .success(var updated):
            let keptRefresh = updated.refreshToken?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if keptRefresh.isEmpty {
                updated.refreshToken = tokens.refreshToken
            }
            return .success(updated)
        case .needsAuth(let message):
            return .needsAuth(message)
        case .failed(let message):
            return .failed(message)
        }
    }

    private static func requestTokens(
        body: [(String, String)],
        profileID: UUID,
        label: String
    ) async -> DotTokenOutcome {
        guard let url = URL(string: tokenEndpoint) else {
            return .failed("\(label)地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(DotHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = formBody(body)
        do {
            let (data, response) = try await DotHTTP.session(for: profileID).data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failed("\(label)返回无效响应")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth("Dot 登录已失效")
            }
            let object = DotJSON.object(from: data) as? [String: Any]
            if http.statusCode == 400, let error = DotJSON.string(object?["error"]) {
                if error == "invalid_grant" || error == "invalid_token" {
                    let message = DotJSON.string(object?["error_description"]) ?? ""
                    return .needsAuth(message.isEmpty ? "Dot 登录已过期" : message)
                }
            }
            guard (200..<300).contains(http.statusCode) else {
                let snippet = DotJSON.snippet(data)
                let detail = snippet.isEmpty ? "" : "：\(snippet)"
                return .failed("\(label)返回 HTTP \(http.statusCode)\(detail)")
            }
            guard let object, let accessToken = DotJSON.string(object["access_token"]) else {
                return .failed("\(label)没有返回访问令牌")
            }
            let tokenType = DotJSON.string(object["token_type"]) ?? "Bearer"
            let expiresIn = DotJSON.number(object["expires_in"]) ?? 3600
            let lifetime = min(max(expiresIn, 60), 60 * 60 * 24 * 30)
            return .success(
                DotTokens(
                    accessToken: accessToken,
                    refreshToken: DotJSON.string(object["refresh_token"]),
                    tokenType: tokenType,
                    scope: DotJSON.string(object["scope"]),
                    expiresAt: Date().addingTimeInterval(lifetime)
                )
            )
        } catch {
            return .failed("\(label)请求失败：\(error.localizedDescription)")
        }
    }

    private static func formBody(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let text = pairs
            .map { name, value in
                "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
            }
            .joined(separator: "&")
        return Data(text.utf8)
    }
}

enum DotHTTPResult {
    case ok(data: Data, response: HTTPURLResponse)
    case needsAuth(String)
    case forbidden(String)
    case riskControl(String)
    case quotaExceeded(resetAt: Date?, message: String)
    case unavailable(String)
}

/// Dot 的 HTTP 请求：只带该账号钥匙串里的访问令牌，不读写系统共享 Cookie。
@MainActor
enum DotHTTP {
    static let webOrigin = "https://chatgpt.com"
    static let apiBase = "https://chatgpt.com/backend-api"
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static let sessionConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        return configuration
    }()

    static let session = URLSession(configuration: sessionConfiguration)

    static func session(for profileID: UUID) -> URLSession {
        ProfileProxySupport.session(
            for: profileID,
            base: sessionConfiguration,
            shared: session
        )
    }

    private static let streamConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        return configuration
    }()

    static let streamSession = URLSession(configuration: streamConfiguration)

    static func streamSession(for profileID: UUID) -> URLSession {
        ProfileProxySupport.session(
            for: profileID,
            base: streamConfiguration,
            shared: streamSession
        )
    }

    static func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    /// 取该账号的令牌；快过期时先用刷新令牌换一份新的，换不到就标成需要重新登录。
    static func tokens(for profileID: UUID) async -> DotTokenOutcome {
        guard let stored = DotKeychain.loadTokens(for: profileID) else {
            return .needsAuth("尚未登录 Dot")
        }
        guard stored.isExpired else { return .success(stored) }
        let refreshToken = stored.refreshToken?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !refreshToken.isEmpty else {
            return .needsAuth("Dot 登录已过期")
        }
        switch await DotOAuth.refresh(stored, profileID: profileID) {
        case .success(let updated):
            DotKeychain.saveTokens(updated, for: profileID)
            return .success(updated)
        case .needsAuth(let message):
            return .needsAuth(message)
        case .failed(let message):
            return .failed(message)
        }
    }

    /// 不管本地令牌看起来有没有过期，都用刷新令牌换一次。
    static func forceRefresh(for profileID: UUID) async -> DotTokenOutcome {
        guard let stored = DotKeychain.loadTokens(for: profileID) else {
            return .needsAuth("尚未登录 Dot")
        }
        let refreshToken = stored.refreshToken?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !refreshToken.isEmpty else {
            return .needsAuth("Dot 登录已过期")
        }
        switch await DotOAuth.refresh(stored, profileID: profileID) {
        case .success(let updated):
            DotKeychain.saveTokens(updated, for: profileID)
            return .success(updated)
        case .needsAuth(let message):
            return .needsAuth(message)
        case .failed(let message):
            return .failed(message)
        }
    }

    static func makeRequest(
        url: URL,
        method: String,
        jsonBody: Any?,
        accept: String,
        timeout: TimeInterval,
        tokens: DotTokens
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        let type = tokens.tokenType.trimmingCharacters(in: .whitespacesAndNewlines)
        request.setValue(
            "\(type.isEmpty ? "Bearer" : type) \(tokens.accessToken)",
            forHTTPHeaderField: "Authorization"
        )
        request.setValue(webOrigin, forHTTPHeaderField: "Origin")
        request.setValue("\(webOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        return request
    }

    /// 发一次请求：401 时换一份新令牌再试一次，其余结果交给调用方分别处理。
    static func request(
        profileID: UUID,
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        jsonBody: Any? = nil,
        accept: String = "application/json",
        timeout: TimeInterval = 20,
        label: String
    ) async -> DotHTTPResult {
        guard var components = URLComponents(string: apiBase + path) else {
            return .unavailable("Dot 地址无效")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            return .unavailable("Dot 地址无效")
        }
        for attempt in 0..<2 {
            let token: DotTokens
            switch await tokens(for: profileID) {
            case .success(let value):
                token = value
            case .needsAuth(let message):
                return .needsAuth(message)
            case .failed(let message):
                return .unavailable(message)
            }
            let request = makeRequest(
                url: url,
                method: method,
                jsonBody: jsonBody,
                accept: accept,
                timeout: timeout,
                tokens: token
            )
            do {
                let (data, response) = try await session(for: profileID).data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    return .unavailable("Dot 返回无效响应")
                }
                if http.statusCode == 401, attempt == 0 {
                    switch await forceRefresh(for: profileID) {
                    case .success:
                        continue
                    case .needsAuth(let message):
                        return .needsAuth(message)
                    case .failed(let message):
                        return .unavailable(message)
                    }
                }
                return interpret(data: data, response: http, label: label)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    return .unavailable("已停止")
                }
                return .unavailable("\(label)请求失败：\(error.localizedDescription)")
            }
        }
        return .unavailable("\(label)请求失败")
    }

    static func interpret(
        data: Data,
        response: HTTPURLResponse,
        label: String
    ) -> DotHTTPResult {
        let status = response.statusCode
        let object = DotJSON.object(from: data) as? [String: Any]
        let info = errorInfo(from: object)
        let code = info.code.lowercased()
        let message = info.message
        let text = String(data: data, encoding: .utf8)?.lowercased() ?? ""

        if status == 401 {
            return .needsAuth(
                message.isEmpty ? "Dot 登录已过期" : "Dot 登录已过期：\(message)"
            )
        }
        if isRiskControl(
            status: status,
            code: code,
            message: message.lowercased(),
            text: text
        ) {
            return .riskControl(
                message.isEmpty ? "Dot 触发了风控验证" : "Dot 触发风控验证：\(message)"
            )
        }
        if status == 403 {
            return .forbidden(
                message.isEmpty ? "Dot 无权限访问" : "Dot 无权限：\(message)"
            )
        }
        if status == 429 {
            let reset = quotaResetDate(from: object, response: response)
            let looksLikeQuota = code.contains("quota")
                || code.contains("limit")
                || code.contains("insufficient")
                || code.contains("exhaust")
                || message.contains("额度")
                || message.lowercased().contains("quota")
                || message.lowercased().contains("limit")
                || reset != nil
            if looksLikeQuota {
                return .quotaExceeded(resetAt: reset, message: message)
            }
            return .unavailable(
                message.isEmpty ? "Dot 请求过多（HTTP 429）" : "Dot 请求过多：\(message)"
            )
        }
        guard (200..<300).contains(status) else {
            if !message.isEmpty {
                return .unavailable("\(label)返回 HTTP \(status)：\(message)")
            }
            let snippet = DotJSON.snippet(data)
            return .unavailable(
                snippet.isEmpty
                    ? "\(label)返回 HTTP \(status)"
                    : "\(label)返回 HTTP \(status)：\(snippet)"
            )
        }
        return .ok(data: data, response: response)
    }

    /// 从错误响应或 Retry-After 里找出额度窗口的重置时间。
    static func quotaResetDate(
        from object: [String: Any]?,
        response: HTTPURLResponse?
    ) -> Date? {
        if let object {
            let keys = [
                "reset_at", "resets_at", "resetAt", "resetsAt",
                "reset_time", "resetTime", "expires_at", "expiresAt"
            ]
            for key in keys {
                if let date = DotJSON.date(object[key]) { return date }
            }
            for key in ["retry_after", "retryAfter"] {
                if let date = retryAfterDate(object[key]) { return date }
            }
            if let window = object["window"] as? [String: Any] {
                for key in ["reset_at", "resets_at", "resetAt", "resetsAt"] {
                    if let date = DotJSON.date(window[key]) { return date }
                }
            }
            if let data = object["data"] as? [String: Any] {
                if let date = quotaResetDate(from: data, response: nil) { return date }
            }
        }
        if let header = response?.value(forHTTPHeaderField: "Retry-After") {
            if let date = retryAfterDate(header) { return date }
        }
        return nil
    }

    private static func errorInfo(
        from object: [String: Any]?
    ) -> (code: String, message: String) {
        guard let object else { return ("", "") }
        var code = DotJSON.string(object["code"])
            ?? DotJSON.string(object["error_code"])
            ?? DotJSON.string(object["errorCode"])
            ?? ""
        var message = DotJSON.string(object["message"])
            ?? DotJSON.string(object["detail"])
            ?? DotJSON.string(object["error_description"])
            ?? ""
        if let nested = object["error"] as? [String: Any] {
            if code.isEmpty {
                code = DotJSON.string(nested["code"]) ?? DotJSON.string(nested["type"]) ?? ""
            }
            if message.isEmpty {
                message = DotJSON.string(nested["message"]) ?? ""
            }
        } else if code.isEmpty, let errorText = DotJSON.string(object["error"]) {
            code = errorText
        }
        if let data = object["data"] as? [String: Any] {
            let inner = errorInfo(from: data)
            if code.isEmpty { code = inner.code }
            if message.isEmpty { message = inner.message }
        }
        return (code, message)
    }

    private static func isRiskControl(
        status: Int,
        code: String,
        message: String,
        text: String
    ) -> Bool {
        let signals = [
            "risk", "challenge", "verify", "verification", "captcha",
            "cloudflare", "suspicious", "blocked", "风控", "验证", "人机"
        ]
        if signals.contains(where: { code.contains($0) || message.contains($0) }) {
            return true
        }
        if status == 403 || status == 429 {
            let htmlSignals = [
                "cf-chl", "challenge-platform", "captcha", "just a moment",
                "cf-turnstile", "verify you are human"
            ]
            if htmlSignals.contains(where: { text.contains($0) }) { return true }
        }
        return false
    }

    private static func retryAfterDate(_ value: Any?) -> Date? {
        guard let value else { return nil }
        if let number = DotJSON.number(value), number.isFinite, number > 0 {
            if number < 1_000_000_000 {
                return Date().addingTimeInterval(number)
            }
            return DotJSON.date(value)
        }
        return DotJSON.date(value)
    }
}
