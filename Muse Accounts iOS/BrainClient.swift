import Foundation

/// 内置大脑：直接调用用户自己的 OpenAI 兼容接口聊天，不经过网页，也不经过本 App 的服务器。
///
/// 只支持标准的 `/chat/completions` 形状（OpenAI、DeepSeek、Moonshot、本地兼容网关都一样），
/// 设置里填地址、模型名和 key；key 只存在钥匙串里。
@MainActor
final class BrainClient: ObservableObject {
    struct Message: Identifiable, Equatable {
        enum Role: String { case user, assistant }
        let id: UUID
        let role: Role
        var text: String

        init(id: UUID = UUID(), role: Role, text: String) {
            self.id = id
            self.role = role
            self.text = text
        }
    }

    @Published private(set) var messages: [Message] = []
    @Published private(set) var isSending = false
    @Published var errorMessage: String?

    private var task: Task<Void, Never>?

    static let baseURLKey = "muse-accounts:ios:brain-base-url:v1"
    static let modelKey = "muse-accounts:ios:brain-model:v1"
    static let keychainService = "com.organizationName.Muse-Accounts-iOS.brain"
    static let keychainAccount = "apiKey"
    static let defaultBaseURL = "https://api.openai.com/v1"
    static let defaultModel = "gpt-4o-mini"

    static var baseURL: String {
        get {
            let stored = UserDefaults.standard.string(forKey: baseURLKey) ?? ""
            return stored.isEmpty ? defaultBaseURL : stored
        }
        set { UserDefaults.standard.set(newValue, forKey: baseURLKey) }
    }

    static var model: String {
        get {
            let stored = UserDefaults.standard.string(forKey: modelKey) ?? ""
            return stored.isEmpty ? defaultModel : stored
        }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }

    static var apiKey: String? {
        get { readKey() }
        set {
            clearKey()
            guard let newValue, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            var item: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount
            ]
            item[kSecValueData as String] = Data(newValue.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static var hasKey: Bool { apiKey != nil }

    private static func readKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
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

    private static func clearKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// 把整段对话发出去，回复一边到一边显示在列表里。
    func send(_ text: String, systemPrompt: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }
        guard let key = Self.apiKey else {
            errorMessage = "还没有填写 API key，先在设置里添加。"
            return
        }
        guard let url = Self.chatURL() else {
            errorMessage = "接口地址不正确，请在设置里检查（例如 https://api.openai.com/v1）。"
            return
        }
        errorMessage = nil
        messages.append(Message(role: .user, text: trimmed))
        let replyID = UUID()
        messages.append(Message(id: replyID, role: .assistant, text: ""))
        isSending = true

        var payload: [[String: String]] = []
        if let systemPrompt, !systemPrompt.isEmpty {
            payload.append(["role": "system", "content": systemPrompt])
        }
        for message in messages.dropLast() {
            payload.append(["role": message.role.rawValue, "content": message.text])
        }
        let body: [String: Any] = [
            "model": Self.model,
            "messages": payload,
            "stream": true
        ]

        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.stream(url: url, key: key, body: body, replyID: replyID)
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.isSending = false
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isSending = false
    }

    func clear() {
        stop()
        messages = []
    }

    private static func chatURL() -> URL? {
        var raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        guard !raw.isEmpty, let url = URL(string: raw + "/chat/completions"),
              url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" else {
            return nil
        }
        return url
    }

    /// 读 SSE 流：每行 `data: {...}`，取 delta.content 追加到那条回复里。
    private func stream(url: URL, key: String, body: [String: Any], replyID: UUID) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var detail = ""
            for try await line in bytes.lines.prefix(20) {
                detail += line
            }
            throw BrainError.server(status: status, detail: String(detail.prefix(300)))
        }

        for try await line in bytes.lines {
            if Task.isCancelled { return }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = object["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { continue }
            let piece = (delta["content"] as? String) ?? ""
            guard !piece.isEmpty else { continue }
            append(piece, to: replyID)
        }
    }

    private func append(_ piece: String, to id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text += piece
    }

    enum BrainError: LocalizedError {
        case server(status: Int, detail: String)

        var errorDescription: String? {
            switch self {
            case let .server(status, detail):
                detail.isEmpty
                    ? "接口返回了 \(status)。"
                    : "接口返回了 \(status)：\(detail)"
            }
        }
    }
}
