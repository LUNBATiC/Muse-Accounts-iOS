import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The native “模板使用情况” sheet: how many accounts' private notes match each
/// saved template, busiest first. Opening a row shows those accounts; templates,
/// account notes and Muse sessions stay as they are.
struct NoteTemplateUsageView: View {
    @ObservedObject private var store = NoteTemplateStore.shared
    let profiles: [MuseProfile]
    let onOpenAccount: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var templateForDetail: NoteTemplate?
    @State private var searchText = ""
    @AppStorage(NoteTemplateUsageScope.storageKey) private var storedScope = NoteTemplateUsageScope.all.rawValue
    @AppStorage(NoteTemplateUsageSort.storageKey) private var storedSort = NoteTemplateUsageSort.mostUsed.rawValue
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var isExporting = false
    @State private var isShowingShareSheet = false
    @State private var isShowingCopiedNotice = false
    @State private var copiedNoticeToken: UUID?

    /// Every template with how many accounts' note matches it, in the chosen order.
    private var usage: [(template: NoteTemplate, count: Int)] {
        let entries: [(index: Int, template: NoteTemplate, count: Int)] =
            Array(store.templates.enumerated()).map { index, template in
                let count = profiles.filter {
                    $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text
                }.count
                return (index, template, count)
            }
        switch sortOrder {
        case .mostUsed:
            return entries
                .sorted { first, second in
                    if first.count != second.count {
                        return first.count > second.count
                    }
                    return first.index < second.index
                }
                .map { (template: $0.template, count: $0.count) }
        case .name:
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
            return entries
                .sorted { first, second in
                    switch first.template.text
                        .compare(second.template.text, options: options) {
                    case .orderedAscending:
                        return true
                    case .orderedDescending:
                        return false
                    case .orderedSame:
                        return first.index < second.index
                    }
                }
                .map { (template: $0.template, count: $0.count) }
        }
    }

    private var inUseCount: Int {
        usage.filter { $0.count > 0 }.count
    }

    /// True while the search narrows the list.
    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The saved filter, restored when the sheet opens again.
    private var scope: NoteTemplateUsageScope {
        NoteTemplateUsageScope(rawValue: storedScope) ?? .all
    }

    private var scopeBinding: Binding<NoteTemplateUsageScope> {
        Binding(
            get: { scope },
            set: { storedScope = $0.rawValue }
        )
    }

    /// The saved sort order, restored when the sheet opens again.
    private var sortOrder: NoteTemplateUsageSort {
        NoteTemplateUsageSort(rawValue: storedSort) ?? .mostUsed
    }

    private var sortOrderBinding: Binding<NoteTemplateUsageSort> {
        Binding(
            get: { sortOrder },
            set: { storedSort = $0.rawValue }
        )
    }

    /// The rows before the search: every template, only those at least one
    /// account's note uses, or only those none of them uses.
    private var scopedUsage: [(template: NoteTemplate, count: Int)] {
        switch scope {
        case .all:
            return usage
        case .inUse:
            return usage.filter { $0.count > 0 }
        case .unused:
            return usage.filter { $0.count == 0 }
        }
    }

