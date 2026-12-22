import Foundation
import WebKit

enum CueHTTPError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            return message
        }
    }
}

/// Cue 的 JSON 读取小工具：数字字段也接受接口偶尔返回的字符串数字。
enum CueJSON {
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

    static func uint64(_ value: Any?) -> UInt64? {
        guard let number = number(value), number.isFinite, number >= 0 else { return nil }
        return UInt64(number.rounded())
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
}

/// Cue 的 HTTP 请求：只用该账号自己的网页 Cookie，不写系统共享 Cookie。
@MainActor
enum CueHTTP {
    static let webOrigin = "https://cue.im"
    static let apiOrigin = "https://api.manus.im"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let sessionConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 180
        return configuration
    }()

    private static let session = URLSession(configuration: sessionConfiguration)

    private static func session(for profileID: UUID) -> URLSession {
        ProfileProxySupport.session(
            for: profileID,
            base: sessionConfiguration,
            shared: session
        )
    }

    static func cookieHeader(for profileID: UUID) async -> String {
        let cookies = await cookies(for: profileID)
        let cueCookies = cookies.filter { cookie in
            let domain = cookie.domain
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domain == "cue.im"
                || domain.hasSuffix(".cue.im")
                || domain == "manus.im"
                || domain.hasSuffix(".manus.im")
        }
        guard !cueCookies.isEmpty else { return "" }
        // 路径更长的 Cookie 排在前面，和浏览器的发送顺序一致。
        return cueCookies
            .sorted { $0.path.count > $1.path.count }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    private static func cookies(for profileID: UUID) async -> [HTTPCookie] {
        guard #available(iOS 17.0, *) else { return [] }
        let store = WKWebsiteDataStore(forIdentifier: profileID).httpCookieStore
        return await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    private static func storeCookies(from response: HTTPURLResponse, for profileID: UUID) async {
        guard #available(iOS 17.0, *), let url = response.url else { return }
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                headers[key] = value
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        guard !cookies.isEmpty else { return }
        let store = WKWebsiteDataStore(forIdentifier: profileID).httpCookieStore
        for cookie in cookies {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) {
                    continuation.resume()
                }
            }
        }
    }

    /// 从该账号的 Cookie 里取 Cue 的登录令牌；优先 cue_session_id。
    static func token(from cookieHeader: String) -> String? {
        for target in ["cue_session_id", "session_id"] {
            for part in cookieHeader.split(separator: ";") {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let equal = trimmed.firstIndex(of: "=") else { continue }
                let name = trimmed[..<equal].trimmingCharacters(in: .whitespacesAndNewlines)
                guard name.caseInsensitiveCompare(target) == .orderedSame else { continue }
                let rawValue = trimmed[trimmed.index(after: equal)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard !rawValue.isEmpty else { continue }
                let decoded = rawValue.removingPercentEncoding ?? rawValue
                if !decoded.isEmpty { return decoded }
            }
        }
        return nil
    }

    private static func headers(cookieHeader: String, token: String?) -> [String: String] {
        var headers: [String: String] = [
            "Origin": webOrigin,
            "Referer": "\(webOrigin)/",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": userAgent,
            "connect-protocol-version": "1",
            "x-product-name": "manus-agents",
            "x-client-type": "web",
            "x-client-locale": "zh-CN",
            "x-client-id": UUID().uuidString.lowercased()
        ]
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanCookie.isEmpty {
            headers["Cookie"] = cleanCookie
        }
        if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            headers["Authorization"] = "Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        return headers
    }

    static func rpc(
        profileID: UUID,
        method: String,
        body: [String: Any],
        cookieHeader: String,
        token: String?,
        timeout: TimeInterval = 25
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        guard let url = URL(string: "\(apiOrigin)/\(method)") else {
            throw CueHTTPError.message("Cue RPC 地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        for (key, value) in headers(cookieHeader: cookieHeader, token: token) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session(for: profileID).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CueHTTPError.message("Cue RPC 返回无效响应")
        }
        await storeCookies(from: http, for: profileID)
        return (data, http)
    }

    static func getJSON(
        profileID: UUID,
        path: String,
        query: [URLQueryItem],
        cookieHeader: String,
        token: String?,
        timeout: TimeInterval = 20
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        guard var components = URLComponents(string: apiOrigin + path) else {
            throw CueHTTPError.message("Cue 地址无效")
        }
        components.queryItems = query
        guard let url = components.url else {
            throw CueHTTPError.message("Cue 地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        for (key, value) in headers(cookieHeader: cookieHeader, token: token) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await session(for: profileID).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CueHTTPError.message("Cue 返回无效响应")
        }
        await storeCookies(from: http, for: profileID)
        return (data, http)
    }

    static func fetchMedia(
        profileID: UUID,
        urlString: String,
        cookieHeader: String,
        maxBytes: Int
    ) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(webOrigin, forHTTPHeaderField: "Origin")
        request.setValue("\(webOrigin)/", forHTTPHeaderField: "Referer")
        if isFirstParty(url), !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        guard let (data, response) = try? await session(for: profileID).data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty,
              data.count <= maxBytes else {
            return nil
        }
        return data
    }

    static func isFirstParty(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "cue.im"
            || host.hasSuffix(".cue.im")
            || host == "manus.im"
            || host.hasSuffix(".manus.im")
            || host.hasSuffix(".cue.ai")
            || host.hasSuffix(".manus.ai")
    }
}
