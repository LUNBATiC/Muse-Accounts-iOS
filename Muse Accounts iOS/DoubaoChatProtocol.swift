import Foundation

enum DoubaoChatStreamFailure {
    case needsAuth(String)
    case other(String)

    var message: String {
        switch self {
        case .needsAuth(let message), .other(let message):
            return message
        }
    }
}

enum DoubaoStreamChunk {
    case delta(String)
    case final(String)
    case done
    case failure(DoubaoChatStreamFailure)
}

/// 小豆实时回复的解析：SSE 或整段 JSON 里的增量文字、完整回复与错误。
@MainActor
enum DoubaoStreamParsing {
    static func eventType(_ event: [String: Any]) -> String {
        (DoubaoJSON.string(event["type"]) ?? DoubaoJSON.string(event["event"]) ?? "")
            .lowercased()
    }

    static func eventTypeCode(_ event: [String: Any]) -> Int? {
        guard let value = DoubaoJSON.number(event["event_type"])
            ?? DoubaoJSON.number(event["eventType"]) else { return nil }
        return Int(value)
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
        if DoubaoJSON.bool(event["done"]) == true { return true }
        if let choices = event["choices"] as? [Any],
           let first = choices.first as? [String: Any],
           let reason = DoubaoJSON.string(first["finish_reason"] ?? first["finishReason"]),
           !reason.isEmpty {
            return true
        }
        return false
    }

    static func streamFailure(_ event: [String: Any]) -> DoubaoChatStreamFailure? {
        let type = eventType(event)
        var code = (DoubaoJSON.string(event["code"])
            ?? DoubaoJSON.string(event["error_code"])
            ?? DoubaoJSON.string(event["errorCode"])
            ?? (event["event_data"] as? [String: Any]).flatMap {
                DoubaoJSON.string($0["code"])
            }
            ?? "").lowercased()
        var message = DoubaoJSON.string(event["message"])
            ?? DoubaoJSON.string(event["detail"])
            ?? ""
        var hasErrorValue = false
        if let errorValue = event["error"], !(errorValue is NSNull) {
            if let error = errorValue as? [String: Any] {
                hasErrorValue = !error.isEmpty
                if code.isEmpty {
                    code = (DoubaoJSON.string(error["code"])
                        ?? DoubaoJSON.string(error["type"])
                        ?? "").lowercased()
                }
                if message.isEmpty {
                    message = DoubaoJSON.string(error["message"]) ?? ""
                }
            } else if let errorText = DoubaoJSON.string(errorValue) {
                hasErrorValue = true
                if message.isEmpty { message = errorText }
            }
        }
        let hasError = type.contains("error")
            || hasErrorValue
            || (type.isEmpty && !code.isEmpty)
        guard hasError else { return nil }
        let numericCode = Int(code)
        if DoubaoProtocol.looksLikeAuthFailure(code: numericCode, message: message)
            || code.contains("auth")
            || code.contains("token") {
            return .needsAuth(
                message.isEmpty ? "小豆登录已过期" : "小豆登录已过期：\(message)"
            )
        }
        return .other(message.isEmpty ? "小豆返回了错误" : message)
    }

