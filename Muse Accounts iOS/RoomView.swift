import PhotosUI
import SwiftUI

/// 多 AI 群聊：选几个账号，各自在自己的会话里围绕一个题目轮流发言。
struct RoomView: View {
    let profiles: [MuseProfile]
    var isEmbedded = false

    @Environment(\.dismiss) private var dismiss
    @StateObject private var runner = MuseRoomRunner()
    @ObservedObject private var skillStore = RoomSkillStore.shared
    @State private var topic = ""
    @State private var selectedIDs: Set<UUID> = []
    @State private var rounds = 3
    /// 这一局用哪种协作方式。
    @State private var mode: RoomMode = .rounds
    /// A2A 接力最多走几跳。
    @State private var hops = 3
    /// 指挥官一次最多派几个任务。
    @State private var maxAssignments = 6
    /// 点名继续对话时输入的那句话。
    @State private var mentionText = ""
    /// 选定的指挥官；选了它就走派活流程。
    @State private var dispatcherID: UUID?
    /// 这场群聊的共享上下文：跨成员开关、续聊结论、成员角色。
    @State private var context = RoomContextStorage.loadDraft()
    /// 正在编辑角色的成员。
    @State private var editingRole: MuseProfile?
    @State private var isShowingSkills = false
    @State private var isShowingContext = false
    @State private var savedNotice: String?
    @State private var photoItem: PhotosPickerItem?
    @State private var attachment: RoomAttachment?

