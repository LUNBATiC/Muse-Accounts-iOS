import SwiftUI

/// 选择哪些账号跟着云同步走：没勾选的账号只留在这台手机上。
struct SyncScopeView: View {
    let profiles: [MuseProfile]

    @AppStorage(SyncScope.storageKey) private var scopeRaw = ""

    private var selectedIDs: Set<UUID> { SyncScope.ids(from: scopeRaw) }
    private var isLimited: Bool { !scopeRaw.isEmpty }

    var body: some View {
        List {
            Section {
                choiceRow(title: "全部账号", isOn: !isLimited) {
                    scopeRaw = ""
                }
                choiceRow(title: "只同步勾选的账号", isOn: isLimited) {
                    scopeRaw = SyncScope.raw(from: Set(profiles.map(\.id)))
                }
            } footer: {
                Text("选好后云端只保存这些账号。没勾选的账号留在这台手机上，从云端恢复时也不会被删掉。")
            }

            if isLimited {
                Section("要同步的账号") {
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
                                        if !profile.group.isEmpty {
                                            Text(profile.group)
                                                .font(.caption)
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
                        }
                    }
                }
            }
        }
        .navigationTitle("同步范围")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choiceRow(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if isOn {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    /// 最后一个勾选不能被取消，否则「只同步这几个」会变成空集。
    private func toggle(_ id: UUID) {
        var ids = selectedIDs
        if ids.contains(id) {
            guard ids.count > 1 else { return }
            ids.remove(id)
        } else {
            ids.insert(id)
        }
        scopeRaw = SyncScope.raw(from: ids)
    }
}
