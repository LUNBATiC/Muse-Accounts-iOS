import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    @State private var isShowingCopiedAccountsNotice = false
    @State private var copiedAccountsToken: UUID?
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var isExporting = false
    @State private var isShowingShareSheet = false
    @State private var isShowingTemplateShareSheet = false
    @State private var templateExportDocument = VisitedPagesTextDocument()
    @State private var isExportingTemplate = false
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索账号名称", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("清空搜索")
                        }
                    }
                } footer: {
                    if isSearching {
                        Text("匹配 \(filteredProfiles.count) 个账号（共 \(profiles.count) 个）。搜索只影响列表显示，模板、账号备注和 Muse 会话不会改变。")
                    }
                }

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
                    } else if filteredProfiles.isEmpty {
                        Text("没有找到匹配的账号。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredProfiles) { profile in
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
                    if isShowingCopiedAccountsNotice {
                        Text("已复制 \(filteredProfiles.count) 个匹配账号")
                    } else {
                        Text("只列出备注文字与模板完全相同的账号；打开账号不会改动模板、备注或 Muse 会话。")
                    }
                }
            }
            .navigationTitle("模板详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exportDocument = VisitedPagesTextDocument(text: accountsExportText)
                        isExporting = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(profiles.isEmpty)
                    .accessibilityLabel("导出使用这条模板的账号")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        copyMatchedAccounts()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .disabled(filteredProfiles.isEmpty)
                    .accessibilityLabel("复制使用这条模板的账号")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        templateExportDocument = VisitedPagesTextDocument(text: templateShareText)
                        isExportingTemplate = true
                    } label: {
                        Image(systemName: "arrow.up.doc")
                    }
                    .disabled(profiles.isEmpty)
                    .accessibilityLabel("导出模板文字")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(filteredProfiles.isEmpty)
                    .accessibilityLabel("分享使用这条模板的账号")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingTemplateShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up.on.square")
                    }
                    .disabled(profiles.isEmpty)
                    .accessibilityLabel("分享模板文字")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $isShowingShareSheet) {
                ActivityShareSheet(items: [accountsShareText])
            }
            .sheet(isPresented: $isShowingTemplateShareSheet) {
                ActivityShareSheet(items: [templateShareText])
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: "Muse-Accounts-模板详情账号"
            ) { _ in }
            .fileExporter(
                isPresented: $isExportingTemplate,
                document: templateExportDocument,
                contentType: .plainText,
                defaultFilename: templateExportFilename
            ) { _ in }
        }
    }

    /// A suggested file name that carries the opening words of the template.
    private var templateExportFilename: String {
        let prefix = flattened(String(template.text.prefix(12)))
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? "Muse-Accounts-模板文字" : "Muse-Accounts-模板-\(prefix)"
    }

    /// True while the search narrows the matched accounts.
    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The matched accounts shown: narrowed by account name when searching,
    /// keeping their original order.
    private var filteredProfiles: [MuseProfile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return profiles }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return profiles.filter { $0.name.range(of: query, options: options) != nil }
    }

    /// The template's text with how many accounts' notes use it.
    private var templateShareText: String {
        "模板文字：\(template.text)\n有 \(profiles.count) 个账号使用这条模板"
    }

    /// One line per matched account: its name and the note matching the template.
    private var accountsExportText: String {
        accountLines(profiles)
    }

    /// One line per shown account: its name and the note matching the template.
    private var accountsShareText: String {
        accountLines(filteredProfiles)
    }

    private func accountLines(_ accounts: [MuseProfile]) -> String {
        accounts.map { profile in
            let name = flattened(profile.name)
            let note = flattened(profile.note.trimmingCharacters(in: .whitespacesAndNewlines))
            return "\(name)｜\(note)"
        }
        .joined(separator: "\n")
    }

    /// Keeps one exported line per account even with line breaks inside.
    private func flattened(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// Copies the shown accounts to the clipboard and shows a short notice.
    private func copyMatchedAccounts() {
        guard !filteredProfiles.isEmpty else { return }
        UIPasteboard.general.string = accountsShareText
        Haptics.buttonTap()
        let token = UUID()
        copiedAccountsToken = token
        withAnimation {
            isShowingCopiedAccountsNotice = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard copiedAccountsToken == token else { return }
            copiedAccountsToken = nil
            withAnimation {
                isShowingCopiedAccountsNotice = false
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