    private var selectedProfiles: [MuseProfile] {
        profiles.filter { selectedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if runner.phase == .idle {
                    setupForm
                } else {
                    transcript
                }
            }
            .navigationTitle("AI 群聊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !isEmbedded {
                        Button(runner.phase == .idle ? "关闭" : "完成") {
                            runner.stop()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if runner.phase == .running {
                        Button("停止", role: .destructive) { runner.stop() }
                    } else if runner.activeThreadID != nil {
                        Button {
                            isShowingContext = true
                        } label: {
                            Image(systemName: "square.stack.3d.down.right")
                        }
                        .accessibilityLabel("共享上下文")
                    }
                }
            }
            .sheet(item: $editingRole) { profile in
                RoomRoleEditor(
                    profile: profile,
                    skillStore: skillStore,
                    initial: context.role(for: profile.id)
                ) { role in
                    context.setRole(role, for: profile.id)
                }
            }
            .sheet(isPresented: $isShowingSkills) {
                RoomSkillLibraryView(store: skillStore)
            }
            .sheet(isPresented: $isShowingContext, onDismiss: {
                // 在 sheet 里改的共享上下文同步回设置页，免得下次开一局又用旧的。
                context = runner.sharedContext
            }) {
                RoomContextView(runner: runner)
            }
            .onAppear {
                if selectedIDs.isEmpty {
                    selectedIDs = Set(profiles.prefix(2).map(\.id))
                }
                runner.loadSavedThreads()
                // 上次没走完的群聊还绑着，重新打开就直接回到它。
                runner.restoreLastThread()
                if runner.activeThreadID != nil {
                    adoptRestoredThread()
                }
            }
            .onChange(of: context) { _, newValue in
                RoomContextStorage.saveDraft(newValue)
            }
        }
    }

    // MARK: 设置

    private var setupForm: some View {
        List {
            Section {
                TextEditor(text: $topic)
                    .frame(minHeight: 90)
                    .glassPanelRow()
            } header: {
                Text("这次要讨论什么")
            } footer: {
                Text("写在群里要让每个成员回答的题目或任务。")
            }

            if !runner.savedThreads.isEmpty {
                Section {
                    ForEach(runner.savedThreads) { thread in
                        Button {
                            Haptics.buttonTap()
                            runner.openThread(thread.id)
                            adoptRestoredThread()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(thread.displayTitle)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                HStack(spacing: 6) {
                                    Text("\(thread.turnCount) 条发言")
                                    Text("·")
                                    Text(AppTimeFormat.relativeFullChinese.localizedString(
                                        for: thread.updatedAt,
                                        relativeTo: Date()
                                    ))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(.primary)
                        .glassPanelRow()
                    }
                } header: {
                    Text("上次的群聊")
                } footer: {
                    Text("点一条回到上次的发言，更早的消息可以往回翻。")
                }
            }

            Section {
                if profiles.isEmpty {
                    Text("还没有账号")
                        .foregroundStyle(.secondary)
                        .glassPanelRow()
                } else {
                    ForEach(profiles) { profile in
                        Button {
                            toggle(profile.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                    if selectedIDs.contains(profile.id),
                                       let role = context.role(for: profile.id),
                                       !role.isEmpty {
                                        Text(role.summary)
                                            .font(.caption2)
                                            .foregroundStyle(Color.accentColor)
                                    } else {
                                        Text(profile.siteHost)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if selectedIDs.contains(profile.id) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                        .swipeActions(edge: .leading) {
                            if selectedIDs.contains(profile.id) {
                                Button {
                                    cycleRole(profile.id)
                                } label: {
                                    Label("换角色", systemImage: "theatermasks")
                                }
                                .tint(.purple)
                            }
                        }
                        .glassPanelRow()
                    }
                }
            } header: {
                Text("参加群聊的账号（至少两个）")
            } footer: {
                Text("每个账号都在自己已登录的页面里发言，账号之间不会互相登录。开始前它们各自打开的聊天页会被钉住，中途不会被回收。向左滑一个已选账号可以换它的角色。")
            }

            Section {
                if selectedProfiles.isEmpty {
                    Text("先选参加群聊的账号")
                        .foregroundStyle(.secondary)
                        .glassPanelRow()
                } else {
                    ForEach(selectedProfiles) { profile in
                        Button {
                            Haptics.buttonTap()
                            editingRole = profile
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                    Text(context.role(for: profile.id)?.summary ?? "普通发言")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .foregroundStyle(.primary)
                        .glassPanelRow()
                    }
                }

                Button {
                    Haptics.buttonTap()
                    isShowingSkills = true
                } label: {
                    HStack {
                        Label("共享技能库", systemImage: "sparkles")
                        Spacer()
                        Text("\(skillStore.skills.count) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .glassPanelRow()
            } header: {
                Text("角色与技能")
            } footer: {
                Text("点一位成员写它自己的角色提示，也可以从技能库套用；Cue 账号还能绑定一个 Cue 角色。这些文字只会拼进发给它的提示里，不改账号资料与会话。")
            }

            Section {
                Toggle("跨成员上下文", isOn: Binding(
                    get: { context.sharesContext },
                    set: { newValue in
                        context.sharesContext = newValue
                        runner.setSharesContext(newValue)
                    }
                ))
                .glassPanelRow()

                VStack(alignment: .leading, spacing: 6) {
                    Text("续聊结论")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: Binding(
                        get: { context.conclusions },
                        set: { newValue in
                            context.conclusions = newValue
                            runner.setConclusions(newValue)
                        }
                    ))
                    .frame(minHeight: 70)
                }
                .glassPanelRow()
            } header: {
                Text("共享上下文")
            } footer: {
                Text("关掉跨成员上下文后，每位成员只看得到自己之前的发言。结论会一直带在提示最前面，重启或续聊都不会丢。")
            }

            Section {
                Picker("协作方式", selection: $mode) {
                    ForEach(RoomMode.allCases) { option in
                        Label(option.title, systemImage: option.glyph).tag(option)
                    }
                }
                .glassPanelRow()

                switch mode {
                case .rounds, .parallel:
                    Stepper("轮数：\(rounds)", value: $rounds, in: 1...10)
                        .glassPanelRow()
                case .relay:
                    Stepper("最多走 \(hops) 跳", value: $hops, in: 1...8)
                        .glassPanelRow()
                case .dispatch:
                    Stepper("最多派 \(maxAssignments) 个任务", value: $maxAssignments, in: 1...12)
                        .glassPanelRow()
                case .review:
                    EmptyView()
                }
            } header: {
                Text("协作方式")
            } footer: {
                Text(mode.detail)
            }

            if mode == .dispatch {
                Section {
                    Picker("指挥官", selection: $dispatcherID) {
                        Text("不指定，轮流发言").tag(UUID?.none)
                        ForEach(selectedProfiles) { profile in
                            Text(profile.name).tag(UUID?.some(profile.id))
                        }
                    }
                    .glassPanelRow()
                } header: {
                    Text("指挥官")
                } footer: {
                    Text("选一位指挥官时，它先把题目拆成任务交给其他成员，各成员做完后再由它汇总；不选就是每个人轮流发表看法。")
                }
            }

            Section {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label(attachment == nil ? "附一张图（可选）" : "换一张图", systemImage: "photo")
                }
                .glassPanelRow()
                if let attachment, let image = UIImage(data: attachment.data) {
                    HStack(spacing: 10) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text(attachment.filename)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button(role: .destructive) {
                            self.attachment = nil
                            photoItem = nil
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("去掉图片")
                    }
                    .glassPanelRow()
                }
            } header: {
                Text("附件")
            } footer: {
                Text("图会在第一轮送进每个成员的页面；页面没有文件输入框时会明确标出来，不会假装已经发送。")
            }
            .onChange(of: photoItem) { _, item in
                loadPhoto(item)
            }

            Section {
                Picker("指挥官", selection: $dispatcherID) {
                    Text("不派活，轮流发言").tag(UUID?.none)
                    ForEach(selectedProfiles) { profile in
                        Text(profile.name).tag(UUID?.some(profile.id))
                    }
                }
                .glassPanelRow()
            } header: {
                Text("派活方式")
            } footer: {
                Text("选一位指挥官时，它先把题目拆成任务交给其他成员，各成员做完后再由它汇总；不选就是每个人轮流发表看法。")
            }

            if !runner.statusLine.isEmpty {
                Section {
                    Text(runner.statusLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .glassPanelRow()
                }
            }

            Section {
                Button {
                    runner.start(
                        participants: selectedProfiles,
                        topic: topic,
                        mode: mode,
                        maxRounds: rounds,
                        dispatcher: selectedProfiles.first { $0.id == dispatcherID },
                        maxAssignments: maxAssignments,
                        maxHops: hops,
                        context: context,
                        attachment: attachment
                    )
                    savedNotice = nil
                } label: {
                    Label("开始群聊", systemImage: "person.3.fill")
                }
                .disabled(selectedProfiles.count < 2
                    || topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .glassPanelRow()
            } footer: {
                Text("只能在没有被网站挡住的情况下自动发言：需要验证码、二次确认或者页面结构变了时，会在记录里标出来，不会假装成功。在题目里写 @账号名 可以让某位成员先开口。")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(AppPageBackdrop())
        .contentMargins(.bottom, 96, for: .scrollContent)
    }

    // MARK: 记录

    private var transcript: some View {
        VStack(spacing: 0) {
            if !runner.statusLine.isEmpty {
                HStack(spacing: 8) {
                    if runner.phase == .running {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(runner.statusLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if runner.hasOlderTurns || runner.isLoadingOlderTurns {
                            Button {
                                Haptics.buttonTap()
                                runner.loadOlderTurns()
                            } label: {
                                HStack(spacing: 6) {
                                    if runner.isLoadingOlderTurns {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                    Text(runner.isLoadingOlderTurns
                                        ? "正在读取更早的发言…"
                                        : "加载更早的发言")
                                        .font(.footnote.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                            .disabled(runner.isLoadingOlderTurns)
                        }
                        ForEach(runner.turns) { turn in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(turn.name)
                                        .font(.caption.weight(.semibold))
                                    Text("第 \(turn.round) 轮")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if turn.status == .unconfirmed {
                                        Text("未确认")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                    Spacer(minLength: 0)
                                    if canRetry(turn) {
                                        Button {
                                            Haptics.buttonTap()
                                            runner.retry(turn.id, participants: profiles)
                                        } label: {
                                            Label("重试", systemImage: "arrow.clockwise")
                                                .font(.caption2)
                                                .labelStyle(.titleAndIcon)
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(runner.phase == .running)
                                    }
                                }
                                if turn.text.isEmpty && turn.status == .sending {
                                    Text("正在回复…")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(turn.text)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if turn.status == .unconfirmed {
                                    Text("上次发送在 App 退出时被中断，这条发言可能不完整。")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .flatCardBackground(cornerRadius: 18)
                            .id(turn.id)
                        }
                        Color.clear
                            .frame(height: 92)
                            .id("room-bottom")
                    }
                    .padding(16)
                }
                .background(AppPageBackdrop())
                .onChange(of: runner.turns) { oldTurns, newTurns in
                    guard let last = newTurns.last,
                          last.id != oldTurns.last?.id else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("room-bottom", anchor: .bottom)
                    }
                }
                .onAppear {
                    guard !runner.turns.isEmpty else { return }
                    Task { @MainActor in
                        proxy.scrollTo("room-bottom", anchor: .bottom)
                    }
                }
            }

            if runner.phase != .running {
                VStack(spacing: 10) {
                    if let savedNotice {
                        Text(savedNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        TextField("对成员说点什么，写 @账号名 点名", text: $mentionText, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .font(.callout)
                        Button {
                            Haptics.buttonTap()
                            let text = mentionText
                            mentionText = ""
                            savedNotice = nil
                            runner.send(text, participants: profiles)
                        } label: {
                            Image(systemName: "paperplane.fill")
                        }
                        .buttonStyle(.borderless)
                        .disabled(mentionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel("发送")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .flatCardBackground(cornerRadius: 16)

                    Button {
                        saveToNotebook()
                    } label: {
                        Label("存进笔记本", systemImage: "book.closed")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(runner.turns.isEmpty)

                    if runner.activeThreadID != nil {
                        Button {
                            runner.start(
                                participants: selectedProfiles,
                                topic: topic,
                                mode: mode,
                                maxRounds: rounds,
                                dispatcher: selectedProfiles.first { $0.id == dispatcherID },
                                maxAssignments: maxAssignments,
                                maxHops: hops,
                                context: context,
                                attachment: attachment,
                                resume: true
                            )
                            savedNotice = nil
                        } label: {
                            Label("继续这个话题", systemImage: "arrow.turn.down.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(selectedProfiles.count < 2)
                    }

                    Button {
                        runner.start(
                            participants: selectedProfiles,
                            topic: topic,
                            mode: mode,
                            maxRounds: rounds,
                            dispatcher: selectedProfiles.first { $0.id == dispatcherID },
                            maxAssignments: maxAssignments,
                            maxHops: hops,
                            context: context,
                            attachment: attachment
                        )
                        savedNotice = nil
                    } label: {
                        Label("再来一局", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(selectedProfiles.count < 2)

                    Button {
                        Haptics.buttonTap()
                        topic = ""
                        mentionText = ""
                        runner.returnToSetup()
                        // 结论和被整理掉的发言在新话题里清空，设置页跟着走。
                        context = runner.sharedContext
                        savedNotice = nil
                    } label: {
                        Label("新话题", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(16)
            }
        }
    }

    /// 打开一条保存的群聊后，把题目、当时的成员和它们的角色找回来。
    private func adoptRestoredThread() {
        if !runner.lastTopic.isEmpty {
            topic = runner.lastTopic
        }
        let known = Set(profiles.map(\.id))
        let members = runner.threadMemberIDs.intersection(known)
        if members.count >= 2 {
            selectedIDs = members
        }
        context = runner.sharedContext
    }

    /// 没发出去、或者上次被中断的发言可以重试。
    private func canRetry(_ turn: RoomTurn) -> Bool {
        guard runner.activeThreadID != nil else { return false }
        if turn.status == .unconfirmed { return true }
        guard turn.status == .done else { return false }
        return turn.text.hasPrefix("（等不到回复")
            || turn.text.hasPrefix("（消息没能发出去")
            || turn.text.hasPrefix("（没能找到这个页面的输入框")
            || turn.text.hasPrefix("（没能把任务发出去")
    }

    private func toggle(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
            context.setRole(nil, for: id)
        } else {
            selectedIDs.insert(id)
        }
    }

    /// 依次切换这位成员的角色：无 → 技能库里的第一条 → …… → 无。
    ///
    /// 只在本地上下文里换，保存下来的提示文字不写给账号本身。
    private func cycleRole(_ id: UUID) {
        let skills = skillStore.skills
        guard !skills.isEmpty else {
            context.setRole(nil, for: id)
            return
        }
        let current = context.role(for: id)?.skillID
        if let current, let position = skills.firstIndex(where: { $0.id == current }) {
            if position + 1 < skills.count {
                apply(skills[position + 1], to: id)
            } else {
                context.setRole(nil, for: id)
            }
        } else {
            apply(skills[0], to: id)
        }
    }

    private func apply(_ skill: RoomSkill, to id: UUID) {
        context.setRole(
            RoomMemberRole(title: skill.name, prompt: skill.guidance, skillID: skill.id),
            for: id
        )
    }

    /// 选好的图缩成 JPEG，体积小一点，塞进页面也快。
    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = image.jpegData(compressionQuality: 0.8) else {
                return
            }
            attachment = RoomAttachment(
                data: jpeg,
                filename: "muse-room.jpg",
                mimeType: "image/jpeg"
            )
        }
    }

    /// 把整场讨论存成一条笔记本记录，方便以后翻。
    private func saveToNotebook() {
        let markdown = runner.transcriptMarkdown
        guard !markdown.isEmpty else { return }
        let note = NotebookNote(
            title: "AI 群聊：\(runner.lastTopic)",
            body: markdown,
            tags: ["群聊"]
        )
        NotebookStore.shared.insert(note)
        savedNotice = "已存进笔记本"
    }
}
