import SwiftUI
import UIKit

/// The native “模板详情” sheet: the accounts whose private note matches one
/// saved template exactly. Opening a row only opens that account; templates,
/// account notes and Muse sessions stay as they are.
struct NoteTemplateDetailView: View {
    let template: NoteTemplate
    let profiles: [MuseProfile]
    let onOpenAccount: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isShowingCopiedNotice = false
    @State private var copiedNoticeToken: UUID?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(template.text)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            copyTemplateText()
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("复制模板文字")
                    }
                    if isShowingCopiedNotice {
                        Text("已复制模板文字")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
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

    /// Copies the template's text to the clipboard and shows a short notice.
    private func copyTemplateText() {
        UIPasteboard.general.string = template.text
        Haptics.buttonTap()
        let token = UUID()
        copiedNoticeToken = token
        withAnimation {
            isShowingCopiedNotice = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard copiedNoticeToken == token else { return }
            copiedNoticeToken = nil
            withAnimation {
                isShowingCopiedNotice = false
            }
        }
    }
}
