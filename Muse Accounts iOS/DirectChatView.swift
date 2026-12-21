import SwiftUI

enum DirectChatRole: Equatable {
    case user
    case assistant
}

enum DirectChatStatus: Equatable {
    case sending
    case streaming
    case waitingApproval
    case done
    case stopped
    case failed
}

enum DirectChatApprovalState: Equatable {
    case waiting
    case submitting(MuseApprovalDecision)
    case autoApproved(MuseApprovalDecision, round: Int)
    case resolved(MuseApprovalDecision)
    case cancelled
}

struct DirectChatApproval: Identifiable, Equatable {
    let approvalID: String
    let summary: String
    let displayHint: String?
    let allowAlwaysScope: String?
    let messageRevision: Int?
    var state: DirectChatApprovalState

    var id: String { approvalID }

    init(request: MuseApprovalRequest, state: DirectChatApprovalState) {
        self.approvalID = request.approvalID
        self.summary = request.summary
        self.displayHint = request.displayHint
        self.allowAlwaysScope = request.allowAlwaysScope
        self.messageRevision = request.messageRevision
        self.state = state
    }

    /// 始终允许 / 始终拒绝时写回的范围，换成看得懂的文字。
    var scopeText: String? {
        guard let scope = allowAlwaysScope?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !scope.isEmpty else { return nil }
        switch scope.lowercased() {
        case "entity":
            return "这个来源"
        case "destination_domain":
            return "这个网站"
        case "conversation", "session":
            return "这次对话"
        default:
            return scope
        }
    }
}

/// 每个账号自己的自动批准开关与最大次数，只保存在这台手机上。
@MainActor
final class DirectAutoApproveSettings: ObservableObject {
    static let shared = DirectAutoApproveSettings()
    static let roundOptions = [1, 3, 5, 10, 20]
    static let defaultRounds = 5

    @Published private var enabledByProfile: [UUID: Bool] = [:]
    @Published private var roundsByProfile: [UUID: Int] = [:]

    private func enabledKey(_ profileID: UUID) -> String {
        "muse-accounts:ios:direct-auto-approve:v1:\(profileID.uuidString)"
    }

    private func roundsKey(_ profileID: UUID) -> String {
        "muse-accounts:ios:direct-auto-approve-max:v1:\(profileID.uuidString)"
    }

    func isEnabled(for profileID: UUID) -> Bool {
        if let value = enabledByProfile[profileID] { return value }
        return UserDefaults.standard.bool(forKey: enabledKey(profileID))
    }

    func setEnabled(_ value: Bool, for profileID: UUID) {
        enabledByProfile[profileID] = value
        UserDefaults.standard.set(value, forKey: enabledKey(profileID))
    }

    func maxRounds(for profileID: UUID) -> Int {
        if let value = roundsByProfile[profileID] { return value }
        let stored = UserDefaults.standard.integer(forKey: roundsKey(profileID))
        guard stored > 0 else { return Self.defaultRounds }
        if Self.roundOptions.contains(stored) { return stored }
        return Self.roundOptions.min(by: { abs($0 - stored) < abs($1 - stored) })
            ?? Self.defaultRounds
    }

    func setMaxRounds(_ value: Int, for profileID: UUID) {
        let resolved = Self.roundOptions.min(by: { abs($0 - value) < abs($1 - value) })
            ?? Self.defaultRounds
        roundsByProfile[profileID] = resolved
        UserDefaults.standard.set(resolved, forKey: roundsKey(profileID))
    }

    func policy(for profileID: UUID) -> MuseAutoApprovePolicy {
        MuseAutoApprovePolicy(
            enabled: isEnabled(for: profileID),
            maxRounds: maxRounds(for: profileID)
        )
    }
}

struct DirectChatMessage: Identifiable, Equatable {
    let id: UUID
    let role: DirectChatRole
    var text: String
    var status: DirectChatStatus
    var errorMessage: String?
    var approvals: [DirectChatApproval]

