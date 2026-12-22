import Foundation

enum HarkChatError: LocalizedError {
    case needsAuth(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .needsAuth(let message), .unavailable(let message):
            return message
        }
    }
}

/// 一个 Hark 账号一次直连发送：用账号自己的网页 Cookie 调 Hark 的会话、
/// 上传、发送、轮询与审批接口；协议处理不了时交给调用方回到网页会话。
@MainActor
final class HarkChatClient {
    private let profileID: UUID
    private var cancelled = false

    private static let workingStatuses: Set<String> = [
        "running", "pending", "queued", "generating", "searching", "processing"
    ]
    private static let approvalStatuses: Set<String> = [
        "waiting_approval", "requires_action", "pending_approval",
        "awaiting_confirmation", "waiting_confirmation", "approval_required",
        "needs_approval", "requires_approval"
    ]
    private static let failureStatuses: Set<String> = ["failed", "error", "cancelled"]
    private static let knownNonImageExtensions: [String] = [
        ".pdf", ".txt", ".md", ".csv", ".json", ".zip", ".doc", ".docx",
        ".xls", ".xlsx", ".mp3", ".wav", ".ogg"
    ]
    private static let timezone: String = {
        let identifier = TimeZone.current.identifier
        return identifier.isEmpty ? "Asia/Shanghai" : identifier
    }()

    init(profileID: UUID) {
        self.profileID = profileID
    }

    func cancel() {
        cancelled = true
    }

    // MARK: - 发送与继续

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
        if attachments.count > MuseMediaLimits.maxCount {
            return .failed("一条消息最多 12 个附件")
        }
        if cancelled || Task.isCancelled { return .stopped }

        let cookieHeader = await HarkHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.isEmpty else { return .needsAuth("缺少 Hark 登录 Cookie") }
        if cancelled || Task.isCancelled { return .stopped }

        let cid: String
        do {
            cid = try await fetchMainConversation(cookieHeader: cookieHeader)
        } catch let error as HarkChatError {
            return outcome(for: error)
        } catch {
            return .unavailable("Hark 获取主会话失败：\(error.localizedDescription)，已回到网页会话")
        }
        if cancelled || Task.isCancelled { return .stopped }

        let managerID = Self.newIdentifier()
        var messages: [String: HarkMsgState] = [:]
        if case .frames(let frames) = await fetchPollFrames(
            cid: cid,
            manager: managerID,
            cookieHeader: cookieHeader
        ) {
            for frame in frames {
                applyFrame(frame, cid: cid, ignoredApprovalIDs: [], messages: &messages)
            }
        }
        let beforeIDs = Set(messages.keys)
        if cancelled || Task.isCancelled { return .stopped }

        var uploaded: [[String: Any]] = []
        if !attachments.isEmpty {
            do {
                uploaded = try await uploadAttachments(
                    attachments,
                    cid: cid,
                    cookieHeader: cookieHeader
                )
                onAttachmentsUploaded?()
            } catch let error as HarkChatError {
                return outcome(for: error)
            } catch {
                return .unavailable("\(error.localizedDescription)，已回到网页会话")
            }
        }
        if cancelled || Task.isCancelled { return .stopped }

        let effectivePrompt = trimmedPrompt.isEmpty && !uploaded.isEmpty
            ? "请查看并处理我上传的附件。"
            : trimmedPrompt
        let responseMessageID = Self.newIdentifier()
        var body: [String: Any] = [
            "timezone": Self.timezone,
            "conversationId": cid,
            "message": effectivePrompt,
            "idempotencyKey": Self.newIdentifier(),
            "responseMessageId": responseMessageID
        ]
        if !uploaded.isEmpty {
            body["attachments"] = uploaded
        }

