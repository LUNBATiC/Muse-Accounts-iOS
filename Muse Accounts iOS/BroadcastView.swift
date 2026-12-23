import SwiftUI
import UIKit

/// 一键群发：选账号、写一句话，同时发给所有选中的账号，逐个显示结果。
struct BroadcastView: View {
    @ObservedObject var store: ProfileStore
    @ObservedObject private var center = BroadcastCenter.shared
    /// 从某一条结果跳到那个账号的直连聊天。
    var onOpenChat: (UUID) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss

    @State private var prompt = ""
    @State private var selectedIDs: Set<UUID> = []
    @State private var notice = ""
    @State private var confirmStop = false

    private var candidates: [MuseProfile] {
        BroadcastCenter.eligible(store.profiles)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var selectedProfiles: [MuseProfile] {
        candidates.filter { selectedIDs.contains($0.id) }
    }

    private var needsLoginCount: Int {
        selectedProfiles.filter(\.needsReLogin).count
    }

    var body: some View {
        NavigationStack {
            Form {
                composingSection
                accountsSection
                if !center.entries.isEmpty {
                    resultsSection
                }
            }
            .navigationTitle("一键群发")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .disabled(center.isRunning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if center.isRunning {
                        Button("停止", role: .destructive) { confirmStop = true }
                    } else {
                        Button("发送") { start() }
                            .disabled(!canStart)
                    }
                }
            }
            .confirmationDialog(
                "停止这次群发？",
                isPresented: $confirmStop,
                titleVisibility: .visible
            ) {
                Button("停止", role: .destructive) { center.stop() }
                Button("继续发送", role: .cancel) {}
            } message: {
                Text("已经发出去的不会撤回，还没开始的账号直接结束。")
            }
            .onAppear {
                if selectedIDs.isEmpty {
                    selectedIDs = Set(candidates.filter { !$0.needsReLogin }.map(\.id))
                }
            }
        }
    }

    // MARK: 提示词

    private var composingSection: some View {
        Section {
            TextEditor(text: $prompt)
                .frame(minHeight: 96)
                .overlay(alignment: .topLeading) {
                    if prompt.isEmpty {
                        Text("要同时发给这些账号的话…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .disabled(center.isRunning)
            HStack(spacing: 12) {
                Menu {
                    if center.presets.isEmpty {
                        Text("还没有保存的提示词")
                    } else {
                        ForEach(center.presets) { preset in
                            Button(preset.text) { prompt = preset.text }
                        }
                        Divider()
                        ForEach(center.presets) { preset in
                            Button("删除「\(preset.text.prefix(8))…」", role: .destructive) {
                                center.removePreset(preset.id)
                            }
                        }
                    }
                } label: {
                    Label("常用提示词", systemImage: "text.badge.plus")
                        .font(.footnote)
                }
                .disabled(center.isRunning)
                Spacer()
                Button {
                    center.addPreset(prompt)
                    notice = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "先写一句再保存"
                        : "已存为常用提示词"
                } label: {
                    Label("存为常用", systemImage: "bookmark")
                        .font(.footnote)
                }
                .disabled(center.isRunning)
            }
        } header: {
            Text("提示词")
        } footer: {
            if !notice.isEmpty {
                Text(notice)
            } else {
                Text("这条提示词会分别发给下面勾选的每个账号，各自回各自的，不会互相看到。")
            }
        }
    }

    // MARK: 账号

    private var accountsSection: some View {
        Section {
            ForEach(candidates) { profile in
                Button {
                    toggle(profile.id)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: selectedIDs.contains(profile.id)
                            ? "checkmark.circle.fill"
                            : "circle")
                            .foregroundStyle(selectedIDs.contains(profile.id) ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name)
                                .foregroundStyle(.primary)
                            if profile.needsReLogin {
                                Text("需重新登录")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        if let quota = profile.quotaText, !quota.isEmpty {
                            Text(quota)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: 120, alignment: .trailing)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(center.isRunning)
            }
        } header: {
            HStack {
                Text("发给 \(selectedIDs.count) / \(candidates.count) 个账号")
                Spacer()
                Button(allSelected ? "全不选" : "全选") {
                    selectedIDs = allSelected ? [] : Set(candidates.map(\.id))
                }
                .font(.caption)
                .disabled(center.isRunning || candidates.isEmpty)
            }
        } footer: {
            if candidates.isEmpty {
                Text("还没有可群发的账号：先添加 Muse、Hark、Cue、小豆 或 Dot 账号。")
            } else if needsLoginCount > 0 {
                Text("所选里有 \(needsLoginCount) 个账号标着需重新登录，它们很可能发不出去。")
            } else {
                Text("群发只走各账号自己的直连通道，不改动账号资料与原来的会话；失败只记在这一个账号上。")
            }
        }
    }

    private var allSelected: Bool {
        !candidates.isEmpty && selectedIDs.count == candidates.count
    }

    private func toggle(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
        Haptics.buttonTap()
    }

    // MARK: 结果

    private var resultsSection: some View {
        Section {
            ForEach(center.entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(entry.name)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        statusLabel(entry.status)
                    }
                    switch entry.status {
                    case .done(let text):
                        if !text.isEmpty {
                            Text(text)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                        }
                        HStack(spacing: 12) {
                            Button("复制回复") {
                                UIPasteboard.general.string = text
                                Haptics.buttonTap()
                                notice = "已复制 \(entry.name) 的回复"
                            }
                            .font(.caption)
                            Button("打开对话") { onOpenChat(entry.id) }
                                .font(.caption)
                        }
                    case .sending(let partial):
                        if !partial.isEmpty {
                            Text(partial)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    case .failed, .waiting:
                        EmptyView()
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            HStack {
                Text("结果 \(center.finishedCount) / \(center.entries.count)")
                Spacer()
                if center.failureCount > 0 {
                    Text("\(center.failureCount) 个失败")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func statusLabel(_ status: BroadcastCenter.Status) -> some View {
        Group {
            switch status {
            case .waiting:
                Text("等待")
                    .foregroundStyle(.secondary)
            case .sending:
                Label("发送中", systemImage: "arrow.up.circle")
                    .foregroundStyle(Color.accentColor)
            case .done:
                Label("已回复", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message.isEmpty ? "失败" : message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
        .font(.caption)
    }

    // MARK: 动作

    private var canStart: Bool {
        !center.isRunning
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !selectedIDs.isEmpty
    }

    private func start() {
        notice = ""
        let profiles = selectedProfiles
        guard center.start(prompt: prompt, profiles: profiles, store: store) else {
            notice = "请先写上要发送的内容，并至少选一个账号。"
            return
        }
        Haptics.buttonTap()
    }
}
