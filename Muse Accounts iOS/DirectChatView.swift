import SwiftUI

enum DirectChatRole: Equatable {
    case user
    case assistant
}

enum DirectChatStatus: Equatable {
    case sending
    case streaming
    case done
    case stopped
    case failed
}

struct DirectChatMessage: Identifiable, Equatable {
    let id: UUID
    let role: DirectChatRole
    var text: String
    var status: DirectChatStatus
    var errorMessage: String?

    init(
        id: UUID = UUID(),
        role: DirectChatRole,
        text: String,
        status: DirectChatStatus,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.status = status
        self.errorMessage = errorMessage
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
        startSend(prompt: prompt, assistantID: messageID)
    }

    func stop() {
        guard isSending else { return }
        sendTask?.cancel()
        activeClient?.cancel()
    }

    private func startSend(prompt: String, assistantID: UUID) {
        fallbackFired = false
        isSending = true
        let client = MuseChatClient(profileID: profileID)
        activeClient = client

        sendTask = Task { @MainActor in
            let outcome = await client.send(prompt: prompt) { [weak self] partial in
                self?.updateAssistant(assistantID, text: partial, status: .streaming)
            }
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
        guard messages[index].status == .sending || messages[index].status == .streaming else { return }
        var updated = messages[index]
        if let text { updated.text = text }
        if let status { updated.status = status }
        if let errorMessage { updated.errorMessage = errorMessage }
        messages[index] = updated
    }

    private func finish(outcome: MuseChatOutcome, assistantID: UUID) {
        switch outcome {
        case .success(let text):
            forceUpdateAssistant(assistantID, text: text, status: .done)
        case .stopped:
            forceUpdateAssistant(assistantID, status: .stopped)
        case .failed(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
        case .needsAuth(let message):
            let address = store.profile(with: profileID)?.loginPageAddress
            store.setNeedsReLogin(profileID, true, loginPageAddress: address)
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        case .unavailable(let message):
            forceUpdateAssistant(assistantID, status: .failed, errorMessage: message)
            triggerFallback()
        }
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
