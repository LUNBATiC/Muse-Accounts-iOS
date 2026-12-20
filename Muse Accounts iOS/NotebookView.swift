import SwiftUI

/// 所有账号共用的笔记本：记点事情、贴一段对话、存提示词，导出成 Markdown。
struct NotebookView: View {
    @ObservedObject private var store = NotebookStore.shared
    @Environment(\.dismiss) private var dismiss
    var isEmbedded = false

    @State private var searchText = ""
    @State private var editingNote: NotebookNote?
    @State private var isShowingNewNote = false
    @State private var noteToDelete: NotebookNote?
    @State private var exportDocument = VisitedPagesTextDocument()
    @State private var isExporting = false

    private var filteredNotes: [NotebookNote] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.sorted }
        return store.sorted.filter { $0.matches(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredNotes.isEmpty {
                    Section {
                        if searchText.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "book.closed")
                                    .font(.system(size: 34))
                                    .foregroundStyle(.secondary)
                                Text("还没有笔记")
                                    .font(.subheadline.weight(.semibold))
                                Text("记点事情、贴一段对话、存提示词。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Button {
                                    isShowingNewNote = true
                                } label: {
                                    Label("新建第一条笔记", systemImage: "square.and.pencil")
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .glassPanelRow()
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 30))
                                    .foregroundStyle(.secondary)
                                Text("没有找到匹配的笔记")
                                    .font(.subheadline.weight(.semibold))
                                Button {
                                    searchText = ""
                                } label: {
                                    Label("清除搜索", systemImage: "xmark.circle")
                                }
                                .buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .glassPanelRow()
                        }
                    }
                } else {
                    Section {
                        ForEach(filteredNotes) { note in
                            Button {
                                editingNote = note
                            } label: {
                                noteRow(note)
                            }
                            .foregroundStyle(.primary)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    noteToDelete = note
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button {
                                    store.togglePin(note.id)
                                } label: {
                                    Label(note.isPinned ? "取消置顶" : "置顶", systemImage: note.isPinned ? "pin.slash" : "pin")
                                }
                                .tint(.orange)
                            }
                            .glassPanelRow()
                        }
                    } footer: {
                        Text("笔记本只保存在这台手机上，不会跟云同步，也不会上传到任何服务器。")
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppPageBackdrop())
            .navigationTitle("笔记本")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索标题、正文或标签")
            .contentMargins(.bottom, 96, for: .scrollContent)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !isEmbedded {
                        Button("完成") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            isShowingNewNote = true
                        } label: {
                            Label("新建笔记", systemImage: "square.and.pencil")
                        }
                        Button {
                            exportDocument = VisitedPagesTextDocument(text: store.markdown())
                            isExporting = true
                        } label: {
                            Label("导出全部为 Markdown", systemImage: "square.and.arrow.up")
                        }
                        .disabled(store.notes.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多")
                }
            }
            .sheet(isPresented: $isShowingNewNote) {
                NotebookEditorView(note: nil) { created in
                    store.insert(created)
                }
            }
            .sheet(item: $editingNote) { note in
                NotebookEditorView(note: note) { updated in
                    store.update(updated)
                }
            }
            .confirmationDialog(
                "删除这条笔记？",
                isPresented: Binding(
                    get: { noteToDelete != nil },
                    set: { if !$0 { noteToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let note = noteToDelete {
                        store.delete(note.id)
                    }
                    noteToDelete = nil
                }
                Button("取消", role: .cancel) { noteToDelete = nil }
            } message: {
                Text("删除后无法恢复，其他账号的笔记不受影响。")
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: "Muse-Accounts-笔记本"
            ) { _ in }
        }
    }

    private func noteRow(_ note: NotebookNote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if note.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("已置顶")
                }
                Text(note.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
            }
            if !note.summary.isEmpty {
                Text(note.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Text(note.updatedAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                ForEach(note.tags.prefix(3), id: \.self) { tag in
                    Text("#\(tag)")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// 新建或编辑一条笔记；点「完成」时把内容交回列表。
struct NotebookEditorView: View {
    let note: NotebookNote?
    let onSave: (NotebookNote) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var bodyText = ""
    @State private var tagsText = ""
    @State private var isPinned = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题", text: $title)
                    TextField("标签，用逗号分隔", text: $tagsText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("置顶", isOn: $isPinned)
                }
                Section("正文") {
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 220)
                        .font(.body)
                }
            }
            .navigationTitle(note == nil ? "新建笔记" : "编辑笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { save() }
                        .disabled(
                            title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }
            }
            .onAppear {
                guard let note else { return }
                title = note.title
                bodyText = note.body
                tagsText = note.tags.joined(separator: "，")
                isPinned = note.isPinned
            }
        }
    }

    private func save() {
        let tags = tagsText
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
        if var existing = note {
            existing.title = title
            existing.body = bodyText
            existing.tags = tags
            existing.isPinned = isPinned
            onSave(existing)
        } else {
            onSave(NotebookNote(title: title, body: bodyText, tags: tags, isPinned: isPinned))
        }
        dismiss()
    }
}
