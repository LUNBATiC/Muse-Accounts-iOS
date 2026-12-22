import Foundation

/// 从 Safari 分享扩展传过来的一个网页：只有标题和链接，不带账号、Cookie 或登录状态。
struct SharedPageItem: Identifiable, Equatable {
    let id: UUID
    let title: String
    let url: String
    let sharedAt: Date

    var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedURL: String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayTitle: String {
        for rawLine in trimmedTitle.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { return String(line.prefix(80)) }
        }
        if let host = URL(string: trimmedURL)?.host, !host.isEmpty { return host }
        return "网页分享"
    }

    /// 存进笔记时的正文：有链接就写链接，只有文字时写文字。
    var noteBody: String {
        let link = trimmedURL
        if !link.isEmpty { return link }
        let text = trimmedTitle
        return text.isEmpty ? displayTitle : text
    }

    /// 发到群聊时的主持人消息：标题一行，链接一行。
    var roomMessage: String {
        var lines: [String] = []
        if !trimmedTitle.isEmpty { lines.append(trimmedTitle) }
        if !trimmedURL.isEmpty { lines.append(trimmedURL) }
        return lines.isEmpty ? displayTitle : lines.joined(separator: "\n")
    }
}

/// App 与 Safari 分享扩展之间的收件箱：分享扩展只把网页的标题和链接写进 App Group，
/// 回到 App 后再选择保存到笔记或发给某个群聊。不碰账号、Cookie 或登录状态。
@MainActor
final class SharedPageInbox: ObservableObject {
    static let shared = SharedPageInbox()

    static let appGroupID = "group.com.organizationName.Muse-Accounts-iOS.shared"
    private static let queueFileName = "shared-pages.json"

    @Published private(set) var pending: [SharedPageItem] = []
    /// 这次打开 App 已经提示过的分享，关掉后不反复弹出；下次启动或收到新分享再提示。
    private var offeredIDs: Set<UUID> = []
    private let roomRunner = MuseRoomRunner()

    private init() {
        reload()
    }

    var hasUnseenPending: Bool {
        pending.contains { !offeredIDs.contains($0.id) }
    }

    func reload() {
        let items = Self.load()
        if items != pending {
            pending = items
        }
    }

    func markCurrentAsOffered() {
        offeredIDs.formUnion(pending.map(\.id))
    }

    private static var queueURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(queueFileName)
    }

    private static func load() -> [SharedPageItem] {
        guard let url = queueURL,
              let data = try? Data(contentsOf: url),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var items: [SharedPageItem] = []
        for entry in array {
            guard let idString = entry["id"] as? String,
                  let id = UUID(uuidString: idString) else { continue }
            let title = entry["title"] as? String ?? ""
            let url = entry["url"] as? String ?? ""
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let stamp = (entry["sharedAt"] as? NSNumber)?.doubleValue ?? 0
            items.append(
                SharedPageItem(
                    id: id,
                    title: title,
                    url: url,
                    sharedAt: Date(timeIntervalSince1970: stamp)
                )
            )
        }
        return items
    }

    private func persist(_ items: [SharedPageItem]) {
        pending = items
        let array: [[String: Any]] = items.map { item in
            [
                "id": item.id.uuidString,
                "title": item.title,
                "url": item.url,
                "sharedAt": item.sharedAt.timeIntervalSince1970
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: array),
              let url = Self.queueURL else { return }
        try? data.write(to: url, options: [.atomic])
    }

    func remove(_ id: UUID) {
        persist(pending.filter { $0.id != id })
        offeredIDs.remove(id)
    }

    func clearAll() {
        persist([])
        offeredIDs.removeAll()
    }

    /// 保存到笔记本：新建一条笔记，标题用网页标题，正文用链接（没有链接时用标题文字）。
    @discardableResult
    func saveAsNote(_ item: SharedPageItem) -> NotebookNote {
        let note = NotebookNote(title: item.displayTitle, body: item.noteBody)
        NotebookStore.shared.insert(note)
        remove(item.id)
        return note
    }

    /// 发给某个保存过的群聊：用群聊自己的成员继续回答，不改账号资料。
    func sendToGroup(_ item: SharedPageItem, threadID: UUID) -> RoomExternalSendOutcome {
        let outcome = roomRunner.sendToSavedThread(
            item.roomMessage,
            threadID: threadID,
            profiles: ProfileStore.readSavedProfiles()
        )
        if case .sent = outcome {
            remove(item.id)
        }
        return outcome
    }
}