    /// 一条流事件里的文字：增量、完整回复、结束信号或错误。
    static func parse(_ event: [String: Any]) -> DoubaoStreamChunk? {
        if let failure = streamFailure(event) { return .failure(failure) }
        if isDoneEvent(event) { return .done }
        let type = eventType(event)
        let typeCode = eventTypeCode(event)

        if let eventData = event["event_data"] ?? event["eventData"], !(eventData is NSNull) {
            if let text = eventData as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                    if let nested = DoubaoJSON.object(from: Data(text.utf8)) as? [String: Any],
                       let chunk = parse(nested) {
                        return chunk
                    }
                }
                if !text.isEmpty {
                    return .delta(text)
                }
            } else if let nested = eventData as? [String: Any] {
                if let chunk = parse(nested) { return chunk }
            }
        }

        if let delta = event["delta"] {
            if let text = delta as? String, !text.isEmpty {
                return .delta(text)
            }
            if let dict = delta as? [String: Any] {
                if let text = DoubaoJSON.rawString(dict["content"])
                    ?? DoubaoJSON.rawString(dict["text"]) {
                    return .delta(text)
                }
            }
        }

        if let message = event["message"] {
            if let text = DoubaoJSON.rawString(message) {
                if type.contains("delta") { return .delta(text) }
                if type == "message" || type == "assistant_message" || type.isEmpty {
                    return .final(text)
                }
            }
            if let dict = message as? [String: Any] {
                if let text = DoubaoJSON.rawString(dict["content"])
                    ?? DoubaoJSON.rawString(dict["text"]) {
                    if type.contains("delta") { return .delta(text) }
                    return .final(text)
                }
            }
        }

        if let choices = event["choices"] as? [Any],
           let first = choices.first as? [String: Any] {
            if let delta = first["delta"] as? [String: Any] {
                if let text = DoubaoJSON.rawString(delta["content"])
                    ?? DoubaoJSON.rawString(delta["text"]) {
                    return .delta(text)
                }
            }
            if let message = first["message"] as? [String: Any] {
                if let text = DoubaoJSON.rawString(message["content"])
                    ?? DoubaoJSON.rawString(message["text"]) {
                    return .final(text)
                }
            }
            let hasFinish = !(DoubaoJSON.string(first["finish_reason"]
                ?? first["finishReason"]) ?? "").isEmpty
            if hasFinish { return .done }
            if type.isEmpty, let text = DoubaoJSON.rawString(first["text"]) {
                return .delta(text)
            }
        }

        if type.contains("delta") || type.contains("chunk") || type.contains("partial") {
            if let text = DoubaoJSON.rawString(event["text"])
                ?? DoubaoJSON.rawString(event["content"])
                ?? DoubaoJSON.rawString(event["token"])
                ?? DoubaoJSON.rawString(event["value"]) {
                return .delta(text)
            }
        }

        if type == "message" || type == "assistant_message" || type == "response.output_text" {
            if let text = DoubaoJSON.rawString(event["content"])
                ?? DoubaoJSON.rawString(event["text"]) {
                return .final(text)
            }
        }

        if type.isEmpty, typeCode == nil {
            if let text = DoubaoJSON.rawString(event["content"])
                ?? DoubaoJSON.rawString(event["text"]) {
                return .delta(text)
            }
        }

        return nil
    }
}

/// 一个小豆账号一次直连发送：用账号自己网页存储里的 Cookie 调它的流式接口；
/// 失败时交给调用方回到网页会话。
@MainActor
final class DoubaoChatClient {
    private let profileID: UUID
    private let conversationID: String?
    private var cancelled = false

    init(profileID: UUID, conversationID: String? = nil) {
        self.profileID = profileID
        self.conversationID = conversationID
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
            return .unavailable("小豆直连暂不支持附件，已回到网页会话")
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
        return .unavailable("小豆直连没有需要处理的审批")
    }

    private func runSend(
        prompt: String,
        onPartial: @escaping @MainActor (String) -> Void
    ) async -> MuseChatOutcome {
        let cookieHeader = await DoubaoHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .needsAuth("缺少小豆登录 Cookie")
        }
        if cancelled || Task.isCancelled { return .stopped }

        let targetConversation: String
        if let preferred = conversationID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty {
            targetConversation = preferred
        } else {
            switch await DoubaoProtocol.ensureConversation(
                profileID: profileID,
                preferredConversationID: nil
            ) {
            case .success(let value):
                targetConversation = value
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable("\(message)，已回到网页会话")
            }
        }
        if cancelled || Task.isCancelled { return .stopped }

