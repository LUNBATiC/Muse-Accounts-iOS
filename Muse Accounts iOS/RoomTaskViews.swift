import SwiftUI
import UIKit

/// 任务卡看板：谁在做、做到哪一步，都能在这里改。
struct RoomTaskBoardView: View {
    let threadID: UUID?
    let threadTitle: String
    /// 可以派给谁：账号、外部 AI、渠道。
    let members: [RoomMemberRef]

    @ObservedObject private var store = RoomTaskStore.shared
    @ObservedObject private var automation = RoomAutomation.shared
    @Environment(\.dismiss) private var dismiss

    @State private var isAdding = false
    @State private var newTitle = ""
    @State private var newOwnerID: UUID?

    private var tasks: [RoomTask] {
        store.tasks(threadID: threadID)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if tasks.isEmpty {
                        Text("还没有任务卡")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(RoomTaskStatus.allCases) { status in
                        let grouped = tasks.filter { $0.status == status }
                        if !grouped.isEmpty {
                            taskRows(status: status, tasks: grouped)
                        }
                    }
                } header: {
                    Text(threadTitle.isEmpty ? "这条群聊的任务" : threadTitle)
                } footer: {
                    Text("点一张卡改状态；卡在「进行中」超过 \(automation.settings.stuckAfterMinutes) 分钟、或标成「卡住」，都会算进卡住提醒。任务卡只存在这台手机上。")
                }

                Section {
                    Button {
                        Haptics.buttonTap()
                        isAdding = true
                    } label: {
                        Label("新建任务卡", systemImage: "plus")
                    }
                }
            }
            .navigationTitle("任务卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $isAdding) {
                addSheet
            }
        }
    }

    private func taskRows(status: RoomTaskStatus, tasks: [RoomTask]) -> some View {
        ForEach(tasks) { task in
            Menu {
                ForEach(RoomTaskStatus.allCases) { option in
                    Button {
                        Haptics.buttonTap()
                        store.setStatus(option, for: task.id)
                    } label: {
                        Label(option.title, systemImage: option.glyph)
                    }
                }
                Divider()
                Button(role: .destructive) {
                    store.delete(id: task.id)
                } label: {
                    Label("删除任务卡", systemImage: "trash")
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: status.glyph)
                            .foregroundStyle(status == .stuck ? Color.orange : Color.accentColor)
                        Text(task.title)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        Text(status.title)
                        if !task.ownerName.isEmpty {
                            Text("·")
                            Text(task.ownerName)
                        }
                        if task.isStuck(now: Date(), after: automation.settings.stuckAfterMinutes) {
                            Text("·")
                            Text("卡住了")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.primary)
            .swipeActions {
                Button(role: .destructive) {
                    store.delete(id: task.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private var addSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("任务，一句话说清要做什么", text: $newTitle, axis: .vertical)
                        .lineLimit(1...4)
                } header: {
                    Text("任务")
                }
                Section {
                    Picker("交给", selection: $newOwnerID) {
                        Text("不指定").tag(UUID?.none)
                        ForEach(members) { member in
                            Text(member.name).tag(UUID?.some(member.id))
                        }
                    }
                } header: {
                    Text("负责人")
                } footer: {
                    Text("负责人只是记在任务卡上，不会自动让它去做。")
                }
            }
            .navigationTitle("新建任务卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        resetDraft()
                        isAdding = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        let owner = members.first { $0.id == newOwnerID }
                        store.add(
                            title: newTitle,
                            threadID: threadID,
                            ownerID: owner?.id,
                            ownerName: owner?.name ?? ""
                        )
                        resetDraft()
                        isAdding = false
                    }
                    .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func resetDraft() {
        newTitle = ""
        newOwnerID = nil
    }
}

/// 接力模板：把常用的开场指令和跳数存下来，下次直接套用。
struct RoomRelayTemplatesView: View {
    @ObservedObject private var store = RoomRelayTemplateStore.shared
    @Environment(\.dismiss) private var dismiss

    /// 套用一条模板时带回给设置页。
    var onApply: ((RoomRelayTemplate) -> Void)?

    @State private var editing: RoomRelayTemplate?
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.templates.isEmpty {
                        Text("还没有接力模板")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.templates) { template in
                        Button {
                            onApply?(template)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(template.name)
                                    Spacer(minLength: 0)
                                    Text("最多 \(template.hops) 跳")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if !template.prompt.isEmpty {
                                    Text(template.prompt)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(.primary)
                        .swipeActions(edge: .leading) {
                            Button {
                                editing = template
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                store.delete(id: template.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } footer: {
                    Text(onApply == nil
                        ? "模板只存在这台手机上。"
                        : "点一条就套用它的开场指令和跳数；模板本身不会被改动。")
                }
            }
            .navigationTitle("接力模板")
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
                    .accessibilityLabel("新建模板")
                }
            }
            .sheet(isPresented: $isAdding) {
                RoomRelayTemplateEditor(template: nil, store: store)
            }
            .sheet(item: $editing) { template in
                RoomRelayTemplateEditor(template: template, store: store)
            }
        }
    }
}

/// 新建或修改一条接力模板。
struct RoomRelayTemplateEditor: View {
    let template: RoomRelayTemplate?
    @ObservedObject var store: RoomRelayTemplateStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var prompt = ""
    @State private var hops = 3

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("模板名，例如 周报接力", text: $name)
                } header: {
                    Text("名称")
                }
                Section {
                    TextEditor(text: $prompt)
                        .frame(minHeight: 120)
                } header: {
                    Text("开场指令")
                } footer: {
                    Text("套用时会填进「这次要讨论什么」，也可以留空。")
                }
                Section {
                    Stepper("最多走 \(hops) 跳", value: $hops, in: 1...8)
                } footer: {
                    Text("接力到设定跳数就停下。")
                }
            }
            .navigationTitle(template == nil ? "新建模板" : "编辑模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if var existing = template {
                            existing.name = name
                            existing.prompt = prompt
                            existing.hops = hops
                            store.update(existing)
                        } else {
                            store.add(name: name, prompt: prompt, hops: hops)
                        }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                guard let template else { return }
                name = template.name
                prompt = template.prompt
                hops = template.hops
            }
        }
    }
}

