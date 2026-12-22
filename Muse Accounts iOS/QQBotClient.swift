import Foundation

/// 回复 QQ 时的目标：私聊某个用户，或在某个群里回复。
enum QQTarget: Equatable {
    case user(String)
    case group(String)
}

/// QQ 机器人官方 API：换取访问令牌、获取 WebSocket 网关、发送回复。
actor QQBotClient {
    private static let apiBase = "https://api.bot.qq.com"
    private static let tokenFallbackBase = "https://bots.qq.com"

    private let appID: String
    private let clientSecret: String
    private let session: URLSession
    private var token: String?
    private var tokenExpiresAt: Date = .distantPast

    init(appID: String, clientSecret: String) {
        self.appID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        self.session = URLSession(configuration: configuration)
    }

    // MARK: - 访问令牌

    /// 每次取令牌都可能重新换一个；离过期不到 60 秒就提前换新。
    func accessToken() async throws -> String {
        if let token, Date().addingTimeInterval(60) < tokenExpiresAt {
            return token
        }
        return try await refreshToken()
    }

    private func refreshToken() async throws -> String {
        guard !appID.isEmpty, !clientSecret.isEmpty else {
            throw RemoteChatError.server("请先填写 QQ 机器人的 AppID 和 AppSecret。")
        }
        let body: [String: Any] = ["appId": appID, "clientSecret": clientSecret]
        var lastError: Error = RemoteChatError.badResponse
        for base in [Self.apiBase, Self.tokenFallbackBase] {
            guard let url = URL(string: "\(base)/app/getAppAccessToken") else { continue }
            do {
                let json = try await Self.requestJSON(
                    session: session,
                    url: url,
                    method: "POST",
                    body: body
                )
                let token = (json["access_token"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !token.isEmpty else {
                    lastError = RemoteChatError.server("QQ 没有返回访问令牌，请检查 AppID 和 AppSecret。")
                    continue
                }
                let expires = Self.seconds(from: json["expires_in"]) ?? 7200
                self.token = token
                self.tokenExpiresAt = Date().addingTimeInterval(max(30, expires))
                return token
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: - 网关

    func gatewayURL() async throws -> URL {
        try await withToken { token in
            var lastError: Error = RemoteChatError.badResponse
            for path in ["/gateway", "/gateway/bot"] {
                guard let url = URL(string: "\(Self.apiBase)\(path)") else { continue }
                do {
                    let json = try await Self.requestJSON(
                        session: self.session,
                        url: url,
                        method: "GET",
                        token: token
                    )
                    if let text = (json["url"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       let gateway = URL(string: text) {
                        return gateway
                    }
                    lastError = RemoteChatError.server("QQ 没有返回可用的网关地址。")
                } catch RemoteChatError.unauthorized {
                    throw RemoteChatError.unauthorized
                } catch {
                    lastError = error
                }
            }
            throw lastError
        }
    }

    // MARK: - 发消息

    /// 被动回复一条消息；同一条来信的多段回复要带同一个 msg_id 和递增的 msg_seq。
    func sendText(to target: QQTarget, content: String, msgID: String, msgSeq: Int) async throws {
        let path: String
        switch target {
        case .user(let openID):
            let encoded = openID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? openID
            path = "/v2/users/\(encoded)/messages"
        case .group(let openID):
            let encoded = openID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? openID
            path = "/v2/groups/\(encoded)/messages"
        }
        guard let url = URL(string: "\(Self.apiBase)\(path)") else {
            throw RemoteChatError.badResponse
        }
        let body: [String: Any] = [
            "msg_type": 0,
            "content": content,
            "msg_id": msgID,
            "msg_seq": msgSeq
        ]
        _ = try await withToken { token in
            try await Self.requestJSON(
                session: self.session,
                url: url,
                method: "POST",
                body: body,
                token: token
            )
        }
    }

    // MARK: - 请求

    /// 令牌过期时（401/403）换一次令牌再重试。
    private func withToken<T>(_ work: (String) async throws -> T) async throws -> T {
        let token = try await accessToken()
        do {
            return try await work(token)
        } catch RemoteChatError.unauthorized {
            self.token = nil
            tokenExpiresAt = .distantPast
            _ = try await refreshToken()
            let refreshed = try await accessToken()
            return try await work(refreshed)
        }
    }

    private static func requestJSON(
        session: URLSession,
        url: URL,
        method: String,
        body: [String: Any]? = nil,
        token: String? = nil,
        timeout: TimeInterval = 20
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let token, !token.isEmpty {
            request.setValue("QQBot \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw RemoteChatError.server("连不上 QQ 服务器：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else { throw RemoteChatError.badResponse }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if http.statusCode == 401 || http.statusCode == 403 { throw RemoteChatError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            let message = (json?["message"] as? String) ?? (json?["msg"] as? String) ?? ""
            throw RemoteChatError.server(
                message.isEmpty ? "QQ 服务器返回 \(http.statusCode)。" : message
            )
        }
        if data.isEmpty { return [:] }
        guard let json else { throw RemoteChatError.badResponse }
        return json
    }

    private static func seconds(from value: Any?) -> TimeInterval? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return TimeInterval(text) }
        return nil
    }
}
