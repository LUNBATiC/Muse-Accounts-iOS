import Foundation
import UIKit

/// 群聊附件的上限；一次带太多会拖慢每个成员的页面。
enum RoomMediaLimits {
    static let maxAttachments = 12
}

/// 交给系统分享面板保存或分享的一个本机文件。
struct RoomShareItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

/// 群聊里附的一样东西：图片或文件。一条消息可以带好几样。
struct RoomAttachment: Identifiable, Equatable {
    enum Kind: String, Codable {
        case image
        case file
    }

    let id: UUID
    let kind: Kind
    let data: Data
    let filename: String
    let mimeType: String

    init(
        id: UUID = UUID(),
        kind: Kind,
        data: Data,
        filename: String,
        mimeType: String
    ) {
        self.id = id
        self.kind = kind
        self.data = data
        self.filename = filename
        self.mimeType = mimeType
    }

    var isImage: Bool { kind == .image }

    /// 直连上传时用的附件。
    var uploadAttachment: MuseUploadAttachment {
        MuseUploadAttachment(name: filename, mimeType: mimeType, data: data)
    }

    var sizeText: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(data.count))
    }
}

/// 一条群聊共享过的附件：文件缓存在本机，记录留在对应的群聊上。
struct RoomSharedAttachment: Identifiable, Codable, Equatable {
    let id: UUID
    let threadID: UUID?
    var filename: String
    var mimeType: String
    var kind: RoomAttachment.Kind
    var sizeBytes: Int
    var addedAt: Date

    var isImage: Bool { kind == .image }
}

/// 共享附件在本机的缓存：图片和文件都存一份，之后还能翻出来看或再存一次。
///
/// 只写 App 自己的 Application Support，不动任何账号资料，也不上传。
@MainActor
final class RoomMediaStore: ObservableObject {
    static let shared = RoomMediaStore()
    private static let storageKey = "muse.room.media.v1"

    @Published private(set) var items: [RoomSharedAttachment]

    private let folder: URL?

    private init() {
        items = Self.loadItems()
        folder = Self.resolveFolder()
    }

    /// 把一次附带的几样东西落盘，并记在这条群聊上。
    func save(_ attachments: [RoomAttachment], threadID: UUID?) -> [RoomSharedAttachment] {
        guard let folder else { return [] }
        var saved: [RoomSharedAttachment] = []
        for attachment in attachments {
            let url = folder.appendingPathComponent(
                "\(attachment.id.uuidString)-\(Self.safeName(attachment.filename))"
            )
            do {
                try attachment.data.write(to: url, options: .atomic)
            } catch {
                continue
            }
            let record = RoomSharedAttachment(
                id: attachment.id,
                threadID: threadID,
                filename: attachment.filename,
                mimeType: attachment.mimeType,
                kind: attachment.kind,
                sizeBytes: attachment.data.count,
                addedAt: Date()
            )
            if let index = items.firstIndex(where: { $0.id == record.id }) {
                items[index] = record
            } else {
                items.append(record)
            }
            saved.append(record)
        }
        persist()
        return saved
    }

    func attachments(threadID: UUID?) -> [RoomSharedAttachment] {
        let scoped = items.filter { threadID == nil || $0.threadID == threadID }
        return scoped.sorted { $0.addedAt > $1.addedAt }
    }