    init(
        id: UUID = UUID(),
        role: DirectChatRole,
        text: String,
        status: DirectChatStatus,
        errorMessage: String? = nil,
        approvals: [DirectChatApproval] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.status = status
        self.errorMessage = errorMessage
        self.approvals = approvals
    }
}

/// 一个账号的直连会话：只发文字、收藏流式回复、停止和失败重试；
/// 协议用不上时自动退回这个账号原来的网页会话。
@MainActor
final class DirectChatSession: ObservableObject {
    let profileID: UUID
    private let store: ProfileStore

    @Published private(set) var messages: [DirectChatMessage] = []
    @Published private(set) var isSending = false

    private var sendTask: Task<Void, Never>?
    private var activeClient: MuseChatClient?
    private var fallbackHandler: (() -> Void)?
    private var fallbackFired = false
    private var pendingApproval: MuseApprovalRequest?
    private var pendingApprovalMessageID: UUID?

    init(profileID: UUID, store: ProfileStore) {
        self.profileID = profileID
        self.store = store
    }

    func setFallbackHandler(_ handler: (() -> Void)?) {
        fallbackHandler = handler
    }

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }

        let assistantID = UUID()
        messages.append(DirectChatMessage(role: .user, text: trimmed, status: .done))
        messages.append(DirectChatMessage(id: assistantID, role: .assistant, text: "", status: .sending))
        startSend(prompt: trimmed, assistantID: assistantID)
    }

    func retry(_ messageID: UUID) {
        guard !isSending,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].role == .assistant,
              let prompt = messages[..<index].last(where: { $0.role == .user })?.text else {
            return
        }
        messages[index].text = ""
        messages[index].status = .sending
        messages[index].errorMessage = nil
        messages[index].approvals = []
        pendingApproval = nil
        pendingApprovalMessageID = nil
        startSend(prompt: prompt, assistantID: messageID)
    }

    func stop() {
        guard isSending else { return }
        if let messageID = pendingApprovalMessageID, let request = pendingApproval {
            setApprovalState(.cancelled, request: request, assistantID: messageID)
            pendingApproval = nil
            pendingApprovalMessageID = nil
            forceUpdateAssistant(messageID, status: .stopped)
            isSending = false
            sendTask?.cancel()
            activeClient?.cancel()
            return
        }
        sendTask?.cancel()
        activeClient?.cancel()
    }

    /// 卡片上点了决定：把结果发回 Muse，然后接着读同一段回复。
    func respondToApproval(messageID: UUID, approvalID: String, decision: MuseApprovalDecision) {
        guard isSending,
              let request = pendingApproval,
              request.approvalID == approvalID,
              pendingApprovalMessageID == messageID,
              let message = messages.first(where: { $0.id == messageID }),
              let approval = message.approvals.first(where: { $0.approvalID == approvalID }),
              approval.state == .waiting else {
            return
        }
        let baseText = message.text
        pendingApproval = nil
        pendingApprovalMessageID = nil
        setApprovalState(.submitting(decision), request: request, assistantID: messageID)

        let client = MuseChatClient(profileID: profileID)
        activeClient = client
        let policy = DirectAutoApproveSettings.shared.policy(for: profileID)

        sendTask = Task { @MainActor in
            let outcome = await client.resolveApproval(
                approval: request,
                decision: decision,
                autoApprove: policy,
                onPartial: { [weak self] partial in
                    let merged = Self.mergingContinuation(base: baseText, continuation: partial)
                    self?.updateAssistant(messageID, text: merged, status: .streaming)
                },
                onAutoApproved: { [weak self] autoRequest, autoDecision, round in
                    self?.setApprovalState(
                        .autoApproved(autoDecision, round: round),
                        request: autoRequest,
                        assistantID: messageID
                    )
                }
            )
            self.activeClient = nil
            self.sendTask = nil
            switch outcome {
            case .awaitingApproval(let partial, let nextApproval):
                self.setApprovalState(.resolved(decision), request: request, assistantID: messageID)
                self.handleAwaitingApproval(
                    partial: partial,
                    approval: nextApproval,
                    assistantID: messageID,
                    baseText: baseText
                )
            default:
                if case .stopped = outcome {
                    self.setApprovalState(.cancelled, request: request, assistantID: messageID)
                } else {
                    self.setApprovalState(.resolved(decision), request: request, assistantID: messageID)
                }
                self.isSending = false
                self.finishApproval(outcome, assistantID: messageID, baseText: baseText)
            }
        }
    }

    private func startSend(prompt: String, assistantID: UUID) {
        fallbackFired = false
        isSending = true
        pendingApproval = nil
        pendingApprovalMessageID = nil
        let client = MuseChatClient(profileID: profileID)
        activeClient = client
        let policy = DirectAutoApproveSettings.shared.policy(for: profileID)

        sendTask = Task { @MainActor in
            let outcome = await client.send(
                prompt: prompt,
                autoApprove: policy,
                onPartial: { [weak self] partial in
                    self?.updateAssistant(assistantID, text: partial, status: .streaming)
                },
                onAutoApproved: { [weak self] request, decision, round in
                    self?.setApprovalState(
                        .autoApproved(decision, round: round),
                        request: request,
                        assistantID: assistantID
                    )
                }
            )
            self.activeClient = nil
            self.sendTask = nil
            self.isSending = false
            self.finish(outcome: outcome, assistantID: assistantID)
        }
    }

    private func updateAssistant(
        _ id: UUID,
        text: String? = nil,
        status: DirectChatStatus? = nil,
        errorMessage: String? = nil
    ) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        let currentStatus = messages[index].status
        guard currentStatus == .sending
            || currentStatus == .streaming
            || currentStatus == .waitingApproval else {
            return
        }
        var updated = messages[index]
        if let text { updated.text = text }
        if let status { updated.status = status }
        if let errorMessage { updated.errorMessage = errorMessage }
        messages[index] = updated
    }

    private func setApprovalState(
        _ state: DirectChatApprovalState,
        request: MuseApprovalRequest,
        assistantID: UUID
    ) {
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
        var updated = messages[index]
        if let approvalIndex = updated.approvals.firstIndex(where: {
            $0.approvalID == request.approvalID
        }) {
            updated.approvals[approvalIndex].state = state
        } else {
            updated.approvals.append(DirectChatApproval(request: request, state: state))
        }
        messages[index] = updated
    }

    private func handleAwaitingApproval(
        partial: String,
        approval: MuseApprovalRequest,
        assistantID: UUID,
        baseText: String = ""
    ) {
        pendingApproval = approval
        pendingApprovalMessageID = assistantID
        isSending = true
        let merged = Self.mergingContinuation(base: baseText, continuation: partial)
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
        var updated = messages[index]
        if !merged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.text = merged
        }
        updated.status = .waitingApproval
        updated.errorMessage = nil
        if let approvalIndex = updated.approvals.firstIndex(where: {
            $0.approvalID == approval.approvalID
        }) {
            if updated.approvals[approvalIndex].state != .waiting {
                updated.approvals[approvalIndex].state = .waiting
            }
        } else {
            updated.approvals.append(DirectChatApproval(request: approval, state: .waiting))
        }
        messages[index] = updated
    }

    private func finish(outcome: MuseChatOutcome, assistantID: UUID) {
        switch outcome {
        case .success(let text):
            forceUpdateAssistant(assistantID, text: text, status: .done)
        case .awaitingApproval(let partial, let approval):
            handleAwaitingApproval(
                partial: partial,
                approval: approval,
                assistantID: assistantID
            )
        case .stopped:
            forceUpdateAssistant(assistantID, status: .stopped)
        case .failed(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
        case .needsAuth(let message):
            markNeedsAuthAndFallback(assistantID, message: message)
        case .unavailable(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        }
    }

    private func finishApproval(
        _ outcome: MuseChatOutcome,
        assistantID: UUID,
        baseText: String
    ) {
        switch outcome {
        case .success(let continuation):
            let merged = Self.mergingContinuation(base: baseText, continuation: continuation)
            forceUpdateAssistant(assistantID, text: merged, status: .done)
        case .stopped:
            forceUpdateAssistant(assistantID, status: .stopped)
        case .failed(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        case .needsAuth(let message):
            markNeedsAuthAndFallback(assistantID, message: message)
        case .unavailable(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        case .awaitingApproval:
            break
        }
    }

    private func markNeedsAuthAndFallback(_ assistantID: UUID, message: String) {
        let address = store.profile(with: profileID)?.loginPageAddress
        store.setNeedsReLogin(profileID, true, loginPageAddress: address)
        forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
        triggerFallback()
    }

    private func forceUpdateAssistant(
        _ id: UUID,
        text: String? = nil,
        status: DirectChatStatus,
        errorMessage: String? = nil
    ) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        var updated = messages[index]
        if let text { updated.text = text }
        updated.status = status
        if let errorMessage { updated.errorMessage = errorMessage }
        messages[index] = updated
    }

    private static func mergingContinuation(base: String, continuation: String) -> String {
        guard !continuation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return base
        }
        guard !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return continuation
        }
        if base.hasSuffix("\n") || continuation.hasPrefix("\n") {
            return base + continuation
        }
        return base + "\n\n" + continuation
    }

    private func triggerFallback() {
        guard !fallbackFired else { return }
        fallbackFired = true
        fallbackHandler?()
    }
}