        do {
            let (data, http) = try await HarkHTTP.send(
                profileID: profileID,
                method: "POST",
                path: "/messages/send",
                query: [URLQueryItem(name: "cid", value: cid)],
                jsonBody: body,
                cookieHeader: cookieHeader,
                timeout: 60
            )
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth("Hark 登录已过期")
            }
            guard (200..<300).contains(http.statusCode) else {
                let snippet = HarkJSON.snippet(data)
                let message = snippet.isEmpty
                    ? "Hark 发送返回 HTTP \(http.statusCode)"
                    : "Hark 发送返回 HTTP \(http.statusCode)：\(snippet)"
                return .unavailable(message)
            }
        } catch {
            if cancelled || Task.isCancelled { return .stopped }
            return .unavailable("Hark 发送请求失败：\(error.localizedDescription)，已回到网页会话")
        }
        if cancelled || Task.isCancelled { return .stopped }

        let poll = await pollReply(
            cid: cid,
            cookieHeader: cookieHeader,
            managerID: managerID,
            beforeIDs: beforeIDs,
            initialMessages: messages,
            ignoredApprovalIDs: [],
            preTexts: nil,
            onPartial: onPartial,
            autoApprove: autoApprove,
            onAutoApproved: onAutoApproved
        )
        return await finishPollOutcome(poll, cookieHeader: cookieHeader, onMedia: onMedia)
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
        let cookieHeader = await HarkHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.isEmpty else { return .needsAuth("缺少 Hark 登录 Cookie") }
        if cancelled || Task.isCancelled { return .stopped }

        guard let cid = approval.conversationID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !cid.isEmpty else {
            return .unavailable("Hark 审批缺少会话 ID，请切回网页端处理")
        }

        let managerID = Self.newIdentifier()
        var ignoredApprovalIDs: Set<String> = []
        let requestID = approval.approvalID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestID.isEmpty {
            ignoredApprovalIDs.insert(requestID)
        }

        var messages: [String: HarkMsgState] = [:]
        var beforeIDs: Set<String> = []
        var preTexts: [String: String] = [:]
        var latestAssistantID: String?
        if case .frames(let frames) = await fetchPollFrames(
            cid: cid,
            manager: managerID,
            cookieHeader: cookieHeader
        ) {
            for frame in frames {
                trackLatestAssistant(in: frame, latestAssistantID: &latestAssistantID)
                applyFrame(
                    frame,
                    cid: cid,
                    ignoredApprovalIDs: ignoredApprovalIDs,
                    messages: &messages
                )
            }
            for (id, message) in messages {
                if message.role.lowercased() == "assistant" {
                    preTexts[id] = message.content
                }
                let low = message.jobStatus.lowercased()
                let isActive = message.isStreaming
                    || message.pendingApproval != nil
                    || Self.workingStatuses.contains(low)
                    || Self.approvalStatuses.contains(low)
                if !isActive && latestAssistantID != id {
                    beforeIDs.insert(id)
                }
            }
        }
        if cancelled || Task.isCancelled { return .stopped }

        do {
            try await submitApproval(
                approval: approval,
                cid: cid,
                decisionValue: decision.decision,
                cookieHeader: cookieHeader
            )
        } catch let error as HarkChatError {
            return outcome(for: error)
        } catch {
            return .unavailable("Hark 提交审批失败：\(error.localizedDescription)，已回到网页会话")
        }
        clearApprovalStates(in: &messages, matching: approval)
        if cancelled || Task.isCancelled { return .stopped }

        let poll = await pollReply(
            cid: cid,
            cookieHeader: cookieHeader,
            managerID: managerID,
            beforeIDs: beforeIDs,
            initialMessages: messages,
            ignoredApprovalIDs: ignoredApprovalIDs,
            preTexts: preTexts,
            onPartial: onPartial,
            autoApprove: autoApprove,
            onAutoApproved: onAutoApproved
        )
        return await finishPollOutcome(poll, cookieHeader: cookieHeader, onMedia: onMedia)
    }

    private func finishPollOutcome(
        _ poll: HarkPollOutcome,
        cookieHeader: String,
        onMedia: (@MainActor ([MuseChatMediaItem]) -> Void)?
    ) async -> MuseChatOutcome {
        if poll.stopped || cancelled || Task.isCancelled { return .stopped }
        if let approval = poll.approval {
            return .awaitingApproval(
                partial: MuseMediaCollector.stripSandboxPlaceholders(from: poll.text),
                approval: approval
            )
        }
        if let needsAuth = poll.needsAuth {
            return .needsAuth(needsAuth)
        }
        if let failure = poll.failure {
            return .unavailable(failure)
        }
        if !poll.mediaItems.isEmpty {
            let media = await resolveMediaItems(poll.mediaItems, cookieHeader: cookieHeader)
            if cancelled || Task.isCancelled { return .stopped }
            if !media.isEmpty {
                onMedia?(media)
            }
        }
        let finalText = MuseMediaCollector.stripSandboxPlaceholders(from: poll.text)
        return .success(finalText)
    }

    private func outcome(for error: HarkChatError) -> MuseChatOutcome {
        switch error {
        case .needsAuth(let message):
            return .needsAuth(message)
        case .unavailable(let message):
            return .unavailable(message)
        }
    }

    private static func newIdentifier() -> String {
        UUID().uuidString.lowercased()
    }

    // MARK: - Hark 会话与发送

    private func fetchMainConversation(cookieHeader: String) async throws -> String {
        let (data, http) = try await HarkHTTP.send(
            profileID: profileID,
            method: "GET",
            path: "/conversations/main",
            query: [URLQueryItem(name: "timezone", value: Self.timezone)],
            cookieHeader: cookieHeader,
            timeout: 15
        )
        if http.statusCode == 401 || http.statusCode == 403 {
            throw HarkChatError.needsAuth("Hark 登录已过期")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HarkChatError.unavailable("Hark 主会话返回 HTTP \(http.statusCode)")
        }
        guard let object = HarkJSON.object(from: data) as? [String: Any],
              let cid = HarkJSON.string(object["conversationId"])
                  ?? HarkJSON.string(object["id"]) else {
            throw HarkChatError.unavailable("Hark 主会话缺少 conversationId")
        }
        return cid
    }

    private func submitApproval(
        approval: MuseApprovalRequest,
        cid: String,
        decisionValue: String,
        cookieHeader: String
    ) async throws {
        let body: [String: Any] = [
            "conversationId": cid,
            "dispatchId": approval.dispatchID ?? "",
            "requestId": approval.approvalID,
            "type": "user_input",
            "value": decisionValue
        ]
        let (data, http) = try await HarkHTTP.send(
            profileID: profileID,
            method: "POST",
            path: "/messages/tool-response",
            jsonBody: body,
            cookieHeader: cookieHeader,
            timeout: 35
        )
        if http.statusCode == 401 || http.statusCode == 403 {
            throw HarkChatError.needsAuth("Hark 登录已过期")
        }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = HarkJSON.snippet(data, limit: 160)
            let message = snippet.isEmpty
                ? "Hark 审批提交返回 HTTP \(http.statusCode)"
                : "Hark 审批提交返回 HTTP \(http.statusCode)：\(snippet)"
            throw HarkChatError.unavailable(message)
        }
    }

    // MARK: - 附件上传

    private func uploadAttachments(
        _ attachments: [MuseUploadAttachment],
        cid: String,
        cookieHeader: String
    ) async throws -> [[String: Any]] {
        var output: [[String: Any]] = []
        let encodedCID = Self.pathSegment(cid)
        for attachment in attachments {
            if cancelled || Task.isCancelled { throw CancellationError() }
            let mime = attachment.mimeType
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
                ? "application/octet-stream"
                : attachment.mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
            let presignBody: [String: Any] = [
                "filename": attachment.name,
                "content_type": mime,
                "size": attachment.data.count
            ]
            let (presignData, presignHTTP) = try await HarkHTTP.send(
                profileID: profileID,
                method: "POST",
                path: "/files/upload/\(encodedCID)/presign",
                jsonBody: presignBody,
                cookieHeader: cookieHeader,
                timeout: 30
            )
            if presignHTTP.statusCode == 401 || presignHTTP.statusCode == 403 {
                throw HarkChatError.needsAuth("Hark 登录已过期")
            }
            guard (200..<300).contains(presignHTTP.statusCode) else {
                throw HarkChatError.unavailable("Hark 上传签名返回 HTTP \(presignHTTP.statusCode)")
            }
            guard let presign = HarkJSON.object(from: presignData) as? [String: Any],
                  let uploadURL = HarkJSON.string(presign["upload_url"]),
                  let attachmentID = HarkJSON.string(presign["attachment_id"]),
                  let s3Key = HarkJSON.string(presign["s3_key"]) else {
                throw HarkChatError.unavailable("Hark 预签名缺少上传信息")
            }
            let path = HarkJSON.string(presign["path"]) ?? ""
            let putContentType = HarkJSON.string(presign["content_type"]) ?? mime

            do {
                let uploadHTTP = try await HarkHTTP.upload(
                    profileID: profileID,
                    urlString: uploadURL,
                    data: attachment.data,
                    contentType: putContentType,
                    timeout: 120
                )
                guard (200..<300).contains(uploadHTTP.statusCode) else {
                    throw HarkChatError.unavailable(
                        "Hark S3 上传返回 HTTP \(uploadHTTP.statusCode)"
                    )
                }
            } catch let error as HarkChatError {
                throw error
            } catch {
                throw HarkChatError.unavailable(
                    "Hark S3 文件直传失败：\(error.localizedDescription)"
                )
            }

            let encodedAttachmentID = Self.pathSegment(attachmentID)
            let (finishData, finishHTTP) = try await HarkHTTP.send(
                profileID: profileID,
                method: "POST",
                path: "/files/\(encodedCID)/\(encodedAttachmentID)/finalize",
                jsonBody: ["s3_key": s3Key, "path": path],
                cookieHeader: cookieHeader,
                timeout: 30
            )
            if finishHTTP.statusCode == 401 || finishHTTP.statusCode == 403 {
                throw HarkChatError.needsAuth("Hark 登录已过期")
            }
            guard (200..<300).contains(finishHTTP.statusCode) else {
                throw HarkChatError.unavailable("Hark 上传确认返回 HTTP \(finishHTTP.statusCode)")
            }
            let finished = HarkJSON.object(from: finishData) as? [String: Any] ?? [:]
            let finalID = HarkJSON.string(finished["attachment_id"]) ?? attachmentID
            let finalName = HarkJSON.string(finished["name"]) ?? attachment.name
            let finalMediaType = HarkJSON.string(finished["media_type"]) ?? putContentType
            let finalSize = HarkJSON.number(finished["size"]).flatMap { value in
                value.isFinite ? Int(value) : nil
            } ?? attachment.data.count
            let finalPath = HarkJSON.string(finished["path"]) ?? path
            let finalS3Key = HarkJSON.string(finished["s3_key"]) ?? s3Key
            output.append([
                "attachment_id": finalID,
                "name": finalName,
                "media_type": finalMediaType,
                "size": finalSize,
                "path": finalPath,
                "s3_key": finalS3Key,
                "kind": "file"
            ])
        }
        return output
    }

    // MARK: - 同步轮询

    private enum HarkPollFetch {
        case frames([Any])
        case needsAuth
        case failed
    }

    private struct HarkPollOutcome {
        var text: String = ""
        var mediaItems: [[String: Any]] = []
        var approval: MuseApprovalRequest?
        var failure: String?
        var needsAuth: String?
        var stopped = false
    }

    private func fetchPollFrames(
        cid: String,
        manager: String,
        cookieHeader: String
    ) async -> HarkPollFetch {
        let query = [
            URLQueryItem(name: "conversationId", value: cid),
            URLQueryItem(name: "manager", value: manager),
            URLQueryItem(name: "v", value: "2"),
            URLQueryItem(name: "mode", value: "in_tab"),
            URLQueryItem(name: "dial", value: "initial"),
            URLQueryItem(name: "first", value: "1")
        ]
        do {
            let (data, http) = try await HarkHTTP.send(
                profileID: profileID,
                method: "GET",
                path: "/sync/poll",
                query: query,
                cookieHeader: cookieHeader,
                timeout: 30
            )
            if http.statusCode == 401 || http.statusCode == 403 {
                return .needsAuth
            }
            guard (200..<300).contains(http.statusCode) else { return .failed }
            guard let object = HarkJSON.object(from: data) as? [String: Any],
                  let frames = object["frames"] as? [Any] else {
                return .failed
            }
            return .frames(frames)
        } catch {
            return .failed
        }
    }

    private func pollReply(
        cid: String,
        cookieHeader: String,
        managerID: String,
        beforeIDs: Set<String>,
        initialMessages: [String: HarkMsgState],
        ignoredApprovalIDs: Set<String>,
        preTexts: [String: String]?,
        onPartial: @escaping @MainActor (String) -> Void,
        autoApprove: MuseAutoApprovePolicy?,
        onAutoApproved: (@MainActor (MuseApprovalRequest, MuseApprovalOption, Int) -> Void)?
    ) async -> HarkPollOutcome {
        var messages = initialMessages
        var ignored = ignoredApprovalIDs
        var lastEmitted = ""
        let startedAt = Date()
        let hardDeadline = startedAt.addingTimeInterval(240)
        var idleDeadline = startedAt.addingTimeInterval(90)
        var sawChange = preTexts == nil
        var autoApprovalRounds = 0

        pollLoop: while Date() < idleDeadline && Date() < hardDeadline {
            if cancelled || Task.isCancelled {
                return HarkPollOutcome(stopped: true)
            }
            switch await fetchPollFrames(
                cid: cid,
                manager: managerID,
                cookieHeader: cookieHeader
            ) {
            case .frames(let frames):
                for frame in frames {
                    applyFrame(
                        frame,
                        cid: cid,
                        ignoredApprovalIDs: ignored,
                        messages: &messages
                    )
                }
            case .needsAuth:
                return HarkPollOutcome(needsAuth: "Hark 登录已过期")
            case .failed:
                break
            }
            if cancelled || Task.isCancelled {
                return HarkPollOutcome(stopped: true)
            }

            let rawCandidates = messages.values.filter { message in
                message.role.lowercased() == "assistant"
                    && !beforeIDs.contains(message.id)
            }
            if rawCandidates.isEmpty {
                try? await Task.sleep(nanoseconds: 450_000_000)
                continue
            }

            let newAssistant: [HarkMsgState]
            if let preTexts {
                let brandNew = rawCandidates.filter { preTexts[$0.id] == nil }
                newAssistant = brandNew.isEmpty ? rawCandidates : brandNew
            } else {
                newAssistant = rawCandidates
            }

            let anyActive = newAssistant.contains { message in
                message.isStreaming
                    || Self.workingStatuses.contains(message.jobStatus.lowercased())
            }
            let allowUnchanged = Date().timeIntervalSince(startedAt) >= 15
            var deferOldStatus = false
            if let preTexts {
                let changed = anyActive || newAssistant.contains { message in
                    preTexts[message.id] == nil || preTexts[message.id] != message.content
                }
                if changed {
                    sawChange = true
                }
                deferOldStatus = !sawChange && !allowUnchanged
            }
            let best = bestPayload(in: newAssistant)
            let bestContinuation = best.map {
                continuationText(for: $0, preTexts: preTexts)
            } ?? ""

            for message in newAssistant {
                guard let request = message.pendingApproval else { continue }
                if let policy = autoApprove,
                   autoApprovalRounds < policy.maxRounds,
                   policy.enabled,
                   let option = pickAutoOption(for: request) {
                    do {
                        try await submitApproval(
                            approval: request,
                            cid: cid,
                            decisionValue: option.decision,
                            cookieHeader: cookieHeader
                        )
                        if cancelled || Task.isCancelled {
                            return HarkPollOutcome(stopped: true)
                        }
                        ignored.insert(request.approvalID)
                        autoApprovalRounds += 1
                        clearApprovalStates(in: &messages, matching: request)
                        onAutoApproved?(request, option, autoApprovalRounds)
                        idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                        continue pollLoop
                    } catch let error as HarkChatError {
                        if case .needsAuth(let message) = error {
                            return HarkPollOutcome(needsAuth: message)
                        }
                    } catch {
                        if cancelled || Task.isCancelled {
                            return HarkPollOutcome(stopped: true)
                        }
                    }
                }
                return HarkPollOutcome(
                    text: bestContinuation,
                    approval: request
                )
            }

            for message in newAssistant {
                let low = message.jobStatus.lowercased()
                if Self.approvalStatuses.contains(low) {
                    if deferOldStatus, preTexts?[message.id] != nil { continue }
                    return HarkPollOutcome(
                        failure: message.error
                            ?? "Hark 当前操作需要授权或交互确认，请切回「网页端」处理"
                    )
                }
                if Self.failureStatuses.contains(low) || message.error != nil {
                    if deferOldStatus, preTexts?[message.id] != nil { continue }
                    return HarkPollOutcome(
                        failure: message.error
                            ?? "Hark 任务状态异常: \(message.jobStatus)"
                    )
                }
            }

            if !anyActive && deferOldStatus {
                try? await Task.sleep(nanoseconds: 450_000_000)
                continue
            }

            if let best {
                let hasText = !bestContinuation
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
                if hasText && bestContinuation != lastEmitted {
                    lastEmitted = bestContinuation
                    onPartial(bestContinuation)
                    idleDeadline = min(Date().addingTimeInterval(75), hardDeadline)
                } else if anyActive {
                    idleDeadline = min(Date().addingTimeInterval(60), hardDeadline)
                }
                if !anyActive {
                    var mediaItems: [[String: Any]] = []
                    for message in newAssistant {
                        mediaItems.append(contentsOf: message.artifacts)
                        mediaItems.append(contentsOf: message.attachments)
                    }
                    return HarkPollOutcome(
                        text: bestContinuation,
                        mediaItems: mediaItems
                    )
                }
            } else if anyActive {
                idleDeadline = min(Date().addingTimeInterval(60), hardDeadline)
            }

            let sleepMilliseconds = lastEmitted.isEmpty ? 450 : 300
            try? await Task.sleep(nanoseconds: UInt64(sleepMilliseconds) * 1_000_000)
        }

        if cancelled || Task.isCancelled {
            return HarkPollOutcome(stopped: true)
        }
        return HarkPollOutcome(failure: "Hark 协议拉取回复超时，已回到网页会话")
    }

    private func bestPayload(in messages: [HarkMsgState]) -> HarkMsgState? {
        var best: HarkMsgState?
        for message in messages {
            let hasText = !message.content
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
            let mediaCount = message.artifacts.count + message.attachments.count
            guard hasText || mediaCount > 0 else { continue }
            guard let current = best else {
                best = message
                continue
            }
            let currentMediaCount = current.artifacts.count + current.attachments.count
            if message.content.count > current.content.count
                || (message.content.count == current.content.count
                    && mediaCount > currentMediaCount) {
                best = message
            }
        }
        return best
    }

    /// 审批后 Hark 会继续补全同一条助手消息；把已经显示过的开头去掉，
    /// 只把新补上的部分交给会话，和 Muse 的续写合并方式保持一致。
    private func continuationText(
        for message: HarkMsgState,
        preTexts: [String: String]?
    ) -> String {
        guard let preTexts,
              let old = preTexts[message.id],
              !old.isEmpty,
              message.content.hasPrefix(old) else {
            return message.content
        }
        return String(message.content.dropFirst(old.count))
    }

    private func pickAutoOption(for request: MuseApprovalRequest) -> MuseApprovalOption? {
        let allowWords = ["allow", "approve", "approved", "yes", "accept", "ok", "允许", "同意", "确认"]
        if let preferred = request.options.first(where: { option in
            guard !option.destructive else { return false }
            let text = (option.label + " " + option.decision).lowercased()
            return allowWords.contains { text.contains($0) }
        }) {
            return preferred
        }
        if let allow = request.options.first(where: { !$0.destructive }) {
            return allow
        }
        return request.options.first
    }

    private func clearApprovalStates(
        in messages: inout [String: HarkMsgState],
        matching approval: MuseApprovalRequest?
    ) {
        for id in Array(messages.keys) {
            guard var message = messages[id] else { continue }
            if let approval,
               message.pendingApproval?.approvalID == approval.approvalID {
                message.pendingApproval = nil
            }
            if Self.approvalStatuses.contains(message.jobStatus.lowercased()) {
                message.jobStatus = ""
                message.error = nil
            }
            messages[id] = message
        }
    }

    // MARK: - 读取帧与审批

    private struct HarkMsgState {
        var id: String
        var role: String
        var content: String
        var isStreaming: Bool
        var jobStatus: String
        var error: String?
        var artifacts: [[String: Any]]
        var attachments: [[String: Any]]
        var pendingApproval: MuseApprovalRequest?
    }

    private func frameObject(_ frame: Any) -> [String: Any]? {
        if let object = frame as? [String: Any] { return object }
        if let text = frame as? String,
           let parsed = HarkJSON.object(from: Data(text.utf8)) {
            return parsed as? [String: Any]
        }
        return nil
    }

    private func trackLatestAssistant(in frame: Any, latestAssistantID: inout String?) {
        guard let parsed = frameObject(frame) else { return }
        let kind = HarkJSON.string(parsed["type"])?.lowercased() ?? ""
        if kind == "snapshot" {
            let data = (parsed["data"] as? [String: Any]) ?? parsed
            if let items = data["messages"] as? [Any] {
                for item in items.reversed() {
                    guard let message = item as? [String: Any],
                          (message["role"] as? String)?.lowercased() == "assistant",
                          let id = HarkJSON.string(message["id"]) else { continue }
                    latestAssistantID = id
                    break
                }
            }
        } else if kind == "patches" {
            let patches = (parsed["data"] as? [Any])
                ?? (parsed["patches"] as? [Any])
                ?? []
            for raw in patches {
                guard let patch = raw as? [String: Any],
                      let message = (patch["value"] ?? patch["message"]) as? [String: Any],
                      (message["role"] as? String)?.lowercased() == "assistant" else {
                    continue
                }
                if let id = HarkJSON.string(patch["id"])
                    ?? HarkJSON.string(patch["messageId"])
                    ?? HarkJSON.string(message["id"]) {
                    latestAssistantID = id
                }
            }
        }
    }

    private func applyFrame(
        _ frame: Any,
        cid: String,
        ignoredApprovalIDs: Set<String>,
        messages: inout [String: HarkMsgState]
    ) {
        guard let parsed = frameObject(frame) else { return }
        let kind = HarkJSON.string(parsed["type"])?.lowercased() ?? ""
        if kind == "snapshot" {
            let data = (parsed["data"] as? [String: Any]) ?? parsed
            if let items = data["messages"] as? [Any] {
                for item in items {
                    if let message = item as? [String: Any] {
                        upsertMessage(
                            fallbackID: nil,
                            value: message,
                            cid: cid,
                            ignoredApprovalIDs: ignoredApprovalIDs,
                            messages: &messages
                        )
                    }
                }
            } else if let object = data["messages"] as? [String: Any] {
                for (id, item) in object {
                    if let message = item as? [String: Any] {
                        upsertMessage(
                            fallbackID: id,
                            value: message,
                            cid: cid,
                            ignoredApprovalIDs: ignoredApprovalIDs,
                            messages: &messages
                        )
                    }
                }
            }
            for extraKey in ["windows", "asks"] {
                guard let extra = data[extraKey] else { continue }
                if let request = extractPendingApproval(
                    extra,
                    cid: cid,
                    ignoredApprovalIDs: ignoredApprovalIDs,
                    parentDispatchID: nil
                ) {
                    upsertApprovalState(request, messages: &messages)
                }
            }
        } else if kind == "patches" {
            let patches = (parsed["data"] as? [Any])
                ?? (parsed["patches"] as? [Any])
                ?? []
            for raw in patches {
                guard let patch = raw as? [String: Any] else { continue }
                let op = HarkJSON.string(patch["op"])?.lowercased() ?? ""
                switch op {
                case "entry_add", "message_add":
                    applyAddPatch(
                        patch,
                        cid: cid,
                        ignoredApprovalIDs: ignoredApprovalIDs,
                        messages: &messages
                    )
                case "message_update":
                    applyUpdatePatch(
                        patch,
                        cid: cid,
                        ignoredApprovalIDs: ignoredApprovalIDs,
                        messages: &messages
                    )
                case "panel_add", "panel_update", "tool_use_add", "tool_use_update":
                    applyPanelPatch(
                        patch,
                        cid: cid,
                        ignoredApprovalIDs: ignoredApprovalIDs,
                        messages: &messages
                    )
                default:
                    break
                }
            }
        }
    }

    private func applyAddPatch(
        _ patch: [String: Any],
        cid: String,
        ignoredApprovalIDs: Set<String>,
        messages: inout [String: HarkMsgState]
    ) {
        if let request = extractPendingApproval(
            patch,
            cid: cid,
            ignoredApprovalIDs: ignoredApprovalIDs,
            parentDispatchID: nil
        ) {
            upsertApprovalState(request, messages: &messages)
        }
        let entry = HarkJSON.string(patch["entry"]) ?? "message"
        if entry != "message" {
            let low = entry.lowercased()
            let approvalLike = ["approval", "permission", "confirm", "consent", "authorize"]
                .contains { low.contains($0) }
            let hasPending = messages.values.contains { $0.pendingApproval != nil }
            if approvalLike && !hasPending {
                let id = HarkJSON.string(patch["id"])
                    ?? HarkJSON.string(patch["entryId"])
                    ?? "hark-approval-prompt"
                messages[id] = HarkMsgState(
                    id: id,
                    role: "assistant",
                    content: "",
                    isStreaming: false,
                    jobStatus: "requires_approval",
                    error: "Hark 当前操作需要授权或交互确认，请切回「网页端」处理",
                    artifacts: [],
                    attachments: [],
                    pendingApproval: nil
                )
            }
            return
        }
        let fallbackID = HarkJSON.string(patch["id"]) ?? HarkJSON.string(patch["messageId"])
        if let raw = patch["value"] ?? patch["message"],
           let message = raw as? [String: Any] {
            upsertMessage(
                fallbackID: fallbackID,
                value: message,
                cid: cid,
                ignoredApprovalIDs: ignoredApprovalIDs,
                messages: &messages
            )
        }
    }

    private func applyUpdatePatch(
        _ patch: [String: Any],
        cid: String,
        ignoredApprovalIDs: Set<String>,
        messages: inout [String: HarkMsgState]
    ) {
        let id = HarkJSON.string(patch["id"]) ?? HarkJSON.string(patch["messageId"]) ?? ""
        let fields = (patch["fields"] as? [String: Any]) ?? patch
        let extractedApproval = extractPendingApproval(
            fields,
            cid: cid,
            ignoredApprovalIDs: ignoredApprovalIDs,
            parentDispatchID: nil
        )
        if var existing = messages[id] {
            if let content = (fields["content"] as? String)
                ?? (fields["text"] as? String)
                ?? (fields["message"] as? String) {
                existing.content = content
            }
            if let delta = fields["delta"] as? String {
                existing.content.append(delta)
            }
            if let isStreaming = fields["isStreaming"] as? Bool {
                existing.isStreaming = isStreaming
            }
            if let jobStatus = fields["jobStatus"] as? String {
                existing.jobStatus = jobStatus
            }
            if let error = fields["error"] as? String {
                existing.error = error
            }
            if let artifacts = fields["artifacts"] as? [Any] {
                existing.artifacts = artifacts.compactMap { $0 as? [String: Any] }
            }
            if let attachments = fields["attachments"] as? [Any] {
                existing.attachments = attachments.compactMap { $0 as? [String: Any] }
            }
            if let extractedApproval {
                existing.pendingApproval = extractedApproval
            }
            messages[id] = existing
        } else if let extractedApproval {
            upsertApprovalState(extractedApproval, messages: &messages)
        }
    }

    private func applyPanelPatch(
        _ patch: [String: Any],
        cid: String,
        ignoredApprovalIDs: Set<String>,
        messages: inout [String: HarkMsgState]
    ) {
        if let request = extractPendingApproval(
            patch,
            cid: cid,
            ignoredApprovalIDs: ignoredApprovalIDs,
            parentDispatchID: nil
        ) {
            upsertApprovalState(request, messages: &messages)
            return
        }
        let fields = patch["fields"] as? [String: Any] ?? [:]
        let status = (HarkJSON.string(fields["status"]) ?? HarkJSON.string(patch["status"]))?
            .lowercased() ?? ""
        let resolution = fields["userInputResolution"] ?? patch["userInputResolution"]
        let hasResolution = resolution != nil && !(resolution is NSNull)
        guard hasResolution || ["resolved", "approved", "denied", "cancelled", "completed"].contains(status) else {
            return
        }
        let dispatchID = HarkJSON.string(patch["dispatchId"])
            ?? HarkJSON.string(fields["dispatchId"])
        let requestID = HarkJSON.string(patch["requestId"])
            ?? HarkJSON.string(fields["requestId"])
        messages = messages.filter { _, message in
            guard let pending = message.pendingApproval else { return true }
            let matchesRequest = requestID.map { pending.approvalID == $0 } ?? false
            let matchesDispatch = dispatchID.map { pending.dispatchID == $0 } ?? false
            return !(matchesRequest || matchesDispatch)
        }
    }

    private func upsertMessage(
        fallbackID: String?,
        value: [String: Any],
        cid: String,
        ignoredApprovalIDs: Set<String>,
        messages: inout [String: HarkMsgState]
    ) {
        guard let id = HarkJSON.string(value["id"]) ?? fallbackID else { return }
        let role = (value["role"] as? String) ?? ""
        let content = (value["content"] as? String)
            ?? (value["text"] as? String)
            ?? (value["message"] as? String)
            ?? ""
        let isStreaming = value["isStreaming"] as? Bool ?? false
        let jobStatus = (value["jobStatus"] as? String) ?? ""
        let error = value["error"] as? String
        let pendingApproval = extractPendingApproval(
            value,
            cid: cid,
            ignoredApprovalIDs: ignoredApprovalIDs,
            parentDispatchID: nil
        )
        messages[id] = HarkMsgState(
            id: id,
            role: role,
            content: content,
            isStreaming: isStreaming,
            jobStatus: jobStatus,
            error: error,
            artifacts: HarkJSON.objectArray(value["artifacts"]),
            attachments: HarkJSON.objectArray(value["attachments"]),
            pendingApproval: pendingApproval
        )
    }

    private func upsertApprovalState(
        _ request: MuseApprovalRequest,
        messages: inout [String: HarkMsgState]
    ) {
        let id = "hark-approval-\(request.approvalID)"
        messages[id] = HarkMsgState(
            id: id,
            role: "assistant",
            content: "",
            isStreaming: false,
            jobStatus: "requires_approval",
            error: nil,
            artifacts: [],
            attachments: [],
            pendingApproval: request
        )
    }

    private func extractPendingApproval(
        _ value: Any,
        cid: String,
        ignoredApprovalIDs: Set<String>,
        parentDispatchID: String?
    ) -> MuseApprovalRequest? {
        extractPendingApprovalInner(
            value,
            cid: cid,
            ignoredApprovalIDs: ignoredApprovalIDs,
            parentDispatchID: parentDispatchID,
            depth: 0
        )
    }

    private func extractPendingApprovalInner(
        _ value: Any,
        cid: String,
        ignoredApprovalIDs: Set<String>,
        parentDispatchID: String?,
        depth: Int
    ) -> MuseApprovalRequest? {
        guard depth <= 8 else { return nil }
        if let dictionary = value as? [String: Any] {
            let ownDispatch = HarkJSON.string(dictionary["dispatchId"])
                ?? HarkJSON.string(dictionary["dispatch_id"])
                ?? parentDispatchID
            let status = (dictionary["status"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            let terminal = ["completed", "cancelled", "failed", "resolved", "approved", "denied"]
                .contains(status)
            let resolution = dictionary["userInputResolution"]
            let hasResolution = resolution != nil && !(resolution is NSNull)

            if !terminal && !hasResolution,
               let requestObject = dictionary["userInputRequest"] as? [String: Any] {
                let requestID = HarkJSON.string(requestObject["requestId"])
                    ?? HarkJSON.string(requestObject["id"])
                    ?? ""
                if !requestID.isEmpty && !ignoredApprovalIDs.contains(requestID) {
                    let dispatchID = ownDispatch
                        ?? HarkJSON.string(requestObject["dispatchId"])
                    let displayHint = HarkJSON.string(requestObject["displayHint"])
                    let summary = HarkJSON.string(requestObject["prompt"])
                        ?? HarkJSON.string(requestObject["title"])
                        ?? HarkJSON.string(requestObject["description"])
                        ?? "Hark 请求授权确认"

                    var options: [MuseApprovalOption] = []
                    if let choices = requestObject["choices"] as? [Any] {
                        for choice in choices {
                            if let text = HarkJSON.string(choice) {
                                options.append(
                                    MuseApprovalOption(
                                        label: text,
                                        decision: text,
                                        destructive: false
                                    )
                                )
                            }
                        }
                    } else if let cardFill = requestObject["cardFill"] as? [String: Any],
                              let candidates = cardFill["candidates"] as? [Any],
                              let first = candidates.first as? [String: Any],
                              let secretID = HarkJSON.string(first["secretId"]) {
                        if let decision = HarkJSON.string(
                            from: ["approved": true, "secretId": secretID] as [String: Any]
                        ) {
                            options.append(
                                MuseApprovalOption(
                                    label: "允许填充",
                                    decision: decision,
                                    destructive: false
                                )
                            )
                        }
                        if let decision = HarkJSON.string(from: ["approved": false] as [String: Any]) {
                            options.append(
                                MuseApprovalOption(
                                    label: "拒绝",
                                    decision: decision,
                                    destructive: true
                                )
                            )
                        }
                    }
                    if options.isEmpty {
                        options = [
                            MuseApprovalOption(
                                label: "允许",
                                decision: "approve",
                                destructive: false
                            ),
                            MuseApprovalOption(
                                label: "拒绝",
                                decision: "deny",
                                destructive: true
                            )
                        ]
                    }
                    return MuseApprovalRequest(
                        approvalID: requestID,
                        summary: summary,
                        displayHint: displayHint,
                        allowAlwaysScope: nil,
                        messageRevision: nil,
                        options: options,
                        provider: .hark,
                        conversationID: cid.isEmpty ? nil : cid,
                        dispatchID: dispatchID
                    )
                }
            }

            for child in dictionary.values {
                if let found = extractPendingApprovalInner(
                    child,
                    cid: cid,
                    ignoredApprovalIDs: ignoredApprovalIDs,
                    parentDispatchID: ownDispatch,
                    depth: depth + 1
                ) {
                    return found
                }
            }
            return nil
        }
        if let array = value as? [Any] {
            for child in array {
                if let found = extractPendingApprovalInner(
                    child,
                    cid: cid,
                    ignoredApprovalIDs: ignoredApprovalIDs,
                    parentDispatchID: parentDispatchID,
                    depth: depth + 1
                ) {
                    return found
                }
            }
        }
        return nil
    }

    // MARK: - 回复里的图片与文件

    private func resolveMediaItems(
        _ items: [[String: Any]],
        cookieHeader: String
    ) async -> [MuseChatMediaItem] {
        guard !items.isEmpty else { return [] }

        var presignKeys: [String] = []
        for item in items {
            let hasDirect = HarkJSON.string(item["downloadUrl"]) != nil
                || HarkJSON.string(item["url"]) != nil
            if !hasDirect, let key = harkKey(item) {
                presignKeys.append(key)
            }
        }
        let presigned = await presignImageKeys(presignKeys, cookieHeader: cookieHeader)

        var media: [MuseChatMediaItem] = []
        var seen: Set<String> = []
        for item in items {
            if media.count >= MuseMediaLimits.maxCount { break }
            let s3Key = harkKey(item)
            let directURL = HarkJSON.string(item["downloadUrl"])
                ?? HarkJSON.string(item["url"])
            let previewURL = HarkJSON.string(item["previewUrl"])
                ?? HarkJSON.string(item["preview_url"])
            let rawURL = directURL
                ?? s3Key.flatMap { presigned[$0] }
                ?? previewURL.flatMap { url in
                    url.hasPrefix("https://") || url.hasPrefix("http://") || url.hasPrefix("data:")
                        ? url : nil
                }
            guard let rawURL else { continue }
            let fullURL: String
            if rawURL.hasPrefix("https://") || rawURL.hasPrefix("http://") || rawURL.hasPrefix("data:") {
                fullURL = rawURL
            } else if rawURL.hasPrefix("/") {
                fullURL = "https://app.hark.com" + rawURL
            } else {
                fullURL = "https://app.hark.com/" + rawURL
            }
            let dedupID = s3Key.map { "s3:\($0)" } ?? "url:\(fullURL)"
            guard seen.insert(dedupID).inserted else { continue }

            var mime = HarkJSON.string(item["mediaType"])
                ?? HarkJSON.string(item["mimeType"])
                ?? HarkJSON.string(item["contentType"])
                ?? HarkJSON.string(item["mime_type"])
            let name = HarkJSON.string(item["name"])
                ?? HarkJSON.string(item["filename"])
                ?? HarkJSON.string(item["path"])
                ?? s3Key?.split(separator: "/").last.map(String.init)
            var kind = MuseMediaCollector.classifyKind(
                path: name ?? s3Key ?? fullURL,
                mime: mime,
                name: name
            )
            if kind == .file && s3Key != nil {
                let hasNonImageMime = mime.map { !$0.lowercased().hasPrefix("image/") } ?? false
                let hint = (name ?? s3Key ?? "").lowercased()
                let hasKnownNonImageExtension = Self.knownNonImageExtensions
                    .contains { hint.hasSuffix($0) }
                if !hasNonImageMime && !hasKnownNonImageExtension {
                    kind = .image
                }
            }

            let maxBytes = kind == .image
                ? MuseMediaLimits.imageFetchMax
                : MuseMediaLimits.fileFetchMax
            var localURL: URL?
            var remoteURL: URL?
            if fullURL.hasPrefix("data:") {
                if let decoded = MuseMediaCollector.decodeDataURL(fullURL, maxBytes: maxBytes) {
                    let finalMime = mime
                        ?? decoded.mime
                        ?? MuseMediaCollector.detectMimeFromMagic(decoded.data)
                        ?? (kind == .image ? "image/png" : "application/octet-stream")
                    mime = finalMime
                    let finalName = name
                        ?? MuseMediaCollector.defaultFilename(kind: kind, mime: finalMime)
                    localURL = MuseMediaFileStore.writeTemporary(
                        data: decoded.data,
                        filename: finalName,
                        mimeType: finalMime
                    )
                }
            } else if let data = await HarkHTTP.fetchMedia(
                profileID: profileID,
                urlString: fullURL,
                cookieHeader: cookieHeader,
                maxBytes: maxBytes
            ) {
                let finalMime = mime
                    ?? MuseMediaCollector.detectMimeFromMagic(data)
                    ?? MuseMediaCollector.inferMimeFromExtension(fullURL)
                    ?? (kind == .image ? "image/png" : "application/octet-stream")
                mime = finalMime
                let finalName = name
                    ?? MuseMediaCollector.defaultFilename(kind: kind, mime: finalMime)
                localURL = MuseMediaFileStore.writeTemporary(
                    data: data,
                    filename: finalName,
                    mimeType: finalMime
                )
            }
            if localURL == nil, !fullURL.hasPrefix("data:") {
                remoteURL = URL(string: fullURL)
            }
            let filename = name
                ?? MuseMediaCollector.basename(fullURL)
                ?? MuseMediaCollector.defaultFilename(kind: kind, mime: mime)
            let sizeBytes = localURL.flatMap { MuseMediaFileStore.size(of: $0) }
            media.append(
                MuseChatMediaItem(
                    id: dedupID,
                    kind: kind,
                    filename: filename,
                    mimeType: mime,
                    sizeBytes: sizeBytes,
                    localURL: localURL,
                    remoteURL: remoteURL,
                    direction: .incoming,
                    state: .received
                )
            )
        }
        return media
    }

    private func harkKey(_ item: [String: Any]) -> String? {
        HarkJSON.string(item["s3Key"]) ?? HarkJSON.string(item["s3_key"])
    }

    private func presignImageKeys(
        _ keys: [String],
        cookieHeader: String
    ) async -> [String: String] {
        var unique: [String] = []
        var seen: Set<String> = []
        for key in keys {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                unique.append(trimmed)
            }
        }
        guard !unique.isEmpty else { return [:] }
        do {
            let (data, http) = try await HarkHTTP.send(
                profileID: profileID,
                method: "POST",
                path: "/images/presign",
                jsonBody: ["keys": unique],
                cookieHeader: cookieHeader,
                timeout: 20
            )
            guard (200..<300).contains(http.statusCode),
                  let object = HarkJSON.object(from: data) as? [String: Any],
                  let urls = object["urls"] as? [String: Any] else {
                return [:]
            }
            var resolved: [String: String] = [:]
            for (key, value) in urls {
                if let url = HarkJSON.string(value) {
                    resolved[key] = url
                }
            }
            return resolved
        } catch {
            return [:]
        }
    }

    private static func pathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }
}

