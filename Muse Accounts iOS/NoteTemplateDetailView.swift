import SwiftUI

/// The native “模板详情” sheet: the accounts whose private note matches one
/// saved template exactly. Opening a row only opens that account; templates,
/// account notes and Muse sessions stay as they are.
struct NoteTemplateDetailView: View {
    let template: NoteTemplate
    let profiles: [MuseProfile]
    let onOpenAccount: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(template.text)
                        .font(.body)
                    Text("有 \(profiles.count) 个账号的备注与这条模板完全相同。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("模板文字")
                }

                Section {
                    if profiles.isEmpty {
                        Text("还没有账号使用这条模板。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(profiles) { profile in
                            Button {
                                dismiss()
                                onOpenAccount(profile.id)
                            } label: {
                                HStack(spacing: 12) {
                                    ProfileAvatarView(
                                        name: profile.name,
                                        imageData: profile.avatarData,
                                        size: 32
                                    )
                                    Text(profile.name)
                                        .foregroundStyle(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } footer: {
                    Text("只列出备注文字与模板完全相同的账号；打开账号不会改动模板、备注或 Muse 会话。")
                }
            }
            .navigationTitle("模板详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}
