import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 多 AI 群聊：选几个账号，各自在自己的会话里围绕一个题目轮流发言。
struct RoomView: View {
    let profiles: [MuseProfile]
    var isEmbedded = false

    @Environment(\.dismiss) private var dismiss
    @StateObject private var runner = MuseRoomRunner()
    @ObservedObject private var webOperator = WebOperator.shared
    @ObservedObject private var skillStore = RoomSkillStore.shared
    @ObservedObject private var aiStore = RoomAIStore.shared
    @State private var webStepLimit = WebOperator.defaultStepLimit
    @State private var topic = ""
    @State private var selectedIDs: Set<UUID> = []
    /// 这一局选中的外部 AI 成员。
    @State private var selectedAIIDs: Set<UUID> = []
    /// 要不要带上「渠道」这位成员。
    @State private var includeChannel = false
    @State private var editingAI: RoomExternalAI?
    @State private var isAddingAI = false
    @State private var rounds = 3
    /// 这一局用哪种协作方式。
    @State private var mode: RoomMode = .rounds
    /// A2A 接力最多走几跳。
    @State private var hops = 3
    /// 指挥官一次最多派几个任务。
    @State private var maxAssignments = 6
    /// 点名继续对话时输入的那句话。
    @State private var mentionText = ""
    @FocusState private var isMentionFieldFocused: Bool
    /// 选定的指挥官；选了它就走派活流程。
    @State private var dispatcherID: UUID?
    /// 这场群聊的共享上下文：跨成员开关、续聊结论、成员角色。
    @State private var context = RoomContextStorage.loadDraft()
    /// 正在编辑角色的成员。
    @State private var editingRole: MuseProfile?
    @State private var isShowingSkills = false
    @State private var isShowingContext = false
    /// 任务卡、接力模板与自动化。
    @ObservedObject private var taskStore = RoomTaskStore.shared
    @ObservedObject private var automation = RoomAutomation.shared
    @ObservedObject private var relayTemplateStore = RoomRelayTemplateStore.shared
    @State private var isShowingTasks = false
    @State private var isShowingRelayTemplates = false
    @State private var isShowingAutomation = false
    @State private var isShowingReport = false
    @State private var savedNotice: String?
    @State private var photoItems: [PhotosPickerItem] = []
    /// 这一局附的图片和文件，可以一次带好几个。
    @State private var attachments: [RoomAttachment] = []
    /// 每个文件附件里提取到的正文，发送前显示「已提取 N 字」。
    @State private var attachmentExtractions: [UUID: AttachmentTextExtractor.Outcome] = [:]
    @State private var isChoosingFiles = false
    @State private var isShowingMedia = false
    @State private var previewURL: URL?
    @State private var shareItem: RoomShareItem?
    @State private var translationText = ""
    @State private var isShowingTranslation = false

    private var selectedProfiles: [MuseProfile] {
        profiles.filter { selectedIDs.contains($0.id) }
    }

    private var selectedAIs: [RoomExternalAI] {
        aiStore.members.filter { selectedAIIDs.contains($0.id) }
    }

    /// 这一局的成员数：账号、外部 AI，加上渠道。
    private var memberCount: Int {
        selectedProfiles.count + selectedAIs.count + (includeChannel ? 1 : 0)
    }

    /// 任务卡能派给谁：当前成员；还没开始时就是选中的账号与外部 AI。
    private var boardMembers: [RoomMemberRef] {
        var refs = MuseRoomRunner.memberRefs(
            accounts: selectedProfiles,
            aiMembers: selectedAIs,
            includeChannel: includeChannel
        )
        if refs.isEmpty {
            refs = MuseRoomRunner.memberRefs(
                accounts: profiles,
                aiMembers: aiStore.members,
                includeChannel: false
            )
        }
        return refs
    }

    /// 设置页里那一行任务卡的概要。
    private var taskSummary: String {
        let scoped = taskStore.tasks(threadID: runner.activeThreadID)
        guard !scoped.isEmpty else { return "还没有" }
        let stuck = scoped.filter {
            $0.isStuck(now: Date(), after: automation.settings.stuckAfterMinutes)
        }.count
        let doing = scoped.filter { $0.status == .doing }.count
        var parts = ["\(scoped.count) 张"]
        if doing > 0 { parts.append("进行中 \(doing)") }
        if stuck > 0 { parts.append("卡住 \(stuck)") }
        return parts.joined(separator: " · ")
    }

