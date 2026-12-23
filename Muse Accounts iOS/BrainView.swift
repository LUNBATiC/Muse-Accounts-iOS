import SwiftUI

/// 内置大脑：用用户自己的 API 直接对话，回复可以一键存进笔记本。
struct BrainView: View {
    @StateObject private var client = BrainClient()
    @ObservedObject private var webOperator = WebOperator.shared
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ""
    @State private var savedNotice: String?
    /// 把笔记本里最近几条笔记当作背景一起发过去。
    @State private var usesNotebook = false
    @State private var showsSettings = false
    @FocusState private var isDraftFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                AppPageBackdrop()

                VStack(spacing: 0) {
                    brainHeader

                    if client.messages.isEmpty {
                        emptyState
                    } else {
                        conversation
                    }

                    if let error = client.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 6)
                    }

                    if let savedNotice {
                        Text(savedNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 6)
                    }

                    if client.isSending, !client.statusLine.isEmpty {
                        HStack(spacing: 8) {
                            Text(client.statusLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if webOperator.stepsUsed > 0 {
                                Text("网页操作 \(webOperator.stepsUsed)/\(webOperator.stepLimit) 步")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Button {
                                    Haptics.buttonTap()
                                    client.stopWebOperations()
                                } label: {
                                    Label("急停", systemImage: "hand.raised.fill")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(.orange)
                                .disabled(webOperator.stopRequested)
                                .accessibilityLabel("急停网页操作")
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                    }

                    composer
                }
            }
            .navigationTitle("内置大脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showsSettings = true
                        } label: {
                            Label("更换模型与接口", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Divider()
                        Toggle(isOn: $usesNotebook) {
                            Label("把笔记本当作背景", systemImage: "book.closed")
                        }
                        Button {
                            saveLastReply()
                        } label: {
                            Label("把最后一条回复存进笔记本", systemImage: "square.and.arrow.down")
                        }
                        .disabled(client.messages.last?.role != .assistant)
                        Divider()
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

    // MARK: 顶部模型条

    /// 当前用的模型和接口，点一下就能换。
    private var brainHeader: some View {
        Button {
            showsSettings = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: BrainClient.hasKey ? "brain.head.profile" : "key.slash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTint.activeColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text(BrainClient.model)
                        .font(.system(size: AppDesignTokens.previewSize, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(headerDetail)
                        .font(.system(size: AppDesignTokens.timestampSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(BrainClient.hasKey ? "更换" : "去填写")
                    .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                    .foregroundStyle(AppTint.activeColor)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flatCardBackground()
        }
        .buttonStyle(SoftPressStyle())
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .accessibilityLabel("当前模型 \(BrainClient.model)，点按更换")
    }

    private var headerDetail: String {
        let host = URL(string: BrainClient.baseURL)?.host ?? BrainClient.baseURL
        if BrainClient.hasKey {
            return usesNotebook ? "\(host) · 带笔记本背景" : host
        }
        return "还没有填写 API key，点这里填写"
    }

    // MARK: 对话

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "brain.head.profile")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(AppTint.activeColor)

            Text(BrainClient.hasKey ? "直接问，回复能存进笔记本" : "先填好接口，再开始提问")
                .font(.system(size: AppDesignTokens.bodySize, weight: .semibold))

            Text(BrainClient.hasKey
                ? "用的是你自己的 API key，直接连你填的接口。可以用已连接的 MCP 工具，以及本机的账号、额度、群聊和笔记工具；只读的直接执行，会写入的会先问你。"
                : "内置大脑用的是你自己的 API key，支持任何兼容 OpenAI 的接口。")
                .font(.system(size: AppDesignTokens.captionSize))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if !BrainClient.hasKey {
                Button {
                    showsSettings = true
                } label: {
                    Label("填写接口信息", systemImage: "gearshape")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(AppTint.activeColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(SoftPressStyle())
            } else {
                Button {
                    usesNotebook.toggle()
                } label: {
                    Label(usesNotebook ? "已带笔记本背景" : "带上笔记本当作背景",
                          systemImage: usesNotebook ? "book.closed.fill" : "book.closed")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .foregroundStyle(usesNotebook ? AppTint.activeColor : Color.white.opacity(0.8))
                }
                .buttonStyle(SoftPressStyle())
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .flatCardBackground()
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(client.messages) { message in
                        bubble(message)
                            .id(message.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("brain-bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .onChange(of: client.messages) { _, _ in
                proxy.scrollTo("brain-bottom", anchor: .bottom)
            }
        }
    }

    private func bubble(_ message: BrainClient.Message) -> some View {
        let isUser = message.role == .user
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(isUser ? "我" : BrainClient.model)
                    .font(.system(size: AppDesignTokens.timestampSize, weight: .semibold))
                    .foregroundStyle(isUser ? AppTint.activeColor : Color.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if !message.text.isEmpty || message.steps.isEmpty {
                Text(message.text.isEmpty ? "…" : message.text)
                    .font(.system(size: AppDesignTokens.previewSize))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(isUser
                                ? AnyShapeStyle(AppTint.activeColor.opacity(0.20))
                                : AnyShapeStyle(Color.white.opacity(0.08)))
                    )
            }
            if !message.steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(message.steps) { step in
                        stepRow(step)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
            }
        }
        .padding(.leading, isUser ? 36 : 0)
        .padding(.trailing, isUser ? 0 : 12)
    }

    // MARK: 每一步工具调用

    private func stepRow(_ step: BrainClient.ToolStep) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: stepIcon(step.status))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(stepTint(step.status))
                Text(step.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                if !step.readOnly {
                    Text("写入")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.22)))
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
                Text(stepStatusText(step.status))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !step.detail.isEmpty {
                Text(step.detail)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            if let result = step.result, !result.isEmpty {
                Text(result)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            if step.status == .waitingApproval {
                Text("这会写入本机，点「允许」才会执行。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                HStack(spacing: 8) {
                    Button {
                        Haptics.buttonTap()
                        client.respondToPendingStep(approved: true)
                    } label: {
                        Label("允许", systemImage: "checkmark")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTint.activeColor)
                    Button {
                        Haptics.buttonTap()
                        client.respondToPendingStep(approved: false)
                    } label: {
                        Label("拒绝", systemImage: "xmark")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }

    private func stepStatusText(_ status: BrainClient.ToolStep.Status) -> String {
        switch status {
        case .running:
            return "进行中"
        case .waitingApproval:
            return "等你确认"
        case .done:
            return "已完成"
        case .declined:
            return "已拒绝"
        case .stopped:
            return "已停止"
        case .failed:
            return "失败"
        }
    }

    private func stepIcon(_ status: BrainClient.ToolStep.Status) -> String {
        switch status {
        case .running:
            return "gearshape"
        case .waitingApproval:
            return "hand.raised"
        case .done:
            return "checkmark.circle"
        case .declined:
            return "xmark.circle"
        case .stopped:
            return "stop.circle"
        case .failed:
            return "exclamationmark.triangle"
        }
    }

    private func stepTint(_ status: BrainClient.ToolStep.Status) -> Color {
        switch status {
        case .running:
            return AppTint.activeColor
        case .waitingApproval:
            return .orange
        case .done:
            return .green
        case .declined:
            return Color.secondary
        case .stopped:
            return Color.secondary
        case .failed:
            return .red
        }
    }

    // MARK: 输入

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("问点什么", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .focused($isDraftFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            if client.isSending {
                Button {
                    client.stop()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.secondary)
                }
                .accessibilityLabel("停止")
            } else {
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(canSend ? AppTint.activeColor : Color.secondary.opacity(0.6))
                }
                .disabled(!canSend)
                .accessibilityLabel("发送")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .flatCardBackground(cornerRadius: 26)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var canSend: Bool {
        BrainClient.hasKey && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: 动作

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
    @State private var webStepLimit = WebOperator.defaultStepLimit

    /// 常见接口填一下就换好，不用手打地址和模型名。
    private var presets: [(title: String, url: String, model: String)] {
        [
            ("OpenAI", "https://api.openai.com/v1", "gpt-4o-mini"),
            ("DeepSeek", "https://api.deepseek.com/v1", "deepseek-chat"),
            ("Moonshot", "https://api.moonshot.cn/v1", "moonshot-v1-8k"),
            ("OpenRouter", "https://openrouter.ai/api/v1", "openai/gpt-4o-mini"),
            (
                "TokenRouter 免费 DeepSeek",
                "https://api.tokenrouter.com/v1",
                "deepseek/deepseek-v4.1-flash-1214-free"
            ),
            (
                "TokenRouter 免费 GLM",
                "https://api.tokenrouter.com/v1",
                "z-ai/glm-5.3-flash-free"
            ),
            ("本机 Ollama", "http://localhost:11434/v1", "llama3.1")
        ]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(presets, id: \.title) { preset in
                        Button {
                            baseURL = preset.url
                            model = preset.model
                            message = "已换成 \(preset.title)，填上 key 就能用"
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isPresetActive(preset) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isPresetActive(preset) ? AppTint.activeColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preset.title)
                                        .foregroundStyle(.primary)
                                    Text(preset.model)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("常用接口")
                } footer: {
                    Text("选一个就把地址和模型填好，也可以在下面自己改。")
                }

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
                    Text("只要兼容 OpenAI 的 /chat/completions 就能用，例如 https://api.openai.com/v1、https://api.deepseek.com/v1、https://api.moonshot.cn/v1、https://api.tokenrouter.com/v1。")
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
                        Label(message, systemImage: "checkmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Picker("网页操作步数上限", selection: $webStepLimit) {
                        ForEach(WebOperator.stepOptions, id: \.self) { steps in
                            Text("\(steps) 步").tag(steps)
                        }
                    }
                    .onChange(of: webStepLimit) { _, value in
                        WebOperator.shared.setStepLimit(value)
                    }
                } header: {
                    Text("网页操作")
                } footer: {
                    Text("内置大脑和群聊里的外部 AI 每轮最多操作 App 里账号网页的步数（读页面、点击、输入、滚动、前进后退、打开地址、截图）。点击和输入前会先问你，运行中随时可以急停；只操作 App 里的账号页面，不改账号密码与登录数据。")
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
                webStepLimit = WebOperator.shared.stepLimit
            }
        }
    }

    private func isPresetActive(_ preset: (title: String, url: String, model: String)) -> Bool {
        let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return url == preset.url && name == preset.model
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
