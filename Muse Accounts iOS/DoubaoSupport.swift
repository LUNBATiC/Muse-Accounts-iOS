import Foundation
import WebKit

enum DoubaoHTTPError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            return message
        }
    }
}

/// 小豆的 JSON 读取小工具：数字字段也接受接口偶尔返回的字符串数字。
enum DoubaoJSON {
    static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 流式回复的增量文字：不裁剪首尾空白，免得把单词之间的空格删掉。
    static func rawString(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }

    /// 接口里的 ID 可能是文字，也可能是数字，都统一成字符串。
    static func identifier(_ value: Any?) -> String? {
        if let text = string(value) { return text }
        guard let value, !(value is Bool), let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        if double.isFinite, double == double.rounded(), double >= 0, double < 9_007_199_254_740_992 {
            return String(Int64(double))
        }
        return number.stringValue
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

/// 小豆的 HTTP 请求：只用该账号自己网页数据存储里的 Cookie，不写系统共享 Cookie。
@MainActor
enum DoubaoHTTP {
    static let webOrigin = "https://www.doubao.com"
    static let passportBase = "https://www.doubao.com/passport"
    static let apiBase = "https://www.doubao.com/samantha"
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

    static func cookieHeader(for profileID: UUID) async -> String {
        let cookies = await cookies(for: profileID)
        let doubaoCookies = cookies.filter { cookie in
            let domain = cookie.domain
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domain == "doubao.com" || domain.hasSuffix(".doubao.com")
        }
        guard !doubaoCookies.isEmpty else { return "" }
        // 路径更长的 Cookie 排在前面，和浏览器的发送顺序一致。
        return doubaoCookies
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

    /// 平台在响应里换了 Cookie（登录成功、扫码确认）时写回该账号自己的网页存储。
    static func storeCookies(from response: HTTPURLResponse, for profileID: UUID) async {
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

    static func makeRequest(
        url: URL,
        method: String,
        jsonBody: Any?,
        cookieHeader: String,
        accept: String,
        timeout: TimeInterval
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        let cleanCookie = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanCookie.isEmpty {
            request.setValue(cleanCookie, forHTTPHeaderField: "Cookie")
        }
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

    static func request(
        profileID: UUID,
        method: String,
        url: URL,
        jsonBody: Any? = nil,
        accept: String = "application/json",
        cookieHeader: String? = nil,
        timeout: TimeInterval = 20
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let header: String
        if let cookieHeader {
            header = cookieHeader
        } else {
            header = await Self.cookieHeader(for: profileID)
        }
        let request = makeRequest(
            url: url,
            method: method,
            jsonBody: jsonBody,
            cookieHeader: header,
            accept: accept,
            timeout: timeout
        )
        let (data, response) = try await session(for: profileID).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DoubaoHTTPError.message("小豆返回无效响应")
        }
        await storeCookies(from: http, for: profileID)
        return (data, http)
    }
}