    private var automationSummary: String {
        var parts: [String] = []
        if automation.settings.stuckReminderEnabled { parts.append("卡住提醒") }
        if automation.settings.dailyReportEnabled { parts.append("每日汇报") }
        return parts.isEmpty ? "未开启" : parts.joined(separator: " · ")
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
                    } else {
                        Menu {
                            Button {
                                isShowingTasks = true
                            } label: {
                                Label("任务卡", systemImage: "checklist")
                            }
                            Button {
                                Haptics.buttonTap()
                                isShowingReport = true
                            } label: {
                                Label("今日汇报", systemImage: "doc.text.magnifyingglass")
                            }
                            Button {
                                isShowingAutomation = true
                            } label: {
                                Label("自动化", systemImage: "gearshape")
                            }
                            if runner.activeThreadID != nil {
                                Divider()
                                Button {
                                    isShowingContext = true
                                } label: {
                                    Label("共享上下文", systemImage: "square.stack.3d.down.right")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("更多")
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
            .sheet(isPresented: $isShowingTasks) {
                RoomTaskBoardView(
                    threadID: runner.activeThreadID,
                    threadTitle: runner.lastTopic,
                    members: boardMembers
                )
            }
            .sheet(isPresented: $isShowingRelayTemplates) {
                RoomRelayTemplatesView { template in
                    if !template.prompt.isEmpty {
                        topic = template.prompt
                    }
                    hops = template.hops
                    mode = .relay
                    savedNotice = "已套用「\(template.name)」"
                }
            }
            .sheet(isPresented: $isShowingAutomation) {
                RoomAutomationView()
            }
            .sheet(isPresented: $isShowingReport) {
                RoomReportView(automation: automation)
            }
            .sheet(isPresented: $isShowingMedia) {
                RoomMediaView(threadID: runner.activeThreadID, previewURL: $previewURL)
            }
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(items: [item.url])
            }
            .quickLookPreview($previewURL)
            .sheet(isPresented: $isAddingAI) {
                RoomAIEditor(member: nil, store: aiStore) { added in
                    if let added { selectedAIIDs.insert(added.id) }
                }
            }
            .sheet(item: $editingAI) { ai in
                RoomAIEditor(member: ai, store: aiStore) { _ in }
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
                webStepLimit = WebOperator.shared.stepLimit
                // 上次没走完的群聊还绑着，重新打开就直接回到它。
                runner.restoreLastThread()
                if runner.activeThreadID != nil {
                    adoptRestoredThread()
                }
            }
            .onChange(of: context) { _, newValue in
                RoomContextStorage.saveDraft(newValue)
            }
            .appTranslationPresentation(
                isPresented: $isShowingTranslation,
                text: translationText
            )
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

                Button {
                    Haptics.buttonTap()
                    includeChannel.toggle()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("渠道")
                            Text("按剩余额度自动选一个可用账号，失败就冷却换下一个")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if includeChannel {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .glassPanelRow()
            } header: {
                Text("参加群聊的账号（至少两位成员）")
            } footer: {
                Text("每个账号都在自己已登录的页面里发言，账号之间不会互相登录。开始前它们各自打开的聊天页会被钉住，中途不会被回收。向左滑一个已选账号可以换它的角色；「渠道」是一个虚拟成员，每次由额度剩得最多的账号来回答。")
            }

            Section {
                if aiStore.members.isEmpty {
                    Text("还没有外部 AI 成员")
                        .foregroundStyle(.secondary)
                        .glassPanelRow()
                } else {
                    ForEach(aiStore.members) { ai in
                        Button {
                            if selectedAIIDs.contains(ai.id) {
                                selectedAIIDs.remove(ai.id)
                            } else {
                                selectedAIIDs.insert(ai.id)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ai.name)
                                    Text(aiStore.hasKey(for: ai.id)
                                        ? "\(ai.model) · 已填密钥"
                                        : "\(ai.model) · 还没填密钥")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedAIIDs.contains(ai.id) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                        .swipeActions(edge: .leading) {
                            Button {
                                editingAI = ai
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                aiStore.delete(id: ai.id)
                                selectedAIIDs.remove(ai.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .glassPanelRow()
                    }
                }

                Button {
                    Haptics.buttonTap()
                    isAddingAI = true
                } label: {
                    Label("添加外部 AI", systemImage: "plus")
                }
                .glassPanelRow()
            } header: {
                Text("外部 AI 成员")
            } footer: {
                Text("填 OpenAI 兼容的地址、密钥与模型，密钥只存在本机钥匙串里；勾上就会作为成员参加群聊。支持识图的模型会收到群聊里附的图，不支持时只发文字。")
            }

            let directProfiles = selectedProfiles.filter { RoomProtocolSpeaker.supportsProtocol($0) }
            if !directProfiles.isEmpty {
                Section {
                    ForEach(directProfiles) { profile in
                        Toggle(profile.name, isOn: Binding(
                            get: { context.usesDirect(profile.id) },
                            set: { context.setDirect($0, for: profile.id) }
                        ))
                        .glassPanelRow()
                    }
                } header: {
                    Text("直连协议")
                } footer: {
                    Text("勾上的账号先用自己的直连协议发言（不打开网页）；未登录、被风控或协议变了时自动回到网页会话，其他成员不受影响。群聊附了图时这一轮仍走网页，好把图真正发出去。")
                }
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
                    Button {
                        Haptics.buttonTap()
                        isShowingRelayTemplates = true
                    } label: {
                        HStack {
                            Label("接力模板", systemImage: "text.badge.checkmark")
                            Spacer()
                            Text("\(relayTemplateStore.templates.count) 条")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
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
                Text(mode == .relay
                    ? mode.detail + " 接力模板可以把常用的开场指令和跳数存下来，下次一键套用。"
                    : mode.detail)
            }

            Section {
                Button {
                    Haptics.buttonTap()
                    isShowingTasks = true
                } label: {
                    HStack {
                        Label("任务卡", systemImage: "checklist")
                        Spacer()
                        Text(taskSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .glassPanelRow()

                Button {
                    Haptics.buttonTap()
                    isShowingReport = true
                } label: {
                    Label("今日汇报", systemImage: "doc.text.magnifyingglass")
                }
                .foregroundStyle(.primary)
                .glassPanelRow()

                Button {
                    isShowingAutomation = true
                } label: {
                    HStack {
                        Label("自动化", systemImage: "gearshape")
                        Spacer()
                        Text(automationSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .glassPanelRow()
            } header: {
                Text("任务与汇报")
            } footer: {
                Text("任务卡记在这台手机上；卡住提醒与每日汇报走系统本地通知，只在 App 运行时发出，不做服务器推送。")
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
                PhotosPicker(
                    selection: $photoItems,
                    maxSelectionCount: RoomMediaLimits.maxAttachments,
                    matching: .images
                ) {
                    Label("加图片（可多选）", systemImage: "photo.on.rectangle.angled")
                }
                .glassPanelRow()

                Button {
                    Haptics.buttonTap()
                    isChoosingFiles = true
                } label: {
                    Label("加文件（可多选）", systemImage: "folder")
                }
                .foregroundStyle(.primary)
                .glassPanelRow()

                ForEach(attachments) { attachment in
                    HStack(spacing: 10) {
                        if attachment.isImage, let image = UIImage(data: attachment.data) {
                            Button {
                                previewURL = RoomMediaStore.shared.fileURL(
                                    for: cachedRecord(attachment)
                                ) ?? temporaryImageURL(attachment)
                            } label: {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Image(systemName: "doc")
                                .font(.title3)
                                .frame(width: 56, height: 56)
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.filename)
                                .font(.caption)
                                .lineLimit(1)
                            Text(attachment.sizeText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if case .extracted(let text)? = attachmentExtractions[attachment.id] {
                                Text("已提取 \(text.count) 字")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            } else if case .noText? = attachmentExtractions[attachment.id] {
                                Text("未能提取文字 · 改发原文件")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if attachment.isImage {
                            Button {
                                saveAttachmentToAlbum(attachment)
                            } label: {
                                Image(systemName: "photo.badge.plus")
                                    .foregroundStyle(AppTint.activeColor)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("存到相册")
                        }
                        Button(role: .destructive) {
                            removeAttachment(attachment.id)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("去掉 \(attachment.filename)")
                    }
                    .glassPanelRow()
                }
            } header: {
                Text("附件（最多 \(RoomMediaLimits.maxAttachments) 个）")
            } footer: {
                Text("图片和文件会在第一轮送进每个成员的页面；协议直连的账号也会一起上传，上传不了就回到网页会话。发送后会在本机留一份，之后还能翻出来看或再存一次。")
            }
            .onChange(of: photoItems) { _, items in
                loadPhotos(items)
            }
            .fileImporter(
                isPresented: $isChoosingFiles,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                loadFiles(result)
            }

            Section {
                Picker("步数上限", selection: $webStepLimit) {
                    ForEach(WebOperator.stepOptions, id: \.self) { steps in
                        Text("\(steps) 步").tag(steps)
                    }
                }
                .glassPanelRow()
                .onChange(of: webStepLimit) { _, value in
                    WebOperator.shared.setStepLimit(value)
                }
            } header: {
                Text("网页操作")
            } footer: {
                Text("外部 AI 成员每轮最多操作 App 里账号网页的步数：读页面文字与可点元素、点击、输入、滚动、前进后退、打开地址和截图。点击和输入会先在记录页底部问你，随时可以停止或急停；只操作 App 里的账号页面，不改账号密码与登录数据。")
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
                        aiMembers: selectedAIs,
                        includeChannel: includeChannel,
                        topic: topic,
                        mode: mode,
                        maxRounds: rounds,
                        dispatcher: selectedProfiles.first { $0.id == dispatcherID },
                        maxAssignments: maxAssignments,
                        maxHops: hops,
                        context: context,
                        attachments: attachments
                    )
                    savedNotice = nil
                } label: {
                    Label("开始群聊", systemImage: "person.3.fill")
                }
                .disabled(memberCount < 2
                    || topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .glassPanelRow()
            } footer: {
                Text("只能在没有被网站挡住的情况下自动发言：需要验证码、二次确认或者页面结构变了时，会在记录里标出来，不会假装成功。在题目里写 @成员名 可以点名，写 @渠道 就让额度最多的账号来答。")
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
                    if runner.phase == .running, webOperator.stepsUsed > 0 {
                        Text("网页操作 \(webOperator.stepsUsed)/\(webOperator.stepLimit) 步")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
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
                                            runner.retry(
                                                turn.id,
                                                participants: profiles,
                                                aiMembers: aiStore.members
                                            )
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
                                    if !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        translationButton(for: turn.text)
                                    }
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

            if let pending = runner.pendingWebConfirmation {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised.fill")
                            .foregroundStyle(.orange)
                        Text("「\(pending.memberName)」想操作网页：\(pending.title)")
                            .font(.footnote.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    Text(pending.detail)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        Button {
                            Haptics.buttonTap()
                            runner.respondToWebOperation(approved: true)
                        } label: {
                            Label("允许", systemImage: "checkmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTint.activeColor)
                        Button {
                            Haptics.buttonTap()
                            runner.respondToWebOperation(approved: false)
                        } label: {
                            Label("拒绝", systemImage: "xmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Button(role: .destructive) {
                            Haptics.buttonTap()
                            runner.stop()
                        } label: {
                            Label("急停", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.footnote.weight(.semibold))
                    Text("只操作 App 里的账号页面；确认后才会点击或输入，不改账号密码与登录数据。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .flatCardBackground(cornerRadius: 18)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            if runner.phase != .running {
                VStack(spacing: 10) {
                    if let savedNotice {
                        Text(savedNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if mentionQuery != nil {
                        mentionSuggestionPanel
                    }

                    HStack(spacing: 8) {
                        TextField("对成员说点什么，写 @账号名 或 @渠道", text: $mentionText, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .font(.callout)
                            .focused($isMentionFieldFocused)
                        Button {
                            Haptics.buttonTap()
                            let text = mentionText
                            mentionText = ""
                            savedNotice = nil
                            runner.send(
                                text,
                                participants: profiles,
                                aiMembers: aiStore.members
                            )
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

                    HStack(spacing: 8) {
                        Button {
                            Haptics.buttonTap()
                            isShowingTasks = true
                        } label: {
                            Label("任务卡", systemImage: "checklist")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            Haptics.buttonTap()
                            isShowingReport = true
                        } label: {
                            Label("汇报", systemImage: "doc.text.magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.callout)

                    HStack(spacing: 8) {
                        Button {
                            Haptics.buttonTap()
                            isShowingMedia = true
                        } label: {
                            Label("附件", systemImage: "paperclip")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            Haptics.buttonTap()
                            exportMarkdown()
                        } label: {
                            Label("导出 Markdown", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(runner.turns.isEmpty && runner.activeThreadID == nil)
                    }
                    .font(.callout)

                    if runner.activeThreadID != nil {
                        Button {
                            runner.start(
                                participants: selectedProfiles,
                                aiMembers: selectedAIs,
                                includeChannel: includeChannel,
                                topic: topic,
                                mode: mode,
                                maxRounds: rounds,
                                dispatcher: selectedProfiles.first { $0.id == dispatcherID },
                                maxAssignments: maxAssignments,
                                maxHops: hops,
                                context: context,
                                attachments: attachments,
                                resume: true
                            )
                            savedNotice = nil
                        } label: {
                            Label("继续这个话题", systemImage: "arrow.turn.down.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(memberCount < 2)
                    }

                    Button {
                        runner.start(
                            participants: selectedProfiles,
                            aiMembers: selectedAIs,
                            includeChannel: includeChannel,
                            topic: topic,
                            mode: mode,
                            maxRounds: rounds,
                            dispatcher: selectedProfiles.first { $0.id == dispatcherID },
                            maxAssignments: maxAssignments,
                            maxHops: hops,
                            context: context,
                            attachments: attachments
                        )
                        savedNotice = nil
                    } label: {
                        Label("再来一局", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(memberCount < 2)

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
        let accountMembers = runner.threadMemberIDs.intersection(known)
        if accountMembers.count >= 2 {
            selectedIDs = accountMembers
        } else if !accountMembers.isEmpty {
            selectedIDs = accountMembers
        }
        let aiIDs = Set(aiStore.members.map(\.id))
        selectedAIIDs = runner.threadMemberIDs.intersection(aiIDs)
        includeChannel = runner.threadMemberIDs.contains(RoomMemberRef.channelID)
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

    private func translateTurn(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        translationText = trimmed
        isShowingTranslation = true
    }

    private func translationButton(for text: String) -> some View {
        Button {
            Haptics.buttonTap()
            translateTurn(text)
        } label: {
            Label("翻译", systemImage: "character.bubble")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel("翻译这条发言")
    }

    // MARK: 输入框 @ 成员

    /// 输入框末尾正在写的 `@名字`；只有 `@` 在开头或空白后面才算数。
    private var mentionQuery: (range: Range<String.Index>, text: String)? {
        guard let at = mentionText.lastIndex(of: "@") else { return nil }
        if at > mentionText.startIndex {
            let previous = mentionText[mentionText.index(before: at)]
            guard previous.isWhitespace || previous.isNewline else { return nil }
        }
        let query = mentionText[mentionText.index(after: at)...]
        guard !query.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        return (at..<mentionText.endIndex, String(query))
    }

    /// 这一局能 @ 点名的成员：进行中的这一局成员；还没有时按设置页选的来。
    private var mentionMemberList: [RoomMemberRef] {
        let active = runner.mentionableMembers
        if !active.isEmpty { return active }
        return MuseRoomRunner.memberRefs(
            accounts: profiles,
            aiMembers: aiStore.members,
            includeChannel: includeChannel
        )
    }

    /// 按 `@` 后面已经输入的文字筛成员；还没输入就列出全部。
    private var mentionCandidates: [RoomMemberRef] {
        let members = mentionMemberList
        let query = mentionQuery?.text ?? ""
        guard !query.isEmpty else { return members }
        return members.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// 输入 `@` 时列出的候选成员；点一下就补全名字，接着输入。
    private var mentionSuggestionPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if mentionCandidates.isEmpty {
                Text(mentionQuery.map { "没有匹配「@\($0.text)」的成员" } ?? "没有可点名的成员")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                ForEach(Array(mentionCandidates.prefix(8).enumerated()), id: \.element.id) { index, member in
                    if index > 0 {
                        Divider()
                    }
                    Button {
                        insertMention(member)
                    } label: {
                        HStack(spacing: 8) {
                            mentionIcon(member)
                            Text("@\(member.name)")
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(member.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .flatCardBackground(cornerRadius: 14)
    }

    @ViewBuilder
    private func mentionIcon(_ member: RoomMemberRef) -> some View {
        switch member {
        case .account(let profile):
            ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 26)
        case .ai:
            Image(systemName: "robot")
                .font(.callout)
                .foregroundStyle(AppTint.activeColor)
                .frame(width: 26, height: 26)
        case .channel:
            Image(systemName: "square.grid.2x2")
                .font(.callout)
                .foregroundStyle(AppTint.activeColor)
                .frame(width: 26, height: 26)
        }
    }

    /// 点一下候选成员：把输入框里正在写的 `@` 换成完整名字，并继续输入。
    private func insertMention(_ member: RoomMemberRef) {
        guard let query = mentionQuery else { return }
        Haptics.buttonTap()
        mentionText.replaceSubrange(query.range, with: "@\(member.name) ")
        savedNotice = nil
        isMentionFieldFocused = true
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

    /// 选好的图缩成 JPEG，体积小一点，塞进页面也快；一次可以选好几张。
    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data),
                      let jpeg = image.jpegData(compressionQuality: 0.8) else {
                    continue
                }
                addAttachment(
                    RoomAttachment(
                        kind: .image,
                        data: jpeg,
                        filename: "群聊图片-\(attachments.count + 1).jpg",
                        mimeType: "image/jpeg"
                    )
                )
            }
        }
    }

    /// 从「文件」里挑的一样或几样东西，直接读进附件列表。
    private func loadFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            guard let attachment = RoomFileLoader.load(from: url) else { continue }
            addAttachment(attachment)
        }
    }

    private func addAttachment(_ attachment: RoomAttachment) {
        guard !attachments.contains(where: { $0.id == attachment.id }) else { return }
        guard attachments.count < RoomMediaLimits.maxAttachments else {
            savedNotice = "一条消息最多 \(RoomMediaLimits.maxAttachments) 个附件"
            return
        }
        attachments.append(attachment)
        let outcome = AttachmentTextExtractor.extract(
            data: attachment.data,
            filename: attachment.filename,
            mimeType: attachment.mimeType
        )
        if outcome != .notSupported {
            attachmentExtractions[attachment.id] = outcome
            if case .noText = outcome {
                savedNotice = "「\(attachment.filename)」可能是扫描件或加密文件，没能提取文字；发送时会改发原文件。"
            }
        }
    }

    private func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
        attachmentExtractions.removeValue(forKey: id)
    }

    /// 把一张群聊图片附件存到系统相册，只写照片 App，不改附件和账号资料。
    private func saveAttachmentToAlbum(_ attachment: RoomAttachment) {
        guard attachment.isImage else { return }
        Haptics.buttonTap()
        let data = attachment.data
        Task { @MainActor in
            let saved = await AttachmentImageSaver.saveToPhotos(data: data)
            savedNotice = saved ? "已存到相册" : "保存到相册失败，请检查相册权限"
        }
    }

    /// 刚存的图在共享缓存里的那条记录（还没存到本机时是 nil）。
    private func cachedRecord(_ attachment: RoomAttachment) -> RoomSharedAttachment {
        RoomSharedAttachment(
            id: attachment.id,
            threadID: runner.activeThreadID,
            filename: attachment.filename,
            mimeType: attachment.mimeType,
            kind: attachment.kind,
            sizeBytes: attachment.data.count,
            addedAt: Date()
        )
    }

    private func temporaryImageURL(_ attachment: RoomAttachment) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("room-preview-\(attachment.id.uuidString).jpg")
        return (try? attachment.data.write(to: url)) == nil ? nil : url
    }

    /// 把这一整场群聊导出成 Markdown 文件，交给系统分享面板存到「文件」里。
    private func exportMarkdown() {
        let topic = runner.lastTopic
        var turns = runner.turns
        var threadAttachments: [RoomSharedAttachment] = []
        if let threadID = runner.activeThreadID {
            threadAttachments = RoomMediaStore.shared.attachments(threadID: threadID)
            if turns.isEmpty,
               let all = ChatHistoryDatabase.shared.allRoomTurns(threadID: threadID) {
                turns = all
            }
        }
        guard !turns.isEmpty else {
            savedNotice = "还没有可以导出的发言"
            return
        }
        let markdown = RoomMarkdownExporter.markdown(
            topic: topic,
            turns: turns,
            attachments: threadAttachments
        )
        guard let url = RoomMarkdownExporter.writeTemporaryFile(
            topic: topic,
            markdown: markdown
        ) else {
            savedNotice = "没能生成 Markdown 文件"
            return
        }
        shareItem = RoomShareItem(url: url)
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