extension HarkChatClient {
    /// 定时刷新时：只读一次主会话里最新的一条助手回复；不改任何消息、审批或账号资料。
    func fetchLatestAssistantReply() async -> DirectReplyOutcome {
        if cancelled || Task.isCancelled { return .unavailable("已停止") }
        let cookieHeader = await HarkHTTP.cookieHeader(for: profileID)
        guard !cookieHeader.isEmpty else {
            return .needsAuth("缺少 Hark 登录 Cookie")
        }
        let cid: String
        do {
            cid = try await fetchMainConversation(cookieHeader: cookieHeader)
        } catch let error as HarkChatError {
            switch error {
            case .needsAuth(let message):
                return .needsAuth(message)
            case .unavailable(let message):
                return .unavailable(message)
            }
        } catch {
            return .unavailable("Hark 读取最新回复失败：\(error.localizedDescription)")
        }
        if cancelled || Task.isCancelled { return .unavailable("已停止") }

        var messages: [String: HarkMsgState] = [:]
        switch await fetchPollFrames(
            cid: cid,
            manager: Self.newIdentifier(),
            cookieHeader: cookieHeader
        ) {
        case .frames(let frames):
            for frame in frames {
                applyFrame(frame, cid: cid, ignoredApprovalIDs: [], messages: &messages)
            }
        case .needsAuth:
            return .needsAuth("Hark 登录已过期")
        case .failed:
            return .unavailable("Hark 同步失败")
        }
        let assistant = messages.values.filter { message in
            message.role.lowercased() == "assistant"
                && !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let best = bestPayload(in: Array(assistant)) {
            return .success(best.content)
        }
        return .success("")
    }
}
