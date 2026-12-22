import SwiftUI

/// 一位成员的角色编辑：角色名、角色提示、从技能库套用，以及 Cue 账号的角色绑定。
struct RoomRoleEditor: View {
    let profile: MuseProfile
    @ObservedObject var skillStore: RoomSkillStore
    let initial: RoomMemberRole?
    let onSave: (RoomMemberRole?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var prompt = ""
    @State private var skillID: String?
    @State private var cueAgentUID: String?
    @State private var cueAgentName: String?
    @State private var cueAgentPrompt: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("角色名，例如 批判者", text: $title)
                } header: {
                    Text("角色")
                } footer: {
                    Text("角色名会显示在成员的发言标签上，也会写进发给它的提示。")
                }

                Section {
                    TextEditor(text: $prompt)
                        .frame(minHeight: 120)
                } header: {
                    Text("角色提示")
                } footer: {
                    Text("这段文字会追加在发给「\(profile.name)」的每条提示里；不填就是普通发言。")
                }

                if !skillStore.skills.isEmpty {
                    Section {
                        Menu {
                            ForEach(skillStore.skills) { skill in
                                Button(skill.name) {
                                    title = skill.name
                                    prompt = skill.guidance
                                    skillID = skill.id
                                }
                            }
                        } label: {
                            Label("从技能库套用", systemImage: "sparkles")
                        }
                    } footer: {
                        Text("套用只会填进输入框，点 Done 之前不会保存，也不会改动技能库本身。")
                    }
                }

                if !profile.cueAgents.isEmpty {
                    Section {
                        Picker("Cue 角色", selection: $cueAgentUID) {
                            Text("不绑定").tag(String?.none)
                            ForEach(profile.cueAgents) { agent in
                                Text(agent.name).tag(String?.some(agent.agentUID))
                            }
                        }
                    } header: {
                        Text("Cue 角色绑定")
                    } footer: {
                        Text("绑定后，这个 Cue 角色的名字和它的角色说明会一起写进提示；只影响发给它的文字，不改账号里选中的 Agent。")
                    }
                    .onChange(of: cueAgentUID) { _, newValue in
                        let agent = profile.cueAgents.first { $0.agentUID == newValue }
                        cueAgentName = agent?.name
                        cueAgentPrompt = agent?.rolePrompt
                    }
                }

                if initial != nil {
                    Section {
                        Button("清除角色", role: .destructive) {
                            onSave(nil)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(profile.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let role = RoomMemberRole(
                            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                            skillID: skillID,
                            cueAgentUID: cueAgentUID,
                            cueAgentName: cueAgentName,
                            cueAgentPrompt: cueAgentPrompt
                        )
                        onSave(role.isEmpty ? nil : role)
                        dismiss()
                    }
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let initial else { return }
        title = initial.title
        prompt = initial.prompt
        skillID = initial.skillID
        cueAgentUID = initial.cueAgentUID
        cueAgentName = initial.cueAgentName
        cueAgentPrompt = initial.cueAgentPrompt
    }
}

/// 共享技能库：存在本机的一小组角色说明，群聊里可以随时指派给成员。
struct RoomSkillLibraryView: View {
    @ObservedObject var store: RoomSkillStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing: RoomSkill?
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.skills.isEmpty {
                        Text("还没有技能，点右上角加一条")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.skills) { skill in
                        Button {
                            editing = skill
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(skill.name)
                                    .lineLimit(1)
                                if !skill.guidance.isEmpty {
                                    Text(skill.guidance)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(.primary)
                        .swipeActions {
                            Button(role: .destructive) {
                                store.delete(id: skill.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } footer: {
                    Text("技能只保存角色说明，不会写进任何账号；点一条可以改名或改提示。")
                }
            }
            .navigationTitle("共享技能库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isAdding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建技能")
                }
            }
            .sheet(isPresented: $isAdding) {
                RoomSkillEditor(skill: nil, store: store)
            }
            .sheet(item: $editing) { skill in
                RoomSkillEditor(skill: skill, store: store)
            }
        }
    }
}

/// 新建或修改一条技能。
struct RoomSkillEditor: View {
    let skill: RoomSkill?
    @ObservedObject var store: RoomSkillStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var guidance = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("技能名，例如 批判者", text: $name)
                } header: {
                    Text("名称")
                }
                Section {
                    TextEditor(text: $guidance)
                        .frame(minHeight: 140)
                } header: {
                    Text("角色说明")
                } footer: {
                    Text("会追加在套用这条技能的成员每条提示里。")
                }
            }
            .navigationTitle(skill == nil ? "新建技能" : "编辑技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if var existing = skill {
                            existing.name = name
                            existing.guidance = guidance
                            store.update(existing)
                        } else {
                            store.add(name: name, guidance: guidance)
                        }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                guard let skill else { return }
                name = skill.name
                guidance = skill.guidance
            }
        }
    }
}

