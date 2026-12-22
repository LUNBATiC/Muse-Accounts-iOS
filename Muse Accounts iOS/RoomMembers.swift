import Foundation
import Security

/// 群聊里的一位成员：网址账号、走协议直连的账号，或者外部 AI。
enum RoomMemberRef: Identifiable, Equatable {
    case account(MuseProfile)
    case ai(RoomExternalAI)
    /// 「渠道」：每次由额度还剩得最多的可用账号来回答。
    case channel

    /// 渠道的固定 ID，重启后记录还能对得上。
    static let channelID = UUID(uuidString: "0C4A11E0-0000-4000-8000-00000000C4A0")!

    var id: UUID {
        switch self {
        case .account(let profile): return profile.id
        case .ai(let ai): return ai.id
        case .channel: return Self.channelID
        }
    }

    var name: String {
        switch self {
        case .account(let profile): return profile.name
        case .ai(let ai): return ai.name
        case .channel: return "渠道"
        }
    }

    var account: MuseProfile? {
        if case .account(let profile) = self { return profile }
        return nil
    }

    var externalAI: RoomExternalAI? {
        if case .ai(let ai) = self { return ai }
        return nil
    }

    var isChannel: Bool {
        if case .channel = self { return true }
        return false
    }

    /// 列表里的一行小字，说明它靠什么说话。
    var detail: String {
        switch self {
        case .account(let profile):
            return profile.siteHost
        case .ai(let ai):
            return ai.model
        case .channel:
            return "按剩余额度自动选账号"
        }
    }
}

/// 外部 AI 成员：一条 OpenAI 兼容接口的配置，key 只存在钥匙串里。
struct RoomExternalAI: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var baseURL: String
    var model: String
    /// 支持识图时，群聊里的图会一起发过去。
    var supportsVision: Bool

    init(
        id: UUID = UUID(),
        name: String,
        baseURL: String = "https://api.openai.com/v1",
        model: String = "gpt-4o-mini",
        supportsVision: Bool = true
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.model = model
        self.supportsVision = supportsVision
    }

    var trimmedBaseURL: String {
        var raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        return raw
    }

    var chatURL: URL? {
        let raw = trimmedBaseURL
        guard !raw.isEmpty,
              let url = URL(string: raw + "/chat/completions"),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }
}

/// 本机保存的外部 AI 成员；key 走钥匙串，不写进任何明文文件。
@MainActor
final class RoomAIStore: ObservableObject {
    static let shared = RoomAIStore()
    private static let storageKey = "muse.room.external-ai.v1"
    private static let keychainPrefix = "com.organizationName.Muse-Accounts-iOS.room-ai."

