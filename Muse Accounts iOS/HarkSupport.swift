import Foundation
import WebKit

enum HarkHTTPError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            return message
        }
    }
}

/// Hark 的 JSON 读取小工具：只接受真正的内容，不把布尔值当成数字。
enum HarkJSON {
    static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func number(_ value: Any?) -> Double? {
        guard let value, !(value is Bool), let number = value as? NSNumber else { return nil }
        return number.doubleValue
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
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
}

/// Hark 的 HTTP 请求：只用该账号自己的网页 Cookie，不写系统共享 Cookie。
@MainActor
enum HarkHTTP {
    static let origin = "https://app.hark.com"
    static let apiBase = "https://app.hark.com/api"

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
        let harkCookies = cookies.filter { cookie in
            let domain = cookie.domain
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domain == "hark.com" || domain.hasSuffix(".hark.com")
        }
        guard !harkCookies.isEmpty else { return "" }
        // 路径更长的 Cookie 排在前面，和浏览器的发送顺序一致。
        return harkCookies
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

    /// 平台在响应里换了 Cookie 时写回该账号自己的存储，下一次仍取到同一份登录态。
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

    static func send(
        profileID: UUID,
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        jsonBody: Any? = nil,
        cookieHeader: String,
        accept: String = "application/json",
        timeout: TimeInterval = 15
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        guard var components = URLComponents(string: apiBase + path) else {
            throw HarkHTTPError.message("Hark 地址无效")
        }
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw HarkHTTPError.message("Hark 地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }
        let (data, response) = try await session(for: profileID).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HarkHTTPError.message("Hark 返回无效响应")
        }
        await storeCookies(from: http, for: profileID)
        return (data, http)
    }

    static func upload(
        profileID: UUID,
        urlString: String,
        data: Data,
        contentType: String,
        timeout: TimeInterval = 120
    ) async throws -> HTTPURLResponse {
        guard let url = URL(string: urlString) else {
            throw HarkHTTPError.message("Hark 上传地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = timeout
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let (_, response) = try await session(for: profileID).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HarkHTTPError.message("Hark 上传返回无效响应")
        }
        return http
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
        request.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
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
        return host == "hark.com" || host.hasSuffix(".hark.com")
    }
}
