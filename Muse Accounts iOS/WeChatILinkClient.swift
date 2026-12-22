import Foundation

/// 微信扫码绑定后的机器人凭据：机器人令牌、机器人 ID、服务器地址和扫码用户 ID。
struct WeChatBotCredentials: Codable, Equatable {
    var botToken: String
    var botID: String
    var baseURL: String
    var userID: String
}

/// 微信登录二维码：code 用来查扫码状态，content 画成二维码给用户扫。
struct WeChatLoginQRCode: Equatable {
    let code: String
    let content: String
}

/// 微信扫码登录这一步的结果。
enum WeChatLoginState: Equatable {
    case waiting
    case scanned
    case confirmed(WeChatBotCredentials)
    case expired
    case needsVerifyCode
    case verifyCodeBlocked
    case redirect(host: String)
    case binded
}

/// 从微信收到的一条用户消息，回复时要带上它自己的 context_token。
struct WeChatInbound: Equatable {
    let senderID: String
    let text: String
    let contextToken: String
}

struct WeChatUpdatesPage: Equatable {
    let messages: [WeChatInbound]
    let cursor: String?
}

/// 微信官方 iLink Bot API：扫码登录、拉取用户发来的消息、把群聊回复发回去。
struct WeChatILinkClient {
    static let defaultBaseURL = URL(string: "https://ilinkai.weixin.qq.com")!
    static let channelVersion = "3.0.0/muse-accounts-ios"

    private let baseURL: URL
    private let botToken: String?

    init(baseURL: URL = WeChatILinkClient.defaultBaseURL, botToken: String? = nil) {
        self.baseURL = baseURL
        self.botToken = botToken
    }

    init(credentials: WeChatBotCredentials) {
        let cleaned = credentials.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = URL(string: cleaned) ?? Self.defaultBaseURL
        self.botToken = credentials.botToken
    }

    // MARK: - 扫码登录

