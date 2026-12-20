import SwiftUI

/// 多 AI 群聊：选几个账号，各自在自己的会话里围绕一个题目轮流发言。
struct RoomView: View {
    let profiles: [MuseProfile]

    @Environment(\.dismiss) private var dismiss
    @StateObject private var runner = MuseRoomRunner()
    @State private var topic = ""
    @State private var selectedIDs: Set<UUID> = []
    @State private var rounds = 3
    /// 选定的指挥官；选了它就走派活流程。
    @State private var dispatcherID: UUID?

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
                    Button(runner.phase == .idle ? "关闭" : "完成") {
                        runner.stop()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if runner.phase == .running {
                        Button("停止", role: .destructive) { runner.stop() }
                    }
                }
            }
            .onAppear {
                if selectedIDs.isEmpty {
                    selectedIDs = Set(profiles.prefix(2).map(\.id))
                }
            }
        }
    }

    // MARK: 设置

    private var setupForm: some View {
        Form {
            Section {
                TextEditor(text: $topic)
                    .frame(minHeight: 90)
            } header: {
                Text("这次要讨论什么")
            } footer: {
                Text("写在群里要让每个成员回答的题目或任务。")
            }

            Section {
                if profiles.isEmpty {
                    Text("还没有账号")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(profiles) { profile in
                        Button {
                            toggle(profile.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                    Text(profile.siteHost)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedIDs.contains(profile.id) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            } header: {
                Text("参加群聊的账号（至少两个）")
            } footer: {
                Text("每个账号都在自己已登录的页面里发言，账号之间不会互相登录。开始前它们各自打开的聊天页会被钉住，中途不会被回收。")
            }

            Section {
                Stepper("轮数：\(rounds)", value: $rounds, in: 1...10)
            } footer: {
                Text("每一轮由每个账号各说一次，后说的人能看到前面这一轮和上一轮的发言。")
            }

            Section {
                Picker("指挥官", selection: $dispatcherID) {
                    Text("不派活，轮流发言").tag(UUID?.none)
                    ForEach(selectedProfiles) { profile in
                        Text(profile.name).tag(UUID?.some(profile.id))
                    }
                }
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
                }
            }

            Section {
                Button {
                    runner.start(
                        participants: selectedProfiles,
                        topic: topic,
                        maxRounds: rounds,
                        dispatcher: selectedProfiles.first { $0.id == dispatcherID }
                    )
                } label: {
                    Label("开始群聊", systemImage: "person.3.fill")
                }
                .disabled(selectedProfiles.count < 2
                    || topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("只能在没有被网站挡住的情况下自动发言：需要验证码、二次确认或者页面结构变了时，会在记录里标出来，不会假装成功。")
            }
        }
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
                        ForEach(runner.turns) { turn in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(turn.name)
                                        .font(.caption.weight(.semibold))
                                    Text("第 \(turn.round) 轮")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(turn.text)
                                    .font(.callout)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .id(turn.id)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("room-bottom")
                    }
                    .padding(16)
                }
                .onChange(of: runner.turns.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("room-bottom", anchor: .bottom)
                    }
                }
            }

            if runner.phase != .running {
                Button {
                    runner.start(
                        participants: selectedProfiles,
                        topic: topic,
                        maxRounds: rounds,
                        dispatcher: selectedProfiles.first { $0.id == dispatcherID }
                    )
                } label: {
                    Label("再来一局", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(16)
                .disabled(selectedProfiles.count < 2)
            }
        }
    }

    private func toggle(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }
}