/// 新建或修改一个外部 AI 成员：地址、模型、密钥与是否支持识图。
struct RoomAIEditor: View {
    let member: RoomExternalAI?
    @ObservedObject var store: RoomAIStore
    /// 保存成功时带回这条成员；取消或删除时为 nil。
    let onFinish: (RoomExternalAI?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var baseURL = "https://api.openai.com/v1"
    @State private var model = "gpt-4o-mini"
    @State private var supportsVision = true
    @State private var apiKey = ""
    @State private var hasStoredKey = false

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名字，例如 评审助手", text: $name)
                } header: {
                    Text("名称")
                } footer: {
                    Text("这个名字会显示在群聊的发言标签上，也可以被 @ 点名。")
                }

                Section {
                    TextField("https://api.openai.com/v1", text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("模型，例如 gpt-4o-mini", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("接口")
                } footer: {
                    Text("填 OpenAI 兼容的地址（末尾不用带 /chat/completions）。")
                }

                Section {
                    SecureField(hasStoredKey ? "已保存，留空则不修改" : "sk-…", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("密钥")
                } footer: {
                    Text("密钥只保存在本机钥匙串里，不会写进任何明文文件，也不会发给别的成员。")
                }

                Section {
                    Toggle("支持识图", isOn: $supportsVision)
                } footer: {
                    Text("打开后，群聊里附的图会以图片形式一起发过去；不打开就只发文字。")
                }

                if member != nil {
                    Section {
                        Button("删除这条外部 AI", role: .destructive) {
                            if let member {
                                store.delete(id: member.id)
                            }
                            onFinish(nil)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(member == nil ? "添加外部 AI" : "编辑外部 AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let member else { return }
        name = member.name
        baseURL = member.baseURL
        model = member.model
        supportsVision = member.supportsVision
        hasStoredKey = store.hasKey(for: member.id)
    }

    private func save() {
        if var existing = member {
            existing.name = name
            existing.baseURL = baseURL
            existing.model = model
            existing.supportsVision = supportsVision
            store.update(existing, apiKey: apiKey)
            onFinish(existing)
        } else {
            let added = store.add(
                name: name,
                baseURL: baseURL,
                model: model,
                supportsVision: supportsVision,
                apiKey: apiKey
            )
            onFinish(added)
        }
        dismiss()
    }
}

/// 查看与整理这场群聊的共享上下文：跨成员开关、续聊结论、哪些发言参与后续提示。
struct RoomContextView: View {
    @ObservedObject var runner: MuseRoomRunner

    @Environment(\.dismiss) private var dismiss
    @State private var conclusions = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("跨成员上下文", isOn: Binding(
                        get: { runner.sharedContext.sharesContext },
                        set: { runner.setSharesContext($0) }
                    ))
                } footer: {
                    Text("关掉后每位成员只看得到自己之前的发言，看不到同伴的；角色的分工还在。")
                }

                Section {
                    TextEditor(text: $conclusions)
                        .frame(minHeight: 90)
                        .onChange(of: conclusions) { _, newValue in
                            runner.setConclusions(newValue)
                        }
                    Button {
                        if let last = runner.turns.last {
                            conclusions = last.text
                            runner.setConclusions(last.text)
                        }
                    } label: {
                        Label("用最后一条发言当结论", systemImage: "arrow.up.to.line")
                    }
                    .disabled(runner.turns.last == nil || runner.phase == .running)
                } header: {
                    Text("续聊结论")
                } footer: {
                    Text("这段结论会一直带在提示最前面，重启或续聊都不会丢。写在这里只影响后续的提示。")
                }

                Section {
                    if runner.turns.isEmpty {
                        Text("还没有发言可以整理")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(runner.turns) { turn in
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(turn.name) · 第 \(turn.round) 轮")
                                        .font(.caption.weight(.semibold))
                                    Text(turn.text)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                                Toggle("", isOn: Binding(
                                    get: { !runner.sharedContext.isHidden(turn.id) },
                                    set: { runner.setTurnIncluded(turn.id, included: $0) }
                                ))
                                .labelsHidden()
                            }
                        }
                    }
                } header: {
                    Text("参与上下文的发言")
                } footer: {
                    Text("关掉的发言仍然留在记录里，只是不再出现在发给成员的提示中。")
                }
            }
            .navigationTitle("共享上下文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("全部恢复") {
                        runner.includeAllTurns()
                    }
                    .disabled(runner.sharedContext.hiddenTurnIDs.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                conclusions = runner.sharedContext.conclusions
            }
        }
    }
}
