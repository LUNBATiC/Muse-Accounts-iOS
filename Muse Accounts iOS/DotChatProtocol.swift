import Foundation

/// 一条流式回复里的错误：额度用尽、风控、无权限、未登录或其他。
enum DotChatStreamFailure {
    case quota(resetAt: Date?, message: String)
    case risk(String)
    case forbidden(String)
    case needsAuth(String)
    case other(String)
}

/// Dot 实时回复的解析：SSE 或整段 JSON 里的增量文字、完整回复与错误。
@MainActor
enum DotStreamParsing {
    static func eventType(_ event: [String: Any]) -> String {
        (DotJSON.string(event["type"]) ?? DotJSON.string(event["event"]) ?? "").lowercased()
    }

    static func isDoneEvent(_ event: [String: Any]) -> Bool {
        let type = eventType(event)
        if type == "done" || type == "completed" || type == "end" || type == "finished" {
            return true
        }
        if type.hasSuffix(".done") || type.hasSuffix(".completed") || type.hasSuffix("_done") {
            return true
        }
        if type.contains("completed") { return true }
        if DotJSON.bool(event["done"]) == true { return true }
        if let choices = event["choices"] as? [Any],
           let first = choices.first as? [String: Any],
           let reason = DotJSON.string(first["finish_reason"] ?? first["finishReason"]),
           !reason.isEmpty {
            return true
        }
        return false
    }

    static func deltaText(from event: [String: Any]) -> String {
        let type = eventType(event)
        if isDoneEvent(event) || type.contains("error") { return "" }
        if let delta = event["delta"] as? String { return delta }
        if let delta = event["delta"] as? [String: Any] {
            if let text = DotJSON.string(delta["content"]) ?? DotJSON.string(delta["text"]) {
                return text
            }
        }
        if type.contains("delta") || type.contains("chunk") || type.contains("partial") {
            if let text = DotJSON.string(event["text"])
                ?? DotJSON.string(event["content"])
                ?? DotJSON.string(event["token"])
                ?? DotJSON.string(event["value"]) {
                return text
            }
        }
        if let choices = event["choices"] as? [Any], let first = choices.first as? [String: Any] {
            if let delta = first["delta"] as? [String: Any] {
                if let text = DotJSON.string(delta["content"]) ?? DotJSON.string(delta["text"]) {
                    return text
                }
            }
            if type.isEmpty, let text = DotJSON.string(first["text"]) {
                return text
            }
        }
        return ""
    }

    static func finalText(from event: [String: Any]) -> String {
        let type = eventType(event)
        let isFinal = isDoneEvent(event)
            || type == "message"
            || type == "assistant_message"
            || type == "response.output_text"
        guard isFinal else { return "" }
        if let text = DotJSON.string(event["content"]) ?? DotJSON.string(event["text"]) {
            return text
        }
        if let message = event["message"] as? [String: Any] {
            if let text = DotJSON.string(message["content"]) ?? DotJSON.string(message["text"]) {
                return text
            }
        }
        if let response = event["response"] as? [String: Any] {
            if let text = DotJSON.string(response["content"]) ?? DotJSON.string(response["text"]) {
                return text
            }
        }
        if let choices = event["choices"] as? [Any], let first = choices.first as? [String: Any] {
            if let message = first["message"] as? [String: Any] {
                if let text = DotJSON.string(message["content"]) {
                    return text
                }
            }
        }
        return ""
    }

    /// 从一条流事件里读出错误；不是错误时返回 nil。
    static func streamFailure(_ event: [String: Any]) -> DotChatStreamFailure? {
        let type = eventType(event)
        let code = (DotJSON.string(event["code"])
            ?? DotJSON.string(event["error_code"])
            ?? DotJSON.string(event["errorCode"])
            ?? "").lowercased()
        var message = DotJSON.string(event["message"])
            ?? DotJSON.string(event["detail"])
            ?? ""
        var nestedCode = ""
        var hasErrorValue = false
        if let errorValue = event["error"], !(errorValue is NSNull) {
            if let error = errorValue as? [String: Any] {
                hasErrorValue = !error.isEmpty
                nestedCode = (DotJSON.string(error["code"])
                    ?? DotJSON.string(error["type"])
                    ?? "").lowercased()
                if message.isEmpty {
                    message = DotJSON.string(error["message"]) ?? ""
                }
            } else if let errorText = DotJSON.string(errorValue) {
                hasErrorValue = true
                if message.isEmpty { message = errorText }
            }
        }
        let combinedCode = code.isEmpty ? nestedCode : code
        let hasError = type.contains("error")
            || hasErrorValue
            || (type.isEmpty && !code.isEmpty)
        guard hasError else { return nil }
        let resetAt = DotHTTP.quotaResetDate(from: event, response: nil)
        return classify(code: combinedCode, message: message, resetAt: resetAt)
    }

