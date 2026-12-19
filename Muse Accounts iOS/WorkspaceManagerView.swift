import SwiftUI

struct WorkspaceManagerView: View {
    @ObservedObject var store: ProfileStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("muse-accounts:ios:group-order:v1") private var storedGroupOrder = "[]"
    @State private var groupToRename: String?
    @State private var renamedGroupName = ""
    @State private var groupPendingDeletion: String?
    @State private var arrangedGroups: [String] = []
    @State private var searchText = ""

    private var groups: [String] {
        let all = Array(Set(store.profiles.map(\.group).filter { !$0.isEmpty }))
        let saved = (try? JSONDecoder().decode([String].self, from: Data(storedGroupOrder.utf8))) ?? []
        return all.sorted { first, second in
            let firstIndex = saved.firstIndex(of: first)
            let secondIndex = saved.firstIndex(of: second)
            switch (firstIndex, secondIndex) {
            case let (.some(a), .some(b)):
                return a < b
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return first.localizedStandardCompare(second) == .orderedAscending
            }
        }
    }

    /// The groups the search field lets through, in the same order.
    private var filteredGroups: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return groups }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return groups.filter { $0.range(of: query, options: options) != nil }
    }

    private func saveOrder(_ names: [String]) {
        guard let data = try? JSONEncoder().encode(names),
              let text = String(data: data, encoding: .utf8) else { return }
        storedGroupOrder = text
    }

    private var renameAlertIsPresented: Binding<Bool> {
        Binding(
            get: { groupToRename != nil },
            set: { isPresented in
                if !isPresented {
                    groupToRename = nil
                }
            }
        )
    }

    private var deleteConfirmationIsPresented: Binding<Bool> {
        Binding(
            get: { groupPendingDeletion != nil },
            set: { isPresented in
                if !isPresented {
                    groupPendingDeletion = nil
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if groups.isEmpty {
                    ContentUnavailableView(
                        "暂无工作区",
                        systemImage: "folder",
                        description: Text("在账号资料中填写工作区名称后，可在这里统一管理。")
                    )
                } else if filteredGroups.isEmpty {
                    ContentUnavailableView(
                        "没有匹配的工作区",
                        systemImage: "magnifyingglass",
                        description: Text("换一个词试试。")
                    )
                } else {
                    Section("工作区") {
                        ForEach(filteredGroups, id: \.self) { group in
                            HStack {
                                Label(group, systemImage: "folder")
                                    .lineLimit(1)

                                Spacer(minLength: 12)

                                Button {
                                    groupToRename = group
                                    renamedGroupName = group
                                } label: {
                                    Image(systemName: "pencil")
                                        .frame(width: 36, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("重命名\(group)")

                                Button(role: .destructive) {
                                    groupPendingDeletion = group
                                } label: {
                                    Image(systemName: "trash")
                                        .frame(width: 36, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("删除\(group)")
                            }
                            .padding(.vertical, 2)
                        }
                        .onMove { source, destination in
                            // Moving is only allowed when the search field is empty,
                            // otherwise the filtered list would produce an invalid order.
                            guard searchText.isEmpty else { return }
                            var order = groups
                            order.move(fromOffsets: source, toOffset: destination)
                            saveOrder(order)
                        }
                    }

                    Section {
                        Text("重命名会更新该工作区内的所有账号。删除只会取消工作区，不会删除账号资料或 Muse 会话。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("工作区管理")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索工作区")
            .overlay(alignment: .top) {
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("\(filteredGroups.count) 个匹配")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            .onDisappear {
                searchText = ""
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重命名工作区", isPresented: renameAlertIsPresented) {
                TextField("工作区名称", text: $renamedGroupName)
                Button("取消", role: .cancel) {
                    groupToRename = nil
                }
                Button("保存") {
                    if let groupToRename {
                        let newName = renamedGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !newName.isEmpty, newName != groupToRename {
                            var saved = (try? JSONDecoder().decode([String].self, from: Data(storedGroupOrder.utf8))) ?? []
                            if let index = saved.firstIndex(of: groupToRename) {
                                saved[index] = newName
                                saveOrder(saved)
                            }
                        }
                        store.renameGroup(groupToRename, to: renamedGroupName)
                    }
                    groupToRename = nil
                }
                .disabled(renamedGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("新名称会应用到该工作区的所有账号。")
            }
            .confirmationDialog(
                "删除工作区“\(groupPendingDeletion ?? "")”？",
                isPresented: deleteConfirmationIsPresented,
                titleVisibility: .visible
            ) {
                Button("删除工作区", role: .destructive) {
                    if let groupPendingDeletion {
                        store.deleteGroup(groupPendingDeletion)
                    }
                    groupPendingDeletion = nil
                }
                Button("取消", role: .cancel) {
                    groupPendingDeletion = nil
                }
            } message: {
                Text("该工作区中的账号会保留，但会变为未分组。")
            }
        }
    }
}
