import SwiftUI

/// 内置大脑：用用户自己的 API 直接对话，回复可以一键存进笔记本。
struct BrainView: View {
    @StateObject private var client = BrainClient()
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ""
    @State private var savedNotice: String?
    /// 把笔记本里最近几条笔记当作背景一起发过去。
    @State private var usesNotebook = false
    @FocusState private var isDraftFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !BrainClient.hasKey {
                    keyNotice
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(client.messages) { message in
                                bubble(message)
                                    .id(message.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("brain-bottom")
                        }
                        .padding(16)
                    }
                    .onChange(of: client.messages.last?.text) { _, _ in
                        proxy.scrollTo("brain-bottom", anchor: .bottom)
                    }
                    .onChange(of: client.messages.count) { _, _ in
                        proxy.scrollTo("brain-bottom", anchor: .bottom)
                    }
                }

                if let error = client.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                }

                if let savedNotice {
                    Text(savedNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                }

                HStack(spacing: 8) {
                    TextField("问点什么", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.plain)
                        .focused($isDraftFocused)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))

                    if client.isSending {
                        Button {
                            client.stop()
                        } label: {
                            Image(systemName: "stop.circle.fill")
                                .font(.title2)
                        }
                        .accessibilityLabel("停止")
                    } else {
                        Button {
                            send()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                        }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || !BrainClient.hasKey)
                        .accessibilityLabel("发送")
                    }
                }
                .padding(12)
            }
            .navigationTitle("内置大脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle(isOn: $usesNotebook) {
                            Label("把笔记本当作背景", systemImage: "book.closed")
                        }
                        Button {
                            saveLastReply()
                        } label: {
                            Label("把最后一条回复存进笔记本", systemImage: "book.closed")
                        }
                        .disabled(client.messages.last?.role != .assistant)
                        Button(role: .destructive) {
                            client.clear()
                            savedNotice = nil
                        } label: {
                            Label("清空对话", systemImage: "trash")
                        }
                        .disabled(client.messages.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多")
                }
            }
            .sheet(isPresented: $showsSettings) {
                BrainSettingsView()
            }
        }
    }

    @State private var showsSettings = false

    private var keyNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("还没有连接接口", systemImage: "key.slash")
                .font(.subheadline.weight(.semibold))
            Text("内置大脑用的是你自己的 API key，直接连你填的接口，不经过本 App 的服务器。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                showsSettings = true
            } label: {
                Label("填写接口信息", systemImage: "gearshape")
                    .font(.footnote.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func bubble(_ message: BrainClient.Message) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message.role == .user ? "我" : "内置大脑")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(message.text.isEmpty ? "…" : message.text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    message.role == .user ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 12)
                )
        }
    }

    private func send() {
        let text = draft
        draft = ""
        savedNotice = nil
        client.send(text, systemPrompt: usesNotebook ? notebookContext() : nil)
    }

    /// 笔记本里最近的几条笔记，缩成一段背景；太长时只取前几条，避免把请求撑爆。
    private func notebookContext() -> String? {
        let notes = NotebookStore.shared.sorted.prefix(8)
        guard !notes.isEmpty else { return nil }
        let body = notes
            .map { "### \($0.displayTitle)\n\($0.body.prefix(600))" }
            .joined(separator: "\n\n")
        return """
        下面是用户笔记本里的部分笔记，回答时可以参考，但不要逐条复述：
        \(body)
        """
    }

    private func saveLastReply() {
        guard let reply = client.messages.last(where: { $0.role == .assistant }), !reply.text.isEmpty else {
            return
        }
        let question = client.messages.last(where: { $0.role == .user })?.text ?? "内置大脑"
        let note = NotebookNote(
            title: String(question.prefix(40)),
            body: reply.text,
            tags: ["内置大脑"]
        )
        NotebookStore.shared.insert(note)
        savedNotice = "已存进笔记本"
    }
}

/// 接口地址、模型和 key；key 只进钥匙串，不出现在任何文件里。
struct BrainSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var baseURL = BrainClient.baseURL
    @State private var model = BrainClient.model
    @State private var key = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("接口地址", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("模型名", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("接口")
                } footer: {
                    Text("只要兼容 OpenAI 的 /chat/completions 就能用，例如 https://api.openai.com/v1、https://api.deepseek.com/v1、https://api.moonshot.cn/v1。")
                }

                Section {
                    SecureField(BrainClient.hasKey ? "已保存，填写可替换" : "API key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if BrainClient.hasKey {
                        Button(role: .destructive) {
                            BrainClient.apiKey = nil
                            key = ""
                            message = "已删除保存的 key"
                        } label: {
                            Label("删除保存的 key", systemImage: "key.slash")
                        }
                    }
                } header: {
                    Text("API key")
                } footer: {
                    Text("key 只保存在这台手机的钥匙串里，不会写进备份，也不会跟云同步。")
                }

                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("内置大脑设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
            .onAppear {
                baseURL = BrainClient.baseURL
                model = BrainClient.model
            }
        }
    }

    private func save() {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedURL.lowercased().hasPrefix("https://") || trimmedURL.lowercased().hasPrefix("http://") else {
            message = "接口地址需要以 https:// 开头。"
            return
        }
        BrainClient.baseURL = trimmedURL
        BrainClient.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            BrainClient.apiKey = trimmedKey
        }
        dismiss()
    }
}
