import SwiftUI

/// The native “备注模板” sheet: a locally saved list of reusable private note
/// templates, with adding, renaming and swipe-to-delete, closed by Done.
struct NoteTemplatesView: View {
    @ObservedObject var store = NoteTemplateStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingNewTemplatePrompt = false
    @State private var templateToRename: NoteTemplate?
    @State private var draftText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if store.templates.isEmpty {
                        Text("还没有备注模板。点右上角的加号添加一条可复用的私有备注。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.templates) { template in
                            Button {
                                Haptics.buttonTap()
                                draftText = template.text
                                templateToRename = template
                            } label: {
                                Text(template.text)
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.delete(template.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                } footer: {
                    Text("模板只保存在这台设备上，编辑备注时可从模板菜单填入。现在有 \(store.templates.count) 条模板。")
                }
            }
            .navigationTitle("备注模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        draftText = ""
                        isShowingNewTemplatePrompt = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建模板")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .alert("新建模板", isPresented: $isShowingNewTemplatePrompt) {
                TextField("私有备注模板", text: $draftText)
                Button("取消", role: .cancel) {
                    draftText = ""
                }
                Button("添加") {
                    store.add(draftText)
                    draftText = ""
                }
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("模板只保存在这台设备上，现有账号的备注不会改变。")
            }
            .alert(
                "重命名模板",
                isPresented: Binding(
                    get: { templateToRename != nil },
                    set: { isPresented in
                        if !isPresented {
                            templateToRename = nil
                            draftText = ""
                        }
                    }
                )
            ) {
                TextField("私有备注模板", text: $draftText)
                Button("取消", role: .cancel) {
                    templateToRename = nil
                    draftText = ""
                }
                Button("保存") {
                    if let templateToRename {
                        store.update(templateToRename.id, text: draftText)
                    }
                    templateToRename = nil
                    draftText = ""
                }
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("只会修改这条模板，现有账号的备注不会改变。")
            }
        }
    }
}
