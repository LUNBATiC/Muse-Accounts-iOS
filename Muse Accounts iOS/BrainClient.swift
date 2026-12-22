import Foundation

/// 内置大脑：直接调用用户自己的 OpenAI 兼容接口聊天，不经过网页，也不经过本 App 的服务器。
///
/// 只支持标准的 `/chat/completions` 形状（OpenAI、DeepSeek、Moonshot、本地兼容网关都一样），
/// 设置里填地址、模型名和 key；key 只存在钥匙串里。
@MainActor
final class BrainClient: ObservableObject {
    struct ToolStep: Identifiable, Equatable {
        enum Status: Equatable {
            case running
            case waitingApproval
            case done
            case declined
            case stopped
            case failed(String)
        }

        let id: UUID
        let toolName: String
        let title: String
        let detail: String
        let readOnly: Bool
        var status: Status
        var result: String?

        init(
            id: UUID = UUID(),
            toolName: String,
            title: String,
            detail: String,
            readOnly: Bool,
            status: Status,
            result: String? = nil
        ) {
            self.id = id
            self.toolName = toolName
            self.title = title
            self.detail = detail
            self.readOnly = readOnly
            self.status = status
            self.result = result
        }
    }

    struct Message: Identifiable, Equatable {
        enum Role: String { case user, assistant }
        let id: UUID
        let role: Role
        var text: String
        /// 这一轮里调用过的工具和结果，按顺序显示；随时可以停止。
        var steps: [ToolStep]

        init(
            id: UUID = UUID(),
            role: Role,
            text: String,
            steps: [ToolStep] = []
        ) {
            self.id = id
            self.role = role
            self.text = text
            self.steps = steps
        }
    }

    private struct StreamedCall {
        var index: Int
        var id: String
        var name: String
        var arguments: String
    }

    private struct StreamedTurn {
        var text: String
        var calls: [StreamedCall]
    }

    private enum ConfirmationDecision {
        case approved
        case declined
        case stopped
    }

    @Published private(set) var messages: [Message] = []
    @Published private(set) var isSending = false
    @Published private(set) var statusLine = ""
    @Published var errorMessage: String?