/// 自动化设置：卡住提醒、免打扰时段、定时汇报与是否用内置大脑。
struct RoomAutomationView: View {
    @ObservedObject private var automation = RoomAutomation.shared
    @ObservedObject private var taskStore = RoomTaskStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var settings = RoomAutomation.shared.settings
    @State private var isShowingReport = false
    @State private var isGenerating = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("卡住的任务提醒", isOn: $settings.stuckReminderEnabled)
                    if settings.stuckReminderEnabled {
                        Stepper(
                            "「进行中」超过 \(settings.stuckAfterMinutes) 分钟算卡住",
                            value: $settings.stuckAfterMinutes,
                            in: 5...240,
                            step: 5
                        )
                    }
                } header: {
                    Text("卡住提醒")
                } footer: {
                    Text("同一张任务卡三小时内只提醒一次。提醒走系统的本地通知，只在 App 运行时发出，不做服务器推送。")
                }

                Section {
                    Toggle("免打扰时段", isOn: $settings.quietEnabled)
                    if settings.quietEnabled {
                        minutePicker("从", value: $settings.quietStartMinute)
                        minutePicker("到", value: $settings.quietEndMinute)
                    }
                } header: {
                    Text("免打扰")
                } footer: {
                    Text("免打扰时段里不提醒、也不生成定时汇报，等时段过去再补上。")
                }

                Section {
                    Toggle("每天定时汇报", isOn: $settings.dailyReportEnabled)
                    if settings.dailyReportEnabled {
                        minutePicker("生成时间", value: $settings.dailyReportMinute)
                    }
                    Toggle("请内置大脑来写汇报", isOn: $settings.useBrain)
                    Button {
                        Haptics.buttonTap()
                        isShowingReport = true
                    } label: {
                        Label("现在生成一份汇报", systemImage: "doc.text.magnifyingglass")
                    }
                    if let last = settings.lastReportAt {
                        Text("上次定时汇报：\(AppTimeFormat.relativeFullChinese.localizedString(for: last, relativeTo: Date()))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("每日汇报")
                } footer: {
                    Text(settings.useBrain
                        ? "会用设置里「内置大脑」的地址、模型与 key 调用一次；没填 key 或调用失败时，改用本机整理的版本。"
                        : "汇报在 App 内根据任务卡和最近的群聊整理，不上传任何内容。")
                }

                Section {
                    Text("任务卡 \(taskStore.tasks.count) 张 · 卡住 \(taskStore.stuckTasks(after: settings.stuckAfterMinutes).count) 张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("提醒与汇报都只保存在这台手机上。")
                }
            }
            .navigationTitle("群聊自动化")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        automation.update(settings)
                        dismiss()
                    }
                }
            }
            .onChange(of: settings) { oldValue, newValue in
                automation.update(newValue)
                // 第一次打开定时提醒时顺手问一次通知权限。
                let turnedOn = !oldValue.stuckReminderEnabled && newValue.stuckReminderEnabled
                let reportOn = !oldValue.dailyReportEnabled && newValue.dailyReportEnabled
                if turnedOn || reportOn {
                    Task { _ = await LocalNotices.shared.requestAuthorization() }
                }
            }
            .sheet(isPresented: $isShowingReport) {
                RoomReportView(automation: automation)
            }
        }
    }

    private func minutePicker(_ label: String, value: Binding<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Picker(label, selection: value) {
                ForEach(0..<(24 * 60 / 15), id: \.self) { index in
                    Text(minuteLabel(index * 15)).tag(index * 15)
                }
            }
            .labelsHidden()
        }
    }

    private func minuteLabel(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}

/// 这一份汇报：可以看、复制，也可以重新生成。
struct RoomReportView: View {
    @ObservedObject var automation: RoomAutomation
    @Environment(\.dismiss) private var dismiss
    @State private var isWorking = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if automation.lastReport.isEmpty {
                        Text("还没有生成过汇报")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(automation.lastReport)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let error = automation.lastError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
            .navigationTitle("今日汇报")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = automation.lastReport
                        copied = true
                        Haptics.buttonTap()
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel("复制汇报")
                    .disabled(automation.lastReport.isEmpty)

                    Button {
                        Haptics.buttonTap()
                        isWorking = true
                        Task {
                            await automation.generateReport()
                            isWorking = false
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重新生成")
                }
            }
            .overlay {
                if isWorking {
                    ProgressView()
                        .controlSize(.large)
                }
            }
            .task {
                if automation.lastReport.isEmpty {
                    isWorking = true
                    await automation.generateReport()
                    isWorking = false
                }
            }
        }
    }
}