    @Published private(set) var members: [RoomExternalAI]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([RoomExternalAI].self, from: data) {
            members = decoded
        } else {
            members = []
        }
    }

    func member(id: UUID?) -> RoomExternalAI? {
        guard let id else { return nil }
        return members.first { $0.id == id }
    }

    @discardableResult
    func add(
        name: String,
        baseURL: String,
        model: String,
        supportsVision: Bool,
        apiKey: String
    ) -> RoomExternalAI? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let member = RoomExternalAI(
            name: trimmedName,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            supportsVision: supportsVision
        )
        members.append(member)
        persist()
        Self.writeKey(apiKey, for: member.id)
        return member
    }

    func update(_ member: RoomExternalAI, apiKey: String?) {
        guard let index = members.firstIndex(where: { $0.id == member.id }) else { return }
        var updated = member
        updated.name = member.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.baseURL = member.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.model = member.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.name.isEmpty else { return }
        members[index] = updated
        persist()
        if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Self.writeKey(apiKey, for: member.id)
        }
    }

    func delete(id: UUID) {
        members.removeAll { $0.id == id }
        persist()
        Self.clearKey(for: id)
    }

    func apiKey(for id: UUID) -> String? {
        Self.readKey(for: id)
    }

    func hasKey(for id: UUID) -> Bool {
        apiKey(for: id) != nil
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(members) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    // MARK: - 钥匙串

    private static func service(for id: UUID) -> String {
        keychainPrefix + id.uuidString
    }

    private static func writeKey(_ key: String, for id: UUID) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        clearKey(for: id)
        guard !trimmed.isEmpty else { return }
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: id),
            kSecAttrAccount as String: "apiKey"
        ]
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func readKey(for id: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: id),
            kSecAttrAccount as String: "apiKey",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func clearKey(for id: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(for: id),
            kSecAttrAccount as String: "apiKey"
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 外部 AI 的一次回答：标准 `/chat/completions`；支持识图时把群聊里的图一起发过去。
/// 群聊里还会把网页操作工具交给它，需要点击或输入时先回来等用户确认。
@MainActor
enum RoomAIClient {
    enum Failure: LocalizedError {
        case invalidURL
        case missingKey
        case server(Int, String)
        case emptyReply
        case loopLimit(String)

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "接口地址不正确"
            case .missingKey:
                return "还没有填写这条外部 AI 的密钥"
            case .server(let status, let detail):
                return detail.isEmpty ? "接口返回了 \(status)" : "接口返回了 \(status)：\(detail)"
            case .emptyReply:
                return "接口没有返回内容"
            case .loopLimit(let text):
                return text
            }
        }
    }

    static func reply(
        member: RoomExternalAI,
        prompt: String,
        images: [RoomAttachment],
        key: String,
        tools: [BrainTool] = [],
        askConfirmation: (@MainActor (BrainTool, String) async -> Bool)? = nil,
        onStatus: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        guard let url = member.chatURL else { throw Failure.invalidURL }
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.missingKey
        }

        var content: Any = prompt
        if !images.isEmpty {
            var parts: [[String: Any]] = [["type": "text", "text": prompt]]
            for image in images {
                let dataURL = "data:\(image.mimeType);base64,\(image.data.base64EncodedString())"
                parts.append(["type": "image_url", "image_url": ["url": dataURL]])
            }
            content = parts
        }
        var messages: [[String: Any]] = [["role": "user", "content": content]]

        if tools.isEmpty {
            let message = try await send(
                member: member,
                url: url,
                key: key,
                body: [
                    "model": member.model,
                    "messages": messages,
                    "stream": false
                ]
            )
            return try text(from: message)
        }

        // 有网页工具时：模型要工具就执行，把结果带回去继续回答。
        let webSession = WebOperator.shared.beginSession()
        let maxRounds = 8
        for _ in 0..<maxRounds {
            if Task.isCancelled { throw CancellationError() }
            let body: [String: Any] = [
                "model": member.model,
                "messages": messages,
                "stream": false,
                "tools": tools.map(\.wireJSON),
                "tool_choice": "auto"
            ]
            let message = try await send(member: member, url: url, key: key, body: body)
            let rawCalls = message["tool_calls"] as? [[String: Any]] ?? []
            let textContent: String
            if let value = message["content"] as? String {
                textContent = value
            } else if let parts = message["content"] as? [[String: Any]] {
                textContent = parts.compactMap { $0["text"] as? String }.joined()
            } else {
                textContent = ""
            }
            if rawCalls.isEmpty {
                let trimmed = textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw Failure.emptyReply }
                return trimmed
            }

            var normalized: [[String: Any]] = []
            var calls: [(id: String, name: String, arguments: String)] = []
            for item in rawCalls {
                var id = item["id"] as? String ?? ""
                if id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    id = "call_" + UUID().uuidString.lowercased().prefix(12)
                }
                let function = item["function"] as? [String: Any] ?? [:]
                let name = function["name"] as? String ?? ""
                var arguments = function["arguments"] as? String ?? ""
                if arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    arguments = "{}"
                }
                normalized.append([
                    "id": id,
                    "type": "function",
                    "function": ["name": name, "arguments": arguments]
                ])
                calls.append((id: id, name: name, arguments: arguments))
            }
            messages.append([
                "role": "assistant",
                "content": textContent,
                "tool_calls": normalized
            ])

            for call in calls {
                if Task.isCancelled { throw CancellationError() }
                guard let tool = tools.first(where: { $0.wireName == call.name }) else {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": call.id,
                        "content": "（没有名为 \(call.name) 的网页工具）"
                    ])
                    continue
                }
                // 网页操作每次占一步；到上限或被急停就把说明交回给模型。
                if let notice = WebOperator.shared.consumeStep(session: webSession) {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": call.id,
                        "content": "（\(notice)）"
                    ])
                    continue
                }
                if !tool.readOnly {
                    onStatus?("等用户确认网页操作：\(tool.title)")
                    let allowed = await askConfirmation?(tool, Self.prettyArguments(call.arguments))
                        ?? false
                    if Task.isCancelled { throw CancellationError() }
                    if !allowed {
                        messages.append([
                            "role": "tool",
                            "tool_call_id": call.id,
                            "content": "用户拒绝了这次网页操作，没有执行。请根据这一点继续回答。"
                        ])
                        continue
                    }
                }
                onStatus?("\(tool.title)（第 \(WebOperator.shared.stepsUsed)/\(WebOperator.shared.stepLimit) 步）")
                let outcome = await tool.execute(call.arguments)
                if Task.isCancelled { throw CancellationError() }
                let clipped = String(outcome.prefix(6000))
                messages.append([
                    "role": "tool",
                    "tool_call_id": call.id,
                    "content": clipped.isEmpty ? "（没有返回内容）" : clipped
                ])
            }
        }
        throw Failure.loopLimit("网页操作已经走了 \(maxRounds) 轮，先停在这里")
    }

    private static func send(
        member: RoomExternalAI,
        url: URL,
        key: String,
        body: [String: Any]
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 180

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail = String(data: data, encoding: .utf8) ?? ""
            throw Failure.server(status, String(detail.prefix(300)))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw Failure.emptyReply
        }
        return message
    }

    private static func text(from message: [String: Any]) throws -> String {
        let text: String
        if let value = message["content"] as? String {
            text = value
        } else if let parts = message["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.joined()
        } else {
            text = ""
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.emptyReply }
        return trimmed
    }

    /// 把要确认的参数收成一小段好读的文字，显示在确认卡片里。
    private static func prettyArguments(_ json: String) -> String {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "{}" else { return "" }
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let pretty = try? JSONSerialization.data(
               withJSONObject: object,
               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
           ),
           let text = String(data: pretty, encoding: .utf8) {
            return String(text.prefix(800))
        }
        return String(trimmed.prefix(800))
    }
}