@MainActor
final class MuseDirectChatStore {
    static let shared = MuseDirectChatStore()
    private var sessions: [UUID: DirectChatSession] = [:]

    func session(for profileID: UUID, store: ProfileStore) -> DirectChatSession {
        if let existing = sessions[profileID] {
            return existing
        }
        let session = DirectChatSession(profileID: profileID, store: store)
        sessions[profileID] = session
        return session
    }
}

/// 直连对话页：不打开账号网页，直接通过 Muse 的加密通道收发文字。
struct DirectChatView: View {
    let profileID: UUID
    @ObservedObject var store: ProfileStore
    @ObservedObject var session: DirectChatSession
    let onFallbackToWeb: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var autoApprove = DirectAutoApproveSettings.shared
    @State private var draft = ""
    @FocusState private var isComposerFocused: Bool

    private var profile: MuseProfile? {
        store.profile(with: profileID)
    }

    private var canSend: Bool {
        session.isSending || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if session.messages.isEmpty {
                                emptyState
                            }
                            ForEach(session.messages) { message in
                                messageRow(message)
                                    .id(message.id)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: session.messages) { _, messages in
                        guard let last = messages.last else { return }
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                composer
            }
            .background(AppPageBackdrop())
            .navigationTitle(profile?.name ?? "直连对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    autoApproveMenu
                }
            }
            .onAppear {
                session.setFallbackHandler { onFallbackToWeb() }
            }
            .onDisappear {
                session.setFallbackHandler(nil)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("不用打开网页，直接给这个 Muse 账号发消息。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    @ViewBuilder
    private func messageRow(_ message: DirectChatMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        AppTint.activeColor.opacity(0.28),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if message.status == .sending || message.status == .streaming {
                    Text("正在回复…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if message.status == .waitingApproval && message.approvals.isEmpty {
                    Text("等待批准后继续…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !message.approvals.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(message.approvals) { approval in
                            approvalCard(approval, messageID: message.id)
                        }
                    }
                }
                if message.status == .stopped {
                    Text("已停止")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if message.status == .failed {
                    if let errorMessage = message.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        Haptics.buttonTap()
                        session.retry(message.id)
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(session.isSending)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var autoApproveMenu: some View {
        Menu {
            Toggle("自动批准", isOn: Binding(
                get: { autoApprove.isEnabled(for: profileID) },
                set: { autoApprove.setEnabled($0, for: profileID) }
            ))
            Picker("最多自动批准", selection: Binding(
                get: { autoApprove.maxRounds(for: profileID) },
                set: { autoApprove.setMaxRounds($0, for: profileID) }
            )) {
                ForEach(DirectAutoApproveSettings.roundOptions, id: \.self) { rounds in
                    Text("\(rounds) 次").tag(rounds)
                }
            }
            .disabled(!autoApprove.isEnabled(for: profileID))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: autoApprove.isEnabled(for: profileID)
                    ? "checkmark.shield.fill"
                    : "checkmark.shield")
                Text("自动批准")
            }
        }
        .accessibilityLabel("自动批准设置")
    }

    @ViewBuilder
    private func approvalCard(_ approval: DirectChatApproval, messageID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: approvalIcon(approval.state))
                    .font(.caption.weight(.semibold))
                Text(approvalTitle(approval.state))
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(approvalTint(approval.state))

            Text(approval.summary)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let hint = approval.displayHint, !hint.isEmpty {
                Text("工具：\(hint)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let scope = approval.scopeText {
                Text("始终允许范围：\(scope)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            switch approval.state {
            case .waiting:
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8)
                    ],
                    spacing: 8
                ) {
                    ForEach([
                        MuseApprovalDecision.allowOnce,
                        MuseApprovalDecision.allowAlways,
                        MuseApprovalDecision.deny,
                        MuseApprovalDecision.denyAlways
                    ]) { decision in
                        Button {
                            Haptics.buttonTap()
                            session.respondToApproval(
                                messageID: messageID,
                                approvalID: approval.approvalID,
                                decision: decision
                            )
                        } label: {
                            Text(decision.label)
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(decision.isDestructive ? .red : AppTint.activeColor)
                    }
                }
                Text("等待批准后继续；处理不了时会回到网页会话。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .submitting:
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.7)
                    Text("正在把决定发回 Muse…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            case .autoApproved, .resolved, .cancelled:
                EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(approvalTint(approval.state).opacity(0.22), lineWidth: 1)
        )
    }

    private func approvalTitle(_ state: DirectChatApprovalState) -> String {
        switch state {
        case .waiting:
            return "需要批准"
        case .submitting:
            return "正在提交选择"
        case .autoApproved(let decision, let round):
            return "已自动允许 · \(decision.label)（第 \(round) 次）"
        case .resolved(let decision):
            return decision.resolvedLabel
        case .cancelled:
            return "已停止等待"
        }
    }

    private func approvalIcon(_ state: DirectChatApprovalState) -> String {
        switch state {
        case .waiting, .submitting:
            return "checkmark.shield"
        case .autoApproved:
            return "checkmark.shield.fill"
        case .resolved(let decision):
            return decision.isDestructive ? "xmark.shield.fill" : "checkmark.shield.fill"
        case .cancelled:
            return "shield.slash"
        }
    }

    private func approvalTint(_ state: DirectChatApprovalState) -> Color {
        switch state {
        case .waiting, .submitting:
            return .orange
        case .autoApproved:
            return AppTint.activeColor
        case .resolved(let decision):
            return decision.isDestructive ? .red : AppTint.activeColor
        case .cancelled:
            return Color.secondary
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("发消息…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .focused($isComposerFocused)
                .disabled(session.isSending)
            Button {
                Haptics.buttonTap()
                if session.isSending {
                    session.stop()
                } else {
                    let text = draft
                    draft = ""
                    session.send(text)
                }
            } label: {
                Image(systemName: session.isSending ? "stop.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(canSend ? AppTint.activeColor : Color.secondary)
            }
            .accessibilityLabel(session.isSending ? "停止" : "发送")
            .disabled(!session.isSending && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}
