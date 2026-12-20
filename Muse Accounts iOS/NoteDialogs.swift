import SwiftUI

/// The "编辑 <账号> 的备注" prompt for one account's private note. Saving writes
/// only that account's note; cancelling or an empty text leaves it as it is.
/// A saved note template can be picked to fill the field before saving.
struct EditNoteAlert: ViewModifier {
    @Binding var profile: MuseProfile?
    @Binding var noteText: String
    let onSave: (MuseProfile, String) -> Void

    @ObservedObject private var templates = NoteTemplateStore.shared
    @State private var isShowingTemplatePicker = false
    @State private var pendingProfile: MuseProfile?

    func body(content: Content) -> some View {
        content
            .alert(
                "编辑 \(profile?.name ?? "") 的备注",
                isPresented: Binding(
                    get: { profile != nil },
                    set: { isPresented in
                        if !isPresented {
                            profile = nil
                            noteText = ""
                        }
                    }
                )
            ) {
                TextField("私有备注", text: $noteText)
                if !templates.templates.isEmpty {
                    Button("套用模板") {
                        pendingProfile = profile
                        profile = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            isShowingTemplatePicker = true
                        }
                    }
                }
                Button("取消", role: .cancel) {
                    profile = nil
                    noteText = ""
                }
                Button("保存") {
                    if let profile {
                        onSave(profile, noteText)
                    }
                    self.profile = nil
                    noteText = ""
                }
                .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("只会修改该账号保存的私有备注；名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留，留空不会改动备注。")
            }
            .confirmationDialog(
                "选择备注模板",
                isPresented: $isShowingTemplatePicker,
                titleVisibility: .visible
            ) {
                ForEach(templates.templates) { template in
                    Button(template.text) {
                        noteText = template.text
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            profile = pendingProfile
                            pendingProfile = nil
                        }
                    }
                }
                Button("取消", role: .cancel) {
                    pendingProfile = nil
                    noteText = ""
                }
            } message: {
                Text("选中模板只会填入输入框，确认保存前不会改动已保存的备注。")
            }
    }
}

/// The "设置所选账号的备注" prompt: one private note applied to every selected
/// account. Only confirming applies it; cancelling changes nothing.
struct BatchNoteAlert: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var noteText: String
    let selectionCount: Int
    let onApply: () -> Void

    @ObservedObject private var templates = NoteTemplateStore.shared
    @State private var isShowingTemplatePicker = false

    func body(content: Content) -> some View {
        content
            .alert("设置所选账号的备注", isPresented: $isPresented) {
                TextField("私有备注", text: $noteText)
                if !templates.templates.isEmpty {
                    Button("套用模板") {
                        isPresented = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            isShowingTemplatePicker = true
                        }
                    }
                }
                Button("取消", role: .cancel) {
                    noteText = ""
                }
                Button("设置") {
                    onApply()
                }
                .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("将所选的 \(selectionCount) 个账号设为同一条私有备注；名称、工作区、收藏、头像、置顶状态、归档状态、消息预览、最近访问页面、最近打开时间和 Muse 会话都会保留。")
            }
            .confirmationDialog(
                "选择备注模板",
                isPresented: $isShowingTemplatePicker,
                titleVisibility: .visible
            ) {
                ForEach(templates.templates) { template in
                    Button(template.text) {
                        noteText = template.text
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            isPresented = true
                        }
                    }
                }
                Button("取消", role: .cancel) {
                    noteText = ""
                }
            } message: {
                Text("选中模板只会填入输入框，确认设置前不会改动已保存的备注。")
            }
    }
}