/// 「渠道」怎么挑账号：额度还剩得最多的先上，失败就冷却一会儿，换下一个。
enum RoomChannelRouter {
    /// 一次失败后先别再用这个账号的时长。
    static let cooldown: TimeInterval = 5 * 60
    private static let storageKey = "muse.room.channel-cooldown.v1"

    /// 可用的候选账号，按剩余额度从多到少排；没有用量记录的排在中间。
    static func candidates(from profiles: [MuseProfile]) -> [MuseProfile] {
        profiles
            .filter { !$0.isArchived && !$0.needsReLogin }
            .filter { !isCoolingDown($0.id) }
            .sorted { lhs, rhs in
                let left = remainingPercent(lhs) ?? 50
                let right = remainingPercent(rhs) ?? 50
                if left != right { return left > right }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    /// 账号额度还剩多少（0–100）；读不出时算不知道。
    static func remainingPercent(_ profile: MuseProfile) -> Int? {
        guard let used = profile.quotaPercent else { return nil }
        return Int(((1 - used) * 100).rounded())
    }

    static func isCoolingDown(_ id: UUID) -> Bool {
        guard let until = cooldowns()[id.uuidString] else { return false }
        return Date().timeIntervalSince1970 < until
    }

    static func coolDown(_ id: UUID) {
        var table = cooldowns()
        table[id.uuidString] = Date().timeIntervalSince1970 + cooldown
        UserDefaults.standard.set(table, forKey: storageKey)
    }

    static func remainingCooldown(_ id: UUID) -> TimeInterval? {
        guard let until = cooldowns()[id.uuidString] else { return nil }
        let left = until - Date().timeIntervalSince1970
        return left > 0 ? left : nil
    }

    private static func cooldowns() -> [String: Double] {
        guard let table = UserDefaults.standard.dictionary(forKey: storageKey) else { return [:] }
        let now = Date().timeIntervalSince1970
        var kept: [String: Double] = [:]
        for (key, value) in table {
            guard let until = value as? Double, until > now else { continue }
            kept[key] = until
        }
        return kept
    }
}

/// 让一个账号走它自己的直连协议回答一次；协议用不上时把结果交给调用方回到网页会话。
@MainActor
enum RoomProtocolSpeaker {
    static func speak(
        profile: MuseProfile,
        prompt: String,
        attachments: [MuseUploadAttachment] = []
    ) async -> MuseChatOutcome {
        let noPartial: @MainActor (String) -> Void = { _ in }
        if profile.isMuseSite {
            return await MuseChatClient(profileID: profile.id)
                .send(prompt: prompt, attachments: attachments, onPartial: noPartial)
        }
        if profile.isHarkSite {
            return await HarkChatClient(profileID: profile.id)
                .send(prompt: prompt, attachments: attachments, onPartial: noPartial)
        }
        if profile.isCueSite {
            return await CueChatClient(profileID: profile.id, agent: profile.activeCueAgent)
                .send(prompt: prompt, attachments: attachments, onPartial: noPartial)
        }
        if profile.isDotSite {
            return await DotChatClient(profileID: profile.id)
                .send(prompt: prompt, attachments: attachments, onPartial: noPartial)
        }
        if profile.isDoubaoSite {
            return await DoubaoChatClient(profileID: profile.id)
                .send(prompt: prompt, attachments: attachments, onPartial: noPartial)
        }
        return .unavailable("这个网站还没有直连协议")
    }

    /// 这个网站有没有可用的直连协议（有的话才能在群聊里勾「直连」）。
    static func supportsProtocol(_ profile: MuseProfile) -> Bool {
        profile.isMuseSite || profile.isHarkSite || profile.isCueSite
            || profile.isDotSite || profile.isDoubaoSite
    }
}