    private var task: Task<Void, Never>?
    private var runID = UUID()
    /// 发给模型的完整对话（含 tool_calls 与工具返回），和界面上的消息分开。
    private var apiMessages: [[String: Any]] = []
    private var mcpClient: MCPClient?
    private var confirmationContinuation: CheckedContinuation<ConfirmationDecision, Never>?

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
        apiMessages.append(["role": "user", "content": trimmed])
        isSending = true
        statusLine = "正在准备工具…"
        let runID = UUID()
        self.runID = runID
        task = Task { [weak self] in
            guard let self else { return }
            await self.run(key: key, url: url, systemPrompt: systemPrompt)
            guard self.runID == runID else { return }
            self.isSending = false
            self.statusLine = ""
            self.task = nil
        }
    }

    /// 卡片上点了「允许」或「拒绝」：把选择交给还在等的那次工具调用。
    func respondToPendingStep(approved: Bool) {
        guard let continuation = confirmationContinuation else { return }
        confirmationContinuation = nil
        continuation.resume(returning: approved ? .approved : .declined)
    }

    /// 急停网页操作：不再开始新的网页操作，正在等确认的那一步也直接收手。
    func stopWebOperations() {
        WebOperator.shared.stop()
        if let continuation = confirmationContinuation {
            confirmationContinuation = nil
            continuation.resume(returning: .stopped)
        }
    }

    func stop() {
        runID = UUID()
        task?.cancel()
        task = nil
        WebOperator.shared.stop()
        if let continuation = confirmationContinuation {
            confirmationContinuation = nil
            continuation.resume(returning: .stopped)
        }
        isSending = false
        statusLine = ""
        for messageIndex in messages.indices where messages[messageIndex].role == .assistant {
            for stepIndex in messages[messageIndex].steps.indices {
                switch messages[messageIndex].steps[stepIndex].status {
                case .running, .waitingApproval:
                    messages[messageIndex].steps[stepIndex].status = .stopped
                default:
                    break
                }
            }
        }
    }

    func clear() {
        stop()
        messages = []
        apiMessages = []
        errorMessage = nil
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

    // MARK: 一轮一轮地问：模型要工具就执行，再把结果带回去

    private func run(key: String, url: URL, systemPrompt: String?) async {
        let webSession = WebOperator.shared.beginSession()
        let tools = await loadTools()
        guard !Task.isCancelled else { return }
        let maxRounds = 8
        for round in 0..<maxRounds {
            if Task.isCancelled { return }
            statusLine = tools.isEmpty
                ? "正在思考…"
                : "正在思考（第 \(round + 1) 步，最多 8 步）…"
            let assistantID = UUID()
            messages.append(Message(id: assistantID, role: .assistant, text: ""))
            let turn: StreamedTurn
            do {
                turn = try await streamTurn(
                    url: url,
                    key: key,
                    systemPrompt: systemPrompt,
                    tools: tools,
                    assistantID: assistantID
                )
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                errorMessage = error.localizedDescription
                return
            }
            if Task.isCancelled { return }
            guard !turn.calls.isEmpty else { return }

            var calls = turn.calls
            for index in calls.indices {
                if calls[index].id.isEmpty {
                    calls[index].id = "call_" + UUID().uuidString.lowercased().prefix(12)
                }
                if calls[index].name.isEmpty {
                    calls[index].name = "unknown"
                }
                if calls[index].arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    calls[index].arguments = "{}"
                }
            }
            apiMessages.append([
                "role": "assistant",
                "content": turn.text,
                "tool_calls": calls.map { call -> [String: Any] in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": [
                            "name": call.name,
                            "arguments": call.arguments
                        ]
                    ]
                }
            ])

            var toolMessages: [[String: Any]] = []
            var stoppedDuringTools = false
            for call in calls {
                if Task.isCancelled { stoppedDuringTools = true }
                let stepID = UUID()
                let detail = Self.prettyArguments(call.arguments)
                guard let tool = tools.first(where: { $0.wireName == call.name }) else {
                    let notice = "没有名为 \(call.name) 的工具。"
                    appendStep(
                        ToolStep(
                            id: stepID,
                            toolName: call.name,
                            title: call.name,
                            detail: detail,
                            readOnly: true,
                            status: .failed(notice)
                        ),
                        to: assistantID
                    )
                    toolMessages.append(toolMessage(call: call, content: "（\(notice)）"))
                    continue
                }
                if stoppedDuringTools {
                    appendStep(
                        ToolStep(
                            id: stepID,
                            toolName: call.name,
                            title: tool.title,
                            detail: detail,
                            readOnly: tool.readOnly,
                            status: .stopped
                        ),
                        to: assistantID
                    )
                    toolMessages.append(toolMessage(call: call, content: "（用户停止了这次调用）"))
                    continue
                }
                // 网页操作每次占一步；到上限或被急停就不再动页面，把说明交回给模型。
                if tool.wireName.hasPrefix("web_"),
                   let notice = WebOperator.shared.consumeStep(session: webSession) {
                    appendStep(
                        ToolStep(
                            id: stepID,
                            toolName: call.name,
                            title: tool.title,
                            detail: detail,
                            readOnly: tool.readOnly,
                            status: .failed(notice)
                        ),
                        to: assistantID
                    )
                    toolMessages.append(toolMessage(call: call, content: "（\(notice)）"))
                    continue
                }
                if tool.readOnly {
                    appendStep(
                        ToolStep(
                            id: stepID,
                            toolName: call.name,
                            title: tool.title,
                            detail: detail,
                            readOnly: true,
                            status: .running
                        ),
                        to: assistantID
                    )
                } else {
                    appendStep(
                        ToolStep(
                            id: stepID,
                            toolName: call.name,
                            title: tool.title,
                            detail: detail,
                            readOnly: false,
                            status: .waitingApproval
                        ),
                        to: assistantID
                    )
                    statusLine = "等待确认：\(tool.title)"
                    let decision = await waitForDecision()
                    if decision == .stopped || Task.isCancelled {
                        updateStep(stepID, in: assistantID) { $0.status = .stopped }
                        toolMessages.append(toolMessage(call: call, content: "（用户停止了这次调用）"))
                        stoppedDuringTools = true
                        continue
                    }
                    if decision == .declined {
                        updateStep(stepID, in: assistantID) {
                            $0.status = .declined
                            $0.result = "已拒绝"
                        }
                        toolMessages.append(
                            toolMessage(
                                call: call,
                                content: "用户拒绝了这次工具调用，没有执行。请根据这一点继续回答。"
                            )
                        )
                        continue
                    }
                    updateStep(stepID, in: assistantID) { $0.status = .running }
                }

                statusLine = "正在执行：\(tool.title)"
                let outcome = await tool.execute(call.arguments)
                if Task.isCancelled {
                    updateStep(stepID, in: assistantID) {
                        $0.status = .stopped
                        $0.result = String(outcome.prefix(200))
                    }
                    toolMessages.append(toolMessage(call: call, content: "（用户停止了这次调用）"))
                    stoppedDuringTools = true
                    continue
                }
                let clipped = String(outcome.prefix(6000))
                updateStep(stepID, in: assistantID) {
                    $0.status = .done
                    $0.result = String(outcome.prefix(240))
                }
                toolMessages.append(
                    toolMessage(
                        call: call,
                        content: clipped.isEmpty ? "（工具没有返回内容）" : clipped
                    )
                )
            }

            apiMessages.append(contentsOf: toolMessages)
            if stoppedDuringTools { return }
        }
        if !Task.isCancelled {
            errorMessage = "工具调用已经走了 8 步，先停在这里；可以再问一次让它接着做。"
        }
    }

    /// 已连接（设置过地址）的 MCP 服务器工具，加上本机的账号、额度、群聊和笔记工具。
    private func loadTools() async -> [BrainTool] {
        var tools = BrainToolCatalog.builtinTools()
        if mcpClient == nil { mcpClient = MCPClient() }
        guard let client = mcpClient else { return tools }
        let address = client.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return tools }
        if client.tools.isEmpty {
            statusLine = "正在连接 MCP 服务器读取工具…"
            await client.connect()
        }
        for item in client.tools {
            var wire = item.name
            if wire.count > 60 { wire = String(wire.prefix(60)) }
            if tools.contains(where: { $0.wireName == wire }) {
                wire = String(("mcp_" + item.name).prefix(60))
            }
            guard !tools.contains(where: { $0.wireName == wire }) else { continue }
            tools.append(
                BrainTool(
                    wireName: wire,
                    title: item.name,
                    summary: item.description.isEmpty
                        ? "MCP 工具 \(item.name)（\(address)）"
                        : "MCP 工具：\(item.description)",
                    parameters: Self.parseSchema(item.inputSchema),
                    readOnly: item.readOnlyHint == true,
                    execute: { argumentsJSON in
                        if let output = await client.call(
                            tool: item.name,
                            argumentsJSON: argumentsJSON
                        ) {
                            return output
                        }
                        return "MCP 工具调用失败：\(client.errorMessage ?? "没有返回内容")"
                    }
                )
            )
        }
        return tools
    }

    private func waitForDecision() async -> ConfirmationDecision {
        if Task.isCancelled { return .stopped }
        return await withCheckedContinuation { continuation in
            confirmationContinuation = continuation
        }
    }

    private func appendStep(_ step: ToolStep, to assistantID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
        messages[index].steps.append(step)
    }

    private func updateStep(
        _ stepID: UUID,
        in assistantID: UUID,
        _ change: (inout ToolStep) -> Void
    ) {
        guard let index = messages.firstIndex(where: { $0.id == assistantID }),
              let stepIndex = messages[index].steps.firstIndex(where: { $0.id == stepID }) else {
            return
        }
        change(&messages[index].steps[stepIndex])
    }

    private func toolMessage(call: StreamedCall, content: String) -> [String: Any] {
        [
            "role": "tool",
            "tool_call_id": call.id,
            "content": content
        ]
    }

    private func requestMessages(systemPrompt: String?) -> [[String: Any]] {
        var payload: [[String: Any]] = []
        if let systemPrompt, !systemPrompt.isEmpty {
            payload.append(["role": "system", "content": systemPrompt])
        }
        payload.append(contentsOf: apiMessages)
        return payload
    }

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

    private static func parseSchema(_ raw: String) -> [String: Any] {
        if let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           !object.isEmpty {
            return object
        }
        return ["type": "object", "properties": [:]]
    }

    /// 读一轮回复：SSE 每行 `data: {...}`，取 delta.content 和 delta.tool_calls；
    /// 有些兼容接口不按 SSE 回，就在流结束后整段解析 message。
    private func streamTurn(
        url: URL,
        key: String,
        systemPrompt: String?,
        tools: [BrainTool],
        assistantID: UUID
    ) async throws -> StreamedTurn {
        var body: [String: Any] = [
            "model": Self.model,
            "messages": requestMessages(systemPrompt: systemPrompt),
            "stream": true
        ]
        if !tools.isEmpty {
            body["tools"] = tools.map(\.wireJSON)
            body["tool_choice"] = "auto"
        }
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

        var text = ""
        var calls: [Int: StreamedCall] = [:]
        var rawLines: [String] = []
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix(":") { continue }
            if trimmed.hasPrefix("event:") || trimmed.hasPrefix("id:") || trimmed.hasPrefix("retry:") {
                continue
            }
            guard trimmed.hasPrefix("data:") else {
                rawLines.append(trimmed)
                continue
            }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            if let error = object["error"] as? [String: Any] {
                throw BrainError.message(error["message"] as? String ?? "接口返回了错误。")
            }
            Self.processStreamObject(
                object,
                assistantID: assistantID,
                text: &text,
                calls: &calls,
                appendText: { [weak self] piece in self?.append(piece, to: assistantID) }
            )
        }
        if !rawLines.isEmpty, !Task.isCancelled {
            let raw = rawLines.joined(separator: "\n")
            if let data = raw.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let error = object["error"] as? [String: Any] {
                    throw BrainError.message(error["message"] as? String ?? "接口返回了错误。")
                }
                Self.processStreamObject(
                    object,
                    assistantID: assistantID,
                    text: &text,
                    calls: &calls,
                    appendText: { [weak self] piece in self?.append(piece, to: assistantID) }
                )
            }
        }
        if Task.isCancelled { throw CancellationError() }
        return StreamedTurn(
            text: text,
            calls: calls.keys.sorted().compactMap { calls[$0] }
        )
    }

    private static func processStreamObject(
        _ object: [String: Any],
        assistantID: UUID,
        text: inout String,
        calls: inout [Int: StreamedCall],
        appendText: (String) -> Void
    ) {
        guard let choices = object["choices"] as? [[String: Any]] else { return }
        for choice in choices {
            for key in ["delta", "message"] {
                guard let piece = choice[key] as? [String: Any] else { continue }
                if let content = piece["content"] as? String, !content.isEmpty {
                    text += content
                    appendText(content)
                }
                guard let toolCalls = piece["tool_calls"] as? [[String: Any]] else { continue }
                for (position, item) in toolCalls.enumerated() {
                    let index = item["index"] as? Int ?? position
                    var call = calls[index]
                        ?? StreamedCall(index: index, id: "", name: "", arguments: "")
                    if let id = item["id"] as? String, !id.isEmpty {
                        call.id = id
                    }
                    if let function = item["function"] as? [String: Any] {
                        if let name = function["name"] as? String, !name.isEmpty {
                            if call.name.isEmpty || name.hasPrefix(call.name) {
                                call.name = name
                            } else {
                                call.name += name
                            }
                        }
                        if let arguments = function["arguments"] as? String {
                            call.arguments += arguments
                        }
                    }
                    calls[index] = call
                }
            }
        }
    }

    private func append(_ piece: String, to id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text += piece
    }

    enum BrainError: LocalizedError {
        case server(status: Int, detail: String)
        case message(String)

        var errorDescription: String? {
            switch self {
            case let .server(status, detail):
                detail.isEmpty
                    ? "接口返回了 \(status)。"
                    : "接口返回了 \(status)：\(detail)"
            case let .message(text):
                text
            }
        }
    }
}