    /// The rows shown: everything while the search is empty, otherwise only the
    /// templates whose text contains what was typed, busiest first as before.
    private var shownUsage: [(template: NoteTemplate, count: Int)] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return scopedUsage }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return scopedUsage.filter { $0.template.text.range(of: query, options: options) != nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("筛选模板", selection: scopeBinding) {
                        ForEach(NoteTemplateUsageScope.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    if scope != .all {
                        Text("当前显示 \(shownUsage.count) 条模板（共 \(store.templates.count) 条）。筛选只影响列表显示，模板、账号备注和 Muse 会话不会改变。")
                    }
                }

                Section {
                    Picker("排序方式", selection: sortOrderBinding) {
                        ForEach(NoteTemplateUsageSort.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("使用最多优先按使用它的账号数从多到少排列；名称 A–Z 按模板文字排序。排序只影响列表顺序，模板、账号备注和 Muse 会话不会改变。")
                }

                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索模板文字", text: $searchText)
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
                        Text("匹配 \(shownUsage.count) 条模板（共 \(store.templates.count) 条）。搜索只影响列表显示，模板本身和账号备注不会改变。")
                    }
                }

                Section {
                    Text("共有 \(store.templates.count) 条模板，其中 \(inUseCount) 条正被账号的备注使用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if usage.isEmpty {
                        Text("还没有备注模板。先在「备注模板」里添加一条。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if scopedUsage.isEmpty {
                        Text(scopeEmptyMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if shownUsage.isEmpty {
                        Text("没有找到匹配的模板。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(shownUsage, id: \.template.id) { entry in
                            Button {
                                templateForDetail = entry.template
                            } label: {
                                usageRow(template: entry.template, count: entry.count)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } footer: {
                    if isShowingCopiedNotice {
                        Text("已复制 \(shownUsage.count) 条模板的统计")
                    } else {
                        Text("点一行可查看正在使用它的账号；这里只做统计，不会改动模板、账号备注或 Muse 会话。")
                    }
                }
            }
            .navigationTitle("模板使用情况")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exportDocument = VisitedPagesTextDocument(text: usageExportText)
                        isExporting = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(shownUsage.isEmpty)
                    .accessibilityLabel("导出模板使用情况")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        copyUsage()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .disabled(shownUsage.isEmpty)
                    .accessibilityLabel("复制模板使用情况统计")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(shownUsage.isEmpty)
                    .accessibilityLabel("分享模板使用情况统计")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $templateForDetail) { template in
                NoteTemplateDetailView(
                    template: template,
                    profiles: profiles.filter {
                        $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text
                    },
                    onOpenAccount: onOpenAccount
                )
            }
            .sheet(isPresented: $isShowingShareSheet) {
                ActivityShareSheet(items: [usageExportText])
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: "Muse-Accounts-模板使用情况"
            ) { _ in }
        }
    }

    /// One line per displayed template, busiest first: the template's text, how
    /// many accounts use it and their names. Only the statistics are written.
    private var usageExportText: String {
        shownUsage.map { entry in
            let names = matchingProfiles(for: entry.template).map { flattened($0.name) }
            let accounts = names.isEmpty ? "无" : names.joined(separator: "、")
            return "\(flattened(entry.template.text))｜\(entry.count) 个账号｜\(accounts)"
        }
        .joined(separator: "\n")
    }

    private func matchingProfiles(for template: NoteTemplate) -> [MuseProfile] {
        profiles.filter { $0.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text }
    }

    /// Copies the shown statistics to the clipboard and shows a short notice.
    private func copyUsage() {
        guard !shownUsage.isEmpty else { return }
        UIPasteboard.general.string = usageExportText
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

    /// Keeps one exported line per account or template even with line breaks inside.
    private func flattened(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private func usageRow(template: NoteTemplate, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(template.text)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 10) {
                Text("\(count) 个账号")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.18))
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: max(0, proxy.size.width * fraction(for: count)))
                    }
                }
                .frame(height: 6)

                if count > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// Explains an empty filtered list.
    private var scopeEmptyMessage: String {
        switch scope {
        case .all:
            return "还没有备注模板。"
        case .inUse:
            return "还没有账号的备注使用任何模板。"
        case .unused:
            return "每条模板都正被账号的备注使用。"
        }
    }

    /// The share of all accounts whose note matches this template.
    private func fraction(for count: Int) -> CGFloat {
        guard !profiles.isEmpty else { return 0 }
        return min(1, CGFloat(count) / CGFloat(profiles.count))
    }
}

/// How the usage sheet orders its templates: busiest first, or by the
/// template's text from A to Z.
enum NoteTemplateUsageSort: String, CaseIterable, Identifiable {
    case mostUsed
    case name

    static let storageKey = "muse-accounts:ios:template-usage-sort:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mostUsed:
            return "使用最多优先"
        case .name:
            return "名称 A–Z"
        }
    }
}

/// Which templates the usage sheet lists: every saved template, only those at
/// least one account's note uses, or only those none of them uses.
enum NoteTemplateUsageScope: String, CaseIterable, Identifiable {
    case all
    case inUse
    case unused

    static let storageKey = "muse-accounts:ios:template-usage-scope:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "全部模板"
        case .inUse:
            return "正在使用"
        case .unused:
            return "未使用"
        }
    }
}