    static func classify(
        code: String,
        message: String,
        resetAt: Date?
    ) -> DotChatStreamFailure {
        let lowerCode = code.lowercased()
        let lowerMessage = message.lowercased()
        if lowerCode.contains("quota")
            || lowerCode.contains("limit")
            || lowerCode.contains("insufficient")
            || lowerCode.contains("exhaust")
            || lowerMessage.contains("quota")
            || lowerMessage.contains("limit")
            || lowerMessage.contains("额度") {
            return .quota(resetAt: resetAt, message: message)
        }
        if lowerCode.contains("risk")
            || lowerCode.contains("challenge")
            || lowerCode.contains("verify")
            || lowerCode.contains("captcha")
            || lowerCode.contains("blocked")
            || lowerMessage.contains("risk")
            || lowerMessage.contains("captcha")
            || lowerMessage.contains("风控")
            || lowerMessage.contains("人机验证") {
            return .risk(
                message.isEmpty ? "Dot 触发了风控验证" : "Dot 触发风控验证：\(message)"
            )
        }
        if lowerCode.contains("auth")
            || lowerCode.contains("token")
            || lowerCode.contains("unauthor")
            || lowerCode.contains("login") {
            return .needsAuth(
                message.isEmpty ? "Dot 登录已过期" : "Dot 登录已过期：\(message)"
            )
        }
        if lowerCode.contains("permission") || lowerCode.contains("forbidden") {
            return .forbidden(
                message.isEmpty ? "Dot 无权限访问" : "Dot 无权限：\(message)"
            )
        }
        return .other(message.isEmpty ? "Dot 返回了错误" : message)
    }

    /// 整段 JSON 回复里的文字：常见的 content、text、message、choices 与 data 形状都读。
    static func replyText(from value: Any, depth: Int = 0) -> String {
        guard depth <= 6 else { return "" }
        if let text = value as? String { return text }
        if let array = value as? [Any] {
            let parts = array.compactMap { item -> String? in
                let text = replyText(from: item, depth: depth + 1)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            return parts.joined(separator: "\n")
        }
        guard let object = value as? [String: Any] else { return "" }
        for key in ["content", "text", "reply", "output_text", "answer", "delta"] {
            if let nested = object[key] {
                let text = replyText(from: nested, depth: depth + 1)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
            }
        }
        if let choices = object["choices"] as? [Any], let first = choices.first as? [String: Any] {
            for key in ["message", "delta", "text"] {
                if let nested = first[key] {
                    let text = replyText(from: nested, depth: depth + 1)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return text
                    }
                }
            }
        }
        for key in ["message", "data", "result", "response"] {
            if let nested = object[key] {
                let text = replyText(from: nested, depth: depth + 1)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
            }
        }
        return ""
    }
}

/// 一个 Dot 账号一次直连发送：用钥匙串里的访问令牌在房间发消息并读流式回复；
/// 未登录、无权限或遇到风控时交给调用方回到网页会话。
@MainActor
final class DotChatClient {
    private let profileID: UUID
    private let roomID: String?
    private var cancelled = false

    init(profileID: UUID, roomID: String? = nil) {
        self.profileID = profileID
        self.roomID = roomID
    }

    func cancel() {
        cancelled = true
    }

