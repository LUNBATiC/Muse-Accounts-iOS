import SwiftUI

struct ProfileEditorView: View {
    let profile: MuseProfile?
    let onSave: (String, String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var note: String
    @State private var group: String

    init(profile: MuseProfile?, onSave: @escaping (String, String, String) -> Void) {
        self.profile = profile
        self.onSave = onSave
        _name = State(initialValue: profile?.name ?? "")
        _note = State(initialValue: profile?.note ?? "")
        _group = State(initialValue: profile?.group ?? "")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("账号") {
                    TextField("账号名称", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                Section("工作区") {
                    TextField("可选，例如：个人或团队", text: $group)
                        .textInputAutocapitalization(.words)
                }

                Section("备注") {
                    TextEditor(text: $note)
                        .frame(minHeight: 90)
                }
            }
            .navigationTitle(profile == nil ? "添加账号" : "编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(trimmedName, note, group)
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty)
                }
            }
        }
    }
}
