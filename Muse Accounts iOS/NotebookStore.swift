import Foundation

/// 一条笔记：标题、正文、标签，可以置顶。
struct NotebookNote: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var body: String
    var tags: [String]
    var isPinned: Bool
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String = "",
        body: String = "",
        tags: [String] = [],
        isPinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.tags = tags
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 列表里显示的名字：没写标题时用正文第一行。
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let firstLine = body
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return firstLine.isEmpty ? "未命名笔记" : String(firstLine.prefix(40))
    }

    /// 正文的第一段，用于列表摘要。
    var summary: String {
        let flattened = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(flattened.prefix(120))
    }

    func matches(_ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return title.range(of: query, options: options) != nil
            || body.range(of: query, options: options) != nil
            || tags.contains { $0.range(of: query, options: options) != nil }
    }
}

/// 所有账号共用的笔记本，存在本机的 Application Support 里，受文件保护。
@MainActor
final class NotebookStore: ObservableObject {
    static let shared = NotebookStore()

    @Published private(set) var notes: [NotebookNote] = []

    private let storageURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MuseAccounts", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        storageURL = support.appendingPathComponent("notebook.json")
        load()
    }

    var pinned: [NotebookNote] { notes.filter(\.isPinned) }

    var unpinned: [NotebookNote] { notes.filter { !$0.isPinned } }

    /// 置顶的在前，其余按最近修改排。
    var sorted: [NotebookNote] {
        pinned.sorted { $0.updatedAt > $1.updatedAt } + unpinned.sorted { $0.updatedAt > $1.updatedAt }
    }

    var allTags: [String] {
        Array(Set(notes.flatMap(\.tags))).sorted()
    }

    @discardableResult
    func create(title: String = "", body: String = "") -> NotebookNote {
        let note = NotebookNote(title: title, body: body)
        notes.insert(note, at: 0)
        save()
        return note
    }

    /// 收下编辑器新建的一条笔记；已经有同一条时按修改处理。
    func insert(_ note: NotebookNote) {
        guard !notes.contains(where: { $0.id == note.id }) else {
            update(note)
            return
        }
        notes.insert(note, at: 0)
        save()
    }

    /// 保存一条笔记，顺手记下修改时间；内容没变时不写文件。
    func update(_ note: NotebookNote) {
        guard let index = notes.firstIndex(where: { $0.id == note.id }) else { return }
        guard notes[index] != note else { return }
        var updated = note
        updated.updatedAt = Date()
        notes[index] = updated
        save()
    }

    func delete(_ id: UUID) {
        notes.removeAll { $0.id == id }
        save()
    }

    func togglePin(_ id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].isPinned.toggle()
        notes[index].updatedAt = Date()
        save()
    }

    func note(with id: UUID) -> NotebookNote? {
        notes.first { $0.id == id }
    }

    /// 全部笔记的 Markdown，用于导出。
    func markdown() -> String {
        guard !notes.isEmpty else { return "# 笔记本\n\n还没有笔记。\n" }
        var parts: [String] = ["# 笔记本", ""]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        for note in sorted {
            parts.append("## \(note.displayTitle)")
            parts.append("")
            parts.append("_\(formatter.string(from: note.updatedAt))_")
            if !note.tags.isEmpty {
                parts.append("")
                parts.append(note.tags.map { "#\($0)" }.joined(separator: " "))
            }
            parts.append("")
            parts.append(note.body.isEmpty ? "（没有正文）" : note.body)
            parts.append("")
        }
        return parts.joined(separator: "\n")
    }

    // MARK: - 文件

    private func load() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        notes = (try? decoder.decode([NotebookNote].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(notes) else { return }
        try? data.write(to: storageURL, options: [.atomic, .completeFileProtection])
    }
}