    func fileURL(for item: RoomSharedAttachment) -> URL? {
        guard let folder else { return nil }
        let url = folder.appendingPathComponent(
            "\(item.id.uuidString)-\(Self.safeName(item.filename))"
        )
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func remove(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if let url = fileURL(for: items[index]) {
            try? FileManager.default.removeItem(at: url)
        }
        items.remove(at: index)
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    private static func loadItems() -> [RoomSharedAttachment] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([RoomSharedAttachment].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func resolveFolder() -> URL? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        let folder = base
            .appendingPathComponent("MuseAccounts", isDirectory: true)
            .appendingPathComponent("room-media", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return folder
    }

    /// 文件名里去掉路径分隔符之类的字符，免得写到别的目录去。
    private static func safeName(_ filename: String) -> String {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return cleaned.isEmpty ? "attachment" : String(cleaned.suffix(80))
    }
}

/// 把一段群聊写成 Markdown：题目、时间、成员、每条发言，以及共享的附件清单。
enum RoomMarkdownExporter {
    static func markdown(
        topic: String,
        turns: [RoomTurn],
        attachments: [RoomSharedAttachment],
        generatedAt: Date = Date()
    ) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"

        var lines: [String] = []
        lines.append("# \(topic.isEmpty ? "AI 群聊" : topic)")
        lines.append("")
        lines.append("_导出时间：\(formatter.string(from: generatedAt)) · \(turns.count) 条发言_")
        lines.append("")

        let names = orderedNames(turns)
        if !names.isEmpty {
            lines.append("成员：\(names.joined(separator: "、"))")
            lines.append("")
        }

        var currentRound: Int?
        for turn in turns {
            if currentRound != turn.round {
                currentRound = turn.round
                lines.append("## 第 \(turn.round) 轮")
                lines.append("")
            }
            lines.append("### \(turn.name)")
            lines.append("")
            lines.append("_\(formatter.string(from: turn.at))_")
            lines.append("")
            var text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                text = turn.status == .sending ? "（正在回复…）" : "（没有内容）"
            }
            lines.append(text)
            if turn.status == .unconfirmed {
                lines.append("")
                lines.append("> 这条发言在中断时没确认。")
            }
            lines.append("")
        }

        if !attachments.isEmpty {
            lines.append("## 附件")
            lines.append("")
            for item in attachments {
                let size = ByteCountFormatter.string(
                    fromByteCount: Int64(item.sizeBytes),
                    countStyle: .file
                )
                lines.append("- **\(item.filename)** · \(item.isImage ? "图片" : "文件") · \(size)")
            }
            lines.append("")
        }

        lines.append("---")
        lines.append("")
        lines.append("_由 App 在本机导出（\(dayFormatter.string(from: generatedAt))）。_")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// 按第一次说话的顺序列出成员，重复的只留一次。
    private static func orderedNames(_ turns: [RoomTurn]) -> [String] {
        var names: [String] = []
        for turn in turns where !names.contains(turn.name) {
            names.append(turn.name)
        }
        return names
    }

    /// 把 Markdown 写进临时文件，交给系统分享面板保存到「文件」里。
    static func writeTemporaryFile(
        topic: String,
        markdown: String
    ) -> URL? {
        let base = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = base.isEmpty ? "AI 群聊" : String(base.prefix(30))
        let safe = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safe)-\(formatter.string(from: Date())).md")
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        return url
    }
}

/// 把用户挑的文件读成内存里的附件；太大的文件直接跳过。
enum RoomFileLoader {
    /// 单个附件的大小上限。
    static let maxBytes = 20 * 1024 * 1024

    static func load(from url: URL) -> RoomAttachment? {
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer {
            if needsAccess { url.stopAccessingSecurityScopedResource() }
        }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize, size <= maxBytes else {
            return nil
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let name = url.lastPathComponent
        let type = UTType.mimeType(for: url)
        let kind: RoomAttachment.Kind = type.hasPrefix("image/") ? .image : .file
        return RoomAttachment(
            kind: kind,
            data: data,
            filename: name.isEmpty ? "附件" : name,
            mimeType: type
        )
    }

    static func image(_ data: Data, filename: String) -> RoomAttachment? {
        guard let image = UIImage(data: data) else { return nil }
        let jpeg = image.jpegData(compressionQuality: 0.82) ?? data
        return RoomAttachment(
            kind: .image,
            data: jpeg,
            filename: filename,
            mimeType: "image/jpeg"
        )
    }
}

private enum UTType {
    /// 尽量给出准确的 MIME；认不出时按二进制处理。
    static func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        case "pdf": return "application/pdf"
        case "txt", "md": return "text/plain"
        case "json": return "application/json"
        case "csv": return "text/csv"
        case "zip": return "application/zip"
        case "mp4", "mov": return "video/mp4"
        case "mp3", "m4a": return "audio/mpeg"
        default: return "application/octet-stream"
        }
    }
}