    /// 获取登录二维码；返回的 content 是一段文字，把它画成二维码给用户用微信扫。
    static func fetchLoginQRCode() async throws -> WeChatLoginQRCode {
        guard var components = URLComponents(
            url: defaultBaseURL.appendingPathComponent("ilink/bot/get_bot_qrcode"),
            resolvingAgainstBaseURL: false
        ) else { throw RemoteChatError.badResponse }
        components.queryItems = [URLQueryItem(name: "bot_type", value: "3")]
        guard let url = components.url else { throw RemoteChatError.badResponse }
        let json = try await send(url: url, body: [
            "local_token_list": [String]()
        ])
        let code = (json["qrcode"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let content = (json["qrcode_img_content"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !code.isEmpty, !content.isEmpty else { throw RemoteChatError.badResponse }
        return WeChatLoginQRCode(code: code, content: content)
    }

    /// 查一次扫码状态；服务器返回 redirect_host 时后续改用这个地址查。
    static func pollLoginState(
        code: String,
        verifyCode: String? = nil,
        host: String? = nil
    ) async throws -> WeChatLoginState {
        let base: URL
        if let host = host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            let address = host.contains("://") ? host : "https://\(host)"
            base = URL(string: address) ?? defaultBaseURL
        } else {
            base = defaultBaseURL
        }
        guard var components = URLComponents(
            url: base.appendingPathComponent("ilink/bot/get_qrcode_status"),
            resolvingAgainstBaseURL: false
        ) else { throw RemoteChatError.badResponse }
        var items = [URLQueryItem(name: "qrcode", value: code)]
        if let verifyCode = verifyCode?.trimmingCharacters(in: .whitespacesAndNewlines),
           !verifyCode.isEmpty {
            items.append(URLQueryItem(name: "verify_code", value: verifyCode))
        }
        components.queryItems = items
        guard let url = components.url else { throw RemoteChatError.badResponse }
        let json = try await send(url: url, method: "GET", timeout: 40)
        let status = ((json["status"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if status.contains("need_verifycode") {
            return .needsVerifyCode
        }
        switch status {
        case "wait":
            return .waiting
        case "scaned":
            return .scanned
        case "confirmed":
            let token = (json["bot_token"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let botID = (json["ilink_bot_id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !token.isEmpty, !botID.isEmpty else { throw RemoteChatError.badResponse }
            let baseURL = (json["baseurl"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let userID = (json["ilink_user_id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .confirmed(
                WeChatBotCredentials(
                    botToken: token,
                    botID: botID,
                    baseURL: baseURL.isEmpty ? defaultBaseURL.absoluteString : baseURL,
                    userID: userID
                )
            )
        case "expired":
            return .expired
        case "verify_code_blocked":
            return .verifyCodeBlocked
        case "scaned_but_redirect":
            let host = (json["redirect_host"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !host.isEmpty else { throw RemoteChatError.badResponse }
            return .redirect(host: host)
        case "binded_redirect":
            return .binded
        default:
            throw RemoteChatError.badResponse
        }
    }

    // MARK: - 收消息

    /// 长轮询拉取新消息；服务器大约会挂住 35 秒，所以超时要比它长。
    func fetchUpdates(cursor: String?) async throws -> WeChatUpdatesPage {
        guard let token = botToken, !token.isEmpty else { throw RemoteChatError.notBound }
        let url = baseURL.appendingPathComponent("ilink/bot/getupdates")
        let json = try await Self.send(
            url: url,
            body: [
                "get_updates_buf": cursor ?? "",
                "base_info": Self.baseInfo
            ],
            token: token,
            timeout: 55
        )
        let ret = json["ret"] as? Int ?? 0
        let errcode = json["errcode"] as? Int ?? 0
        if ret == -14 || errcode == -14 { throw RemoteChatError.unauthorized }
        if ret != 0 || errcode != 0 {
            let message = (json["errmsg"] as? String) ?? (json["err_msg"] as? String) ?? ""
            throw RemoteChatError.server(
                message.isEmpty ? "微信返回错误（\(ret == 0 ? errcode : ret)）。" : message
            )
        }

        var messages: [WeChatInbound] = []
        if let rawMessages = json["msgs"] as? [[String: Any]] {
            for raw in rawMessages {
                // 只处理用户发来的消息，其他类型直接跳过。
                if let type = raw["message_type"] as? Int, type != 1 { continue }
                guard let sender = (raw["from_user_id"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !sender.isEmpty else { continue }
                var text = ""
                if let items = raw["item_list"] as? [[String: Any]] {
                    for item in items {
                        let itemType = item["type"] as? Int ?? 1
                        guard itemType == 1 else { continue }
                        guard let textItem = item["text_item"] as? [String: Any],
                              let value = textItem["text"] as? String,
                              !value.isEmpty else { continue }
                        if !text.isEmpty { text += "\n" }
                        text += value
                    }
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let contextToken = (raw["context_token"] as? String) ?? ""
                messages.append(
                    WeChatInbound(senderID: sender, text: trimmed, contextToken: contextToken)
                )
            }
        }
        let nextCursor = (json["get_updates_buf"] as? String) ?? ""
        return WeChatUpdatesPage(
            messages: messages,
            cursor: nextCursor.isEmpty ? nil : nextCursor
        )
    }

    // MARK: - 发消息

    func sendText(to userID: String, contextToken: String, text: String) async throws {
        guard let token = botToken, !token.isEmpty else { throw RemoteChatError.notBound }
        let url = baseURL.appendingPathComponent("ilink/bot/sendmessage")
        let body: [String: Any] = [
            "msg": [
                "from_user_id": "",
                "to_user_id": userID,
                "client_id": UUID().uuidString,
                "message_type": 2,
                "message_state": 2,
                "context_token": contextToken,
                "item_list": [
                    ["type": 1, "text_item": ["text": text]]
                ]
            ],
            "base_info": Self.baseInfo
        ]
        let json = try await Self.send(url: url, body: body, token: token)
        let ret = json["ret"] as? Int ?? 0
        if ret == -2 {
            throw RemoteChatError.server("微信现在没法给这位联系人发消息（可能超过 24 小时没互动，或发得太频繁）。")
        }
        if ret != 0 {
            let message = (json["errmsg"] as? String) ?? (json["err_msg"] as? String) ?? ""
            throw RemoteChatError.server(message.isEmpty ? "微信没发出去（\(ret)）。" : message)
        }
    }

    // MARK: - 请求

    private static var baseInfo: [String: Any] {
        ["channel_version": channelVersion]
    }

    /// 每个请求都带一个随机的 X-WECHAT-UIN，服务端用它区分客户端。
    private static var randomUIN: String {
        Data(String(UInt32.random(in: 0...UInt32.max)).utf8).base64EncodedString()
    }

    private static func send(
        url: URL,
        method: String = "POST",
        body: [String: Any]? = nil,
        token: String? = nil,
        timeout: TimeInterval = 25
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("ilink_bot_token", forHTTPHeaderField: "AuthorizationType")
        }
        request.setValue(randomUIN, forHTTPHeaderField: "X-WECHAT-UIN")
        request.setValue("bot", forHTTPHeaderField: "iLink-App-Id")
        request.setValue("196608", forHTTPHeaderField: "iLink-App-ClientVersion")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw RemoteChatError.server("连不上微信服务器：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else { throw RemoteChatError.badResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw RemoteChatError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            throw RemoteChatError.server("微信服务器返回 \(http.statusCode)。")
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw RemoteChatError.badResponse
        }
        return json
    }
}