    func send(
        prompt: String,
        attachments: [MuseUploadAttachment] = [],
        autoApprove: MuseAutoApprovePolicy? = nil,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalOption, Int) -> Void)? = nil,
        onAttachmentsUploaded: (@MainActor () -> Void)? = nil,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)? = nil
    ) async -> MuseChatOutcome {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty || !attachments.isEmpty else { return .failed("消息为空") }
        if !attachments.isEmpty {
            return .unavailable("Dot 直连暂不支持附件，已回到网页会话")
        }
        if cancelled || Task.isCancelled { return .stopped }
        return await runSend(prompt: trimmedPrompt, onPartial: onPartial)
    }

    func resolveApproval(
        approval: MuseApprovalRequest,
        decision: MuseApprovalOption,
        autoApprove: MuseAutoApprovePolicy? = nil,
        onPartial: @escaping @MainActor (String) -> Void,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalOption, Int) -> Void)? = nil,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)? = nil
    ) async -> MuseChatOutcome {
        if cancelled || Task.isCancelled { return .stopped }
        return .unavailable("Dot 直连没有需要处理的审批")
    }

    private func runSend(
        prompt: String,
        onPartial: @escaping @MainActor (String) -> Void
    ) async -> MuseChatOutcome {
        var tokens: DotTokens
        switch await DotHTTP.tokens(for: profileID) {
        case .success(let value):
            tokens = value
        case .needsAuth(let message):
            return .needsAuth(message)
        case .failed(let message):
            return .failed(message)
        }
        if cancelled || Task.isCancelled { return .stopped }

        let targetRoom: String
        if let preferred = roomID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty {
            targetRoom = preferred
        } else {
            switch await DotProtocol.ensureRoom(profileID: profileID, preferredRoomID: nil) {
            case .success(let value):
                targetRoom = value
            case .needsAuth(let message):
                return .needsAuth(message)
            case .forbidden(let message):
                return .unavailable("\(message)，已回到网页会话")
            case .riskControl(let message):
                return .unavailable("\(message)，已回到网页会话")
            case .unavailable(let message):
                return .failed(message)
            }
        }
        if cancelled || Task.isCancelled { return .stopped }

        let urlString = "\(DotHTTP.apiBase)/rooms/"
            + "\(DotHTTP.encodePathSegment(targetRoom))/messages"
        guard let url = URL(string: urlString) else {
            return .failed("Dot 房间地址无效")
        }
        let body: [String: Any] = [
            "content": prompt,
            "stream": true
        ]

        for attempt in 0..<2 {
            let request = DotHTTP.makeRequest(
                url: url,
                method: "POST",
                jsonBody: body,
                accept: "text/event-stream",
                timeout: 600,
                tokens: tokens
            )
            do {
                let (bytes, response) = try await DotHTTP.streamSession(for: profileID).bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    return .failed("Dot 返回无效响应")
                }
                if http.statusCode == 401, attempt == 0 {
                    _ = await drain(bytes, limit: 4096)
                    switch await DotHTTP.forceRefresh(for: profileID) {
                    case .success(let updated):
                        tokens = updated
                        if cancelled || Task.isCancelled { return .stopped }
                        continue
                    case .needsAuth(let message):
                        return .needsAuth(message)
                    case .failed(let message):
                        return .failed(message)
                    }
                }
                if !(200..<300).contains(http.statusCode) {
                    let data = await drain(bytes, limit: 8192)
                    if cancelled || Task.isCancelled { return .stopped }
                    let interpreted = DotHTTP.interpret(
                        data: data,
                        response: http,
                        label: "Dot 发送消息"
                    )
                    return await outcome(for: interpreted)
                }
                let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "")
                    .lowercased()
                if contentType.contains("text/event-stream")
                    || contentType.contains("ndjson") {
                    return await readEventStream(bytes: bytes, onPartial: onPartial)
                }
                let data = await drain(bytes, limit: 8_000_000)
                if cancelled || Task.isCancelled { return .stopped }
                return await finishJSONResponse(data: data, onPartial: onPartial)
            } catch {
                if cancelled || Task.isCancelled || error is CancellationError {
                    return .stopped
                }
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    return .stopped
                }
                return .failed("Dot 发送失败：\(error.localizedDescription)")
            }
        }
        return .failed("Dot 发送失败")
    }

    private func readEventStream(
        bytes: URLSession.AsyncBytes,
        onPartial: @escaping @MainActor (String) -> Void
    ) async -> MuseChatOutcome {
        var accumulated = ""
        var lastEmitted = ""
        var failure: DotChatStreamFailure?
        do {
            for try await line in bytes.lines {
                if cancelled || Task.isCancelled { return .stopped }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix(":") { continue }
                let payload: String
                if trimmed.hasPrefix("data:") {
                    payload = String(trimmed.dropFirst(5))
                        .trimmingCharacters(in: .whitespaces)
                } else if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                    payload = trimmed
                } else {
                    continue
                }
                if payload.isEmpty { continue }
                if payload == "[DONE]" { break }
                guard let event = DotJSON.object(from: Data(payload.utf8))
                    as? [String: Any] else {
                    if payload.lowercased().contains("error") {
                        failure = .other(payload)
                        break
                    }
                    continue
                }
                if let eventFailure = DotStreamParsing.streamFailure(event) {
                    failure = eventFailure
                    break
                }
                let delta = DotStreamParsing.deltaText(from: event)
                if !delta.isEmpty {
                    accumulated += delta
                    if accumulated != lastEmitted {
                        lastEmitted = accumulated
                        onPartial(accumulated)
                    }
                }
                let final = DotStreamParsing.finalText(from: event)
                if !final.isEmpty, final.count >= accumulated.count, final != accumulated {
                    accumulated = final
                    if accumulated != lastEmitted {
                        lastEmitted = accumulated
                        onPartial(accumulated)
                    }
                }
                if DotStreamParsing.isDoneEvent(event) { break }
            }
        } catch {
            if cancelled || Task.isCancelled || error is CancellationError {
                return .stopped
            }
            if let urlError = error as? URLError, urlError.code == .cancelled {
                return .stopped
            }
            if failure == nil && accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .failed("Dot 读取回复失败：\(error.localizedDescription)")
            }
        }
        if cancelled || Task.isCancelled { return .stopped }
        if let failure {
            switch failure {
            case .quota(let resetAt, let message):
                return await quotaExceededOutcome(resetAt: resetAt, message: message)
            case .risk(let message):
                return .unavailable("\(message)，已回到网页会话")
            case .forbidden(let message):
                return .unavailable("\(message)，已回到网页会话")
            case .needsAuth(let message):
                return .needsAuth(message)
            case .other(let message):
                if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .failed(message)
                }
            }
        }
        if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failed("Dot 没有返回文字回复")
        }
        return .success(accumulated)
    }

    private func finishJSONResponse(
        data: Data,
        onPartial: @escaping @MainActor (String) -> Void
    ) async -> MuseChatOutcome {
        guard let value = DotJSON.object(from: data) else {
            return .failed("Dot 返回的内容无法解析")
        }
        if let object = value as? [String: Any],
           let failure = DotStreamParsing.streamFailure(object) {
            switch failure {
            case .quota(let resetAt, let message):
                return await quotaExceededOutcome(resetAt: resetAt, message: message)
            case .risk(let message):
                return .unavailable("\(message)，已回到网页会话")
            case .forbidden(let message):
                return .unavailable("\(message)，已回到网页会话")
            case .needsAuth(let message):
                return .needsAuth(message)
            case .other(let message):
                return .failed(message)
            }
        }
        let text = DotStreamParsing.replyText(from: value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .failed("Dot 没有返回文字回复")
        }
        onPartial(text)
        return .success(text)
    }

    private func outcome(for result: DotHTTPResult) async -> MuseChatOutcome {
        switch result {
        case .ok:
            return .failed("Dot 返回了意外的响应")
        case .needsAuth(let message):
            return .needsAuth(message)
        case .forbidden(let message):
            return .unavailable("\(message)，已回到网页会话")
        case .riskControl(let message):
            return .unavailable("\(message)，已回到网页会话")
        case .quotaExceeded(let resetAt, let message):
            return await quotaExceededOutcome(resetAt: resetAt, message: message)
        case .unavailable(let message):
            return .failed(message)
        }
    }

    /// 额度用尽时带上重置或到期提示；不改账号资料，页面上还能看到额度窗口。
    private func quotaExceededOutcome(
        resetAt: Date?,
        message: String
    ) async -> MuseChatOutcome {
        var hint: String?
        if let resetAt {
            hint = DotProtocol.resetText(until: resetAt)
        }
        if hint == nil {
            if case .success(let info) = await DotProtocol.fetchQuota(profileID: profileID) {
                if let window = info.windows.first(where: { $0.isExhausted })
                    ?? info.windows.first {
                    if window.hasExpired {
                        hint = "额度窗口已到期，等待刷新"
                    } else if let reset = DotProtocol.resetText(for: window) {
                        hint = reset
                    }
                }
            }
        }
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = "Dot 额度已用尽" }
        if let hint { text += "，\(hint)" }
        return .failed(text)
    }

    private func drain(_ bytes: URLSession.AsyncBytes, limit: Int) async -> Data {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
                if cancelled || Task.isCancelled { break }
            }
        } catch {
            // 读失败时返回已经读到的部分
        }
        return data
    }
}