        guard let url = URL(string: DoubaoHTTP.apiBase + "/chat/completion") else {
            return .unavailable("小豆地址无效，已回到网页会话")
        }
        let body: [String: Any] = [
            "conversation_id": targetConversation,
            "local_conversation_id": targetConversation,
            "messages": [["role": "user", "content": prompt]],
            "completion_id": UUID().uuidString.lowercased(),
            "stream": true
        ]
        let request = DoubaoHTTP.makeRequest(
            url: url,
            method: "POST",
            jsonBody: body,
            cookieHeader: cookieHeader,
            accept: "text/event-stream",
            timeout: 600
        )
        do {
            let (bytes, response) = try await DoubaoHTTP.streamSession(for: profileID).bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable("小豆返回无效响应，已回到网页会话")
            }
            await DoubaoHTTP.storeCookies(from: http, for: profileID)
            if !(200..<300).contains(http.statusCode) {
                let data = await drain(bytes, limit: 8192)
                if cancelled || Task.isCancelled { return .stopped }
                switch DoubaoProtocol.interpret(
                    data: data,
                    response: http,
                    label: "小豆发送消息"
                ) {
                case .needsAuth(let message):
                    return .needsAuth(message)
                case .unavailable(let message):
                    return .unavailable("\(message)，已回到网页会话")
                case .ok:
                    return .unavailable(
                        "小豆发送消息返回 HTTP \(http.statusCode)，已回到网页会话"
                    )
                }
            }
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "")
                .lowercased()
            if contentType.contains("text/event-stream") || contentType.contains("ndjson") {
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
            return .unavailable(
                "小豆发送失败：\(error.localizedDescription)，已回到网页会话"
            )
        }
    }

    private func readEventStream(
        bytes: URLSession.AsyncBytes,
        onPartial: @escaping @MainActor (String) -> Void
    ) async -> MuseChatOutcome {
        var accumulated = ""
        var lastEmitted = ""
        var failure: DoubaoChatStreamFailure?
        var finished = false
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
                guard let event = DoubaoJSON.object(from: Data(payload.utf8))
                    as? [String: Any] else {
                    continue
                }
                switch DoubaoStreamParsing.parse(event) {
                case .delta(let text):
                    accumulated += text
                    if accumulated != lastEmitted {
                        lastEmitted = accumulated
                        onPartial(accumulated)
                    }
                case .final(let text):
                    if !text.isEmpty {
                        if accumulated.isEmpty
                            || text.hasPrefix(accumulated)
                            || text.count >= accumulated.count {
                            accumulated = text
                        } else {
                            // 看起来是后面的一段增量文字，接在已有回复后面
                            accumulated += text
                        }
                        if accumulated != lastEmitted {
                            lastEmitted = accumulated
                            onPartial(accumulated)
                        }
                    }
                case .done:
                    finished = true
                case .failure(let streamFailure):
                    failure = streamFailure
                case .none:
                    break
                }
                if failure != nil || finished { break }
            }
        } catch {
            if cancelled || Task.isCancelled || error is CancellationError {
                return .stopped
            }
            if let urlError = error as? URLError, urlError.code == .cancelled {
                return .stopped
            }
            if failure == nil {
                if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .unavailable(
                        "小豆读取回复失败：\(error.localizedDescription)，已回到网页会话"
                    )
                }
            }
        }
        if cancelled || Task.isCancelled { return .stopped }
        if let failure {
            switch failure {
            case .needsAuth(let message):
                return .needsAuth(message)
            case .other(let message):
                if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .unavailable("\(message)，已回到网页会话")
                }
            }
        }
        if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .unavailable("小豆没有返回文字回复，已回到网页会话")
        }
        return .success(accumulated)
    }

    private func finishJSONResponse(
        data: Data,
        onPartial: @escaping @MainActor (String) -> Void
    ) async -> MuseChatOutcome {
        guard let value = DoubaoJSON.object(from: data) else {
            return .unavailable("小豆返回的内容无法解析，已回到网页会话")
        }
        if let object = value as? [String: Any] {
            if let failure = DoubaoStreamParsing.streamFailure(object) {
                switch failure {
                case .needsAuth(let message):
                    return .needsAuth(message)
                case .other(let message):
                    return .unavailable("\(message)，已回到网页会话")
                }
            }
        }
        let text = Self.replyText(from: value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .unavailable("小豆没有返回文字回复，已回到网页会话")
        }
        onPartial(text)
        return .success(text)
    }

    /// 整段 JSON 回复里的文字：常见的 content、text、message、choices 与 data 形状都读。
    private static func replyText(from value: Any, depth: Int = 0) -> String {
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
        for key in ["content", "text", "reply", "output_text", "answer", "delta", "event_data"] {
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
