import SwiftUI
import UniformTypeIdentifiers

/// The native “备注模板” sheet: a locally saved list of reusable private note
/// templates, with adding, renaming and swipe-to-delete, closed by Done.
struct NoteTemplatesView: View {
    @ObservedObject var store = NoteTemplateStore.shared
    @Environment(\.dismiss) private var dismiss

    /// Every saved account, so a template can show the accounts whose note matches it.
    let profiles: [MuseProfile]
    /// Opens one account from the template detail sheet.
    let onOpenAccount: (UUID) -> Void

    @State private var isShowingNewTemplatePrompt = false
    @State private var templateToRename: NoteTemplate?
    @State private var templateForDetail: NoteTemplate?
    @State private var templateToShare: NoteTemplate?
    @State private var templateToDelete: NoteTemplate?
    @State private var isShowingUsage = false
    @State private var draggedTemplateID: UUID?
    @State private var draftText = ""
    @AppStorage(NoteTemplateSearchMemory.storageKey) private var searchText = ""
    @AppStorage(NoteTemplateSortOrder.storageKey) private var storedSortOrder = NoteTemplateSortOrder.custom.rawValue
    @AppStorage(NoteTemplateUsageFilter.storageKey) private var storedUsageFilter = NoteTemplateUsageFilter.all.rawValue
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var isExporting = false
    @State private var templateExportDocument = VisitedPagesTextDocument()
    @State private var isExportingTemplate = false
    @State private var templateExportFilename = "Muse-Accounts-备注模板"
    @State private var isImporting = false
    @State private var importAlertTitle = ""
    @State private var importAlertMessage = ""
    @State private var isShowingImportAlert = false
    @State private var isConfirmingCleanup = false
    @State private var cleanupAlertTitle = ""
    @State private var cleanupAlertMessage = ""
    @State private var isShowingCleanupAlert = false
    @State private var copiedNoticeMessage = ""
    @State private var copiedNoticeToken: UUID?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("筛选模板", selection: usageFilterBinding) {
                        ForEach(NoteTemplateUsageFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    if usageFilter != .all {
                        Text("当前显示 \(filteredTemplates.count) 条模板（共 \(store.templates.count) 条）。筛选只影响列表显示，模板本身和账号备注不会改变。")
                    }
                }

                Section {
                    Picker("排序方式", selection: sortOrderBinding) {
                        ForEach(NoteTemplateSortOrder.allCases) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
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
                        Text("匹配 \(filteredTemplates.count) 条模板（共 \(store.templates.count) 条）。搜索只影响列表显示，模板本身和账号备注不会改变。")
                    }
                }

                Section {
                    if store.templates.isEmpty {
                        Text("还没有备注模板。点右上角的加号添加一条可复用的私有备注。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if filteredTemplates.isEmpty {
                        Text("没有找到匹配的模板。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredTemplates) { template in
                            HStack(spacing: 8) {
                                Button {
                                    Haptics.buttonTap()
                                    draftText = template.text
                                    templateToRename = template
                                } label: {
                                    Text(template.text)
                                        .foregroundStyle(.primary)
                                        .lineLimit(3)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                let accountCount = profiles.filter { matches(template, profile: $0) }.count
                                if accountCount > 0 {
                                    Text("\(accountCount) 个账号")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .fixedSize()
                                        .accessibilityLabel("有 \(accountCount) 个账号正在使用这条模板")
                                }
                                Button {
                                    store.duplicate(template.id)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("复制这条模板")
                                Button {
                                    copyTemplate(template)
                                } label: {
                                    Image(systemName: "doc.on.clipboard")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("复制模板文字")
                                Button {
                                    templateToShare = template
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("分享模板文字")
                                Button {
                                    exportTemplate(template)
                                } label: {
                                    Image(systemName: "arrow.up.doc")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("导出模板文字")
                                Button {
                                    templateForDetail = template
                                } label: {
                                    Image(systemName: "eye")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("查看使用该模板的账号")
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    templateToDelete = template
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .onDrag {
                                draggedTemplateID = template.id
                                return NSItemProvider(object: template.text as NSString)
                            }
                            .onDrop(
                                of: [UTType.text.identifier],
                                delegate: NoteTemplateReorderDropDelegate(
                                    targetID: template.id,
                                    store: store,
                                    draggedTemplateID: $draggedTemplateID
                                )
                            )
                        }
                    }
                } footer: {
                    if !copiedNoticeMessage.isEmpty {
                        Text(copiedNoticeMessage)
                    } else {
                        Text("模板只保存在这台设备上，编辑备注时可从模板菜单填入。现在有 \(store.templates.count) 条模板。")
                    }
                }
            }
            .navigationTitle("备注模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isShowingUsage = true
                    } label: {
                        Image(systemName: "chart.bar")
                    }
                    .accessibilityLabel("查看模板使用情况")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        draftText = ""
                        isShowingNewTemplatePrompt = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建模板")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        copyAllTemplates()
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .disabled(store.templates.isEmpty)
                    .accessibilityLabel("复制全部模板文字")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            exportDocument = VisitedPagesTextDocument(
                                text: store.templates.map(\.text).joined(separator: "\n")
                            )
                            isExporting = true
                        } label: {
                            Label("导出模板", systemImage: "square.and.arrow.up")
                        }
                        .disabled(store.templates.isEmpty)
                        Button {
                            isImporting = true
                        } label: {
                            Label("导入模板", systemImage: "square.and.arrow.down")
                        }
                        Button(role: .destructive) {
                            isConfirmingCleanup = true
                        } label: {
                            Label("清理未使用的模板", systemImage: "trash.slash")
                        }
                        .disabled(unusedTemplates.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多")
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
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: "Muse-Accounts-Note-Templates"
            ) { _ in }
            .fileExporter(
                isPresented: $isExportingTemplate,
                document: templateExportDocument,
                contentType: .plainText,
                defaultFilename: templateExportFilename
            ) { _ in }
            .fileImporter(
                isPresented: $isImporting,
                allowedContentTypes: [.plainText],
                allowsMultipleSelection: false,
                onCompletion: importTemplates
            )
            .alert(importAlertTitle, isPresented: $isShowingImportAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(importAlertMessage)
            }
            .sheet(item: $templateForDetail) { template in
                NoteTemplateDetailView(
                    template: template,
                    profiles: profiles.filter { matches(template, profile: $0) },
                    onOpenAccount: onOpenAccount
                )
            }
            .sheet(isPresented: $isShowingUsage) {
                NoteTemplateUsageView(profiles: profiles, onOpenAccount: onOpenAccount)
            }
            .sheet(item: $templateToShare) { template in
                ActivityShareSheet(items: [template.text])
            }
            .confirmationDialog(
                deleteConfirmTitle,
                isPresented: Binding(
                    get: { templateToDelete != nil },
                    set: { isPresented in
                        if !isPresented {
                            templateToDelete = nil
                        }
                    }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let template = templateToDelete {
                        store.delete(template.id)
                    }
                    templateToDelete = nil
                }
                Button("取消", role: .cancel) {
                    templateToDelete = nil
                }
            } message: {
                Text(deleteConfirmMessage)
            }
            .confirmationDialog(
                cleanupConfirmTitle,
                isPresented: $isConfirmingCleanup,
                titleVisibility: .visible
            ) {
                Button(cleanupConfirmButtonTitle, role: .destructive) {
                    let removed = store.deleteUnused(usedTexts: usedNoteTexts)
                    cleanupAlertTitle = "清理完成"
                    cleanupAlertMessage = "已删除 \(removed) 条没有被任何账号使用的模板。仍被使用的 \(store.templates.count) 条模板、账号备注、资料、设置和 Muse 会话都没有改变。"
                    isShowingCleanupAlert = true
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(cleanupConfirmMessage)
            }
            .alert(cleanupAlertTitle, isPresented: $isShowingCleanupAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text(cleanupAlertMessage)
            }
        }
    }

    private var deleteConfirmTitle: String {
        guard let template = templateToDelete else { return "删除模板？" }
        return "删除模板「\(template.text)」？"
    }

    private var deleteConfirmMessage: String {
        guard let template = templateToDelete else { return "" }
        let count = profiles.filter { matches(template, profile: $0) }.count
        if count == 0 {
            return "还没有账号的备注使用这条模板。确认后只删除这条模板，账号备注和使用状态都不会改变。"
        }
        return "有 \(count) 个账号的备注正在使用这条模板。确认后只删除这条模板，这些账号的备注、资料、设置、预览和 Muse 会话都不会改变。"
    }

    /// The trimmed texts of every account's private note, so a template that
    /// none of them equals exactly counts as unused.
    private var usedNoteTexts: Set<String> {
        Set(profiles.map { $0.note.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    /// The saved templates no account's note uses.
    private var unusedTemplates: [NoteTemplate] {
        let used = usedNoteTexts
        return store.templates.filter { !used.contains($0.text) }
    }

    private var cleanupConfirmTitle: String {
        "清理 \(unusedTemplates.count) 条未使用的模板？"
    }

    private var cleanupConfirmButtonTitle: String {
        "清理 \(unusedTemplates.count) 条"
    }

    private var cleanupConfirmMessage: String {
        let count = unusedTemplates.count
        if count == 0 {
            return "所有模板都还有账号的备注在使用。"
        }
        let remaining = store.templates.count - count
        return "有 \(count) 条模板没有任何账号的备注在使用。确认后只删除这些模板，仍被使用的 \(remaining) 条模板、账号备注、资料、设置和 Muse 会话都不会改变。"
    }

    /// Copies every saved template's text to the clipboard, one per line, and
    /// shows a short confirmation. No template or account note changes.
    private func copyAllTemplates() {
        guard !store.templates.isEmpty else { return }
        let text = store.templates
            .map { flattened($0.text) }
            .joined(separator: "\n")
        UIPasteboard.general.string = text
        showCopiedNotice("已复制全部 \(store.templates.count) 条模板文字到剪贴板。")
    }

    /// Hands one template's text to the system save dialog, suggesting a name
    /// that carries the template's opening words. Nothing else changes.
    private func exportTemplate(_ template: NoteTemplate) {
        templateExportDocument = VisitedPagesTextDocument(text: template.text)
        templateExportFilename = exportFilename(for: template)
        isExportingTemplate = true
    }

    /// A suggested file name that carries the opening words of the template.
    private func exportFilename(for template: NoteTemplate) -> String {
        let prefix = flattened(String(template.text.prefix(12)))
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? "Muse-Accounts-备注模板" : "Muse-Accounts-备注模板-\(prefix)"
    }

    /// Copies one template's text to the clipboard and shows a short
    /// confirmation. The template and account notes stay as they are.
    private func copyTemplate(_ template: NoteTemplate) {
        UIPasteboard.general.string = template.text
        showCopiedNotice("已复制这条模板文字到剪贴板。")
    }

    /// Shows the copied confirmation for a moment, then returns the footer.
    private func showCopiedNotice(_ message: String) {
        Haptics.buttonTap()
        let token = UUID()
        copiedNoticeToken = token
        withAnimation {
            copiedNoticeMessage = message
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard copiedNoticeToken == token else { return }
            copiedNoticeToken = nil
            withAnimation {
                copiedNoticeMessage = ""
            }
        }
    }

    /// Keeps each template on one copied line even with line breaks inside.
    private func flattened(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// True while the search narrows the template list.
    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The saved filter, restored when the sheet opens again.
    private var usageFilter: NoteTemplateUsageFilter {
        NoteTemplateUsageFilter(rawValue: storedUsageFilter) ?? .all
    }

    private var usageFilterBinding: Binding<NoteTemplateUsageFilter> {
        Binding(
            get: { usageFilter },
            set: { storedUsageFilter = $0.rawValue }
        )
    }

    /// The saved sort order, restored when the sheet opens again.
    private var sortOrder: NoteTemplateSortOrder {
        NoteTemplateSortOrder(rawValue: storedSortOrder) ?? .custom
    }

    private var sortOrderBinding: Binding<NoteTemplateSortOrder> {
        Binding(
            get: { sortOrder },
            set: { storedSortOrder = $0.rawValue }
        )
    }

    /// The saved templates shown: narrowed to 正在使用 or 未使用 accounts' notes
    /// when a filter is chosen, then by the search, and with 使用最多优先 they sit
    /// busiest first, keeping the saved order when two counts are equal.
    private var filteredTemplates: [NoteTemplate] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        var matched = store.templates
        if usageFilter != .all {
            matched = matched.filter { template in
                let isUsed = profiles.contains { matches(template, profile: $0) }
                return usageFilter == .inUse ? isUsed : !isUsed
            }
        }
        if !query.isEmpty {
            matched = matched.filter { $0.text.range(of: query, options: options) != nil }
        }
        guard sortOrder == .mostUsed else { return matched }
        var counts: [UUID: Int] = [:]
        for template in matched {
            counts[template.id] = profiles.filter { matches(template, profile: $0) }.count
        }
        return matched
            .enumerated()
            .sorted { first, second in
                let firstCount = counts[first.element.id] ?? 0
                let secondCount = counts[second.element.id] ?? 0
                if firstCount != secondCount {
                    return firstCount > secondCount
                }
                return first.offset < second.offset
            }
            .map(\.element)
    }

    /// True when the account's private note equals the template's text exactly.
    private func matches(_ template: NoteTemplate, profile: MuseProfile) -> Bool {
        profile.note.trimmingCharacters(in: .whitespacesAndNewlines) == template.text
    }

    /// Reads one template per line from the chosen text file and merges only the
    /// new ones, skipping duplicates and blank lines, then reports the result.
    private func importTemplates(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let data = try Data(contentsOf: url)
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                let lines = text.split(whereSeparator: \.isNewline).map(String.init)
                let summary = store.merge(lines)
                importAlertTitle = "导入完成"
                importAlertMessage = "已新增 \(summary.added) 条模板，跳过 \(summary.skipped) 行重复或空白内容。现有账号的备注没有改变。"
            } catch {
                importAlertTitle = "无法读取文件"
                importAlertMessage = "请选择每行一条模板的纯文本文件后重试。"
            }
            isShowingImportAlert = true
        case .failure:
            break
        }
    }
}

/// Which saved templates the list shows: every one, only those an account's note
/// uses, or only those no account's note uses.
enum NoteTemplateUsageFilter: String, CaseIterable, Identifiable {
    case all
    case inUse
    case unused

    static let storageKey = "muse-accounts:ios:note-template-filter:v1"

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

/// How the template list is shown: the saved custom order, or the templates
/// whose text the most accounts' notes match first.
enum NoteTemplateSortOrder: String, CaseIterable, Identifiable {
    case custom
    case mostUsed

    static let storageKey = "muse-accounts:ios:note-template-sort:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom:
            return "自定义顺序"
        case .mostUsed:
            return "使用最多优先"
        }
    }
}

/// Remembers the search text typed in the 备注模板 sheet, so the list opens
/// narrowed the same way next time and clearing it shows every template again.
enum NoteTemplateSearchMemory {
    static let storageKey = "muse-accounts:ios:note-template-search:v1"
}

/// Reorders the saved note templates as one is dragged over another, saving the
/// new order locally so exports and imports follow it too.
@MainActor
struct NoteTemplateReorderDropDelegate: DropDelegate {
    let targetID: UUID
    let store: NoteTemplateStore
    @Binding var draggedTemplateID: UUID?

    func dropEntered(info: DropInfo) {
        guard let draggedTemplateID,
              draggedTemplateID != targetID,
              let sourceIndex = store.templates.firstIndex(where: { $0.id == draggedTemplateID }),
              let targetIndex = store.templates.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        store.move(draggedTemplateID, relativeTo: targetID, after: sourceIndex < targetIndex)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: draggedTemplateID == nil ? .forbidden : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedTemplateID = nil
        return true
    }
}
