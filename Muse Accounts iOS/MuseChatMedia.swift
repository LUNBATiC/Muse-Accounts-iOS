import Foundation
import UIKit
import UniformTypeIdentifiers

/// Muse 直连对话的图片/文件限制，跟叠号（Muse 协议）保持一致。
enum MuseMediaLimits {
    static let maxCount = 12
    static let inlineSingleImageMax = 2 * 1024 * 1024
    static let inlineTotalImageMax = 3 * 1024 * 1024
    static let singleWriteFallbackMax = 8 * 1024 * 1024
    static let imageFetchMax = 12 * 1024 * 1024
    static let fileFetchMax = 25 * 1024 * 1024
    static let fsChunkBytes = 262_144
}

enum MuseChatMediaKind: String, Equatable {
    case image
    case file
}

enum MuseChatMediaDirection: Equatable {
    case incoming
    case outgoing
}

enum MuseChatMediaState: Equatable {
    case ready
    case uploading
    case uploaded
    case failed(String)
    case received
}

/// 对话里的一张图片或一个文件；localURL 是已经写到临时目录的文件。
struct MuseChatMediaItem: Identifiable, Equatable {
    let id: String
    var kind: MuseChatMediaKind
    var filename: String
    var mimeType: String?
    var sizeBytes: Int?
    var localURL: URL?
    var remoteURL: URL?
    var direction: MuseChatMediaDirection
    var state: MuseChatMediaState
    var serverPath: String?

    init(
        id: String = UUID().uuidString,
        kind: MuseChatMediaKind,
        filename: String,
        mimeType: String? = nil,
        sizeBytes: Int? = nil,
        localURL: URL? = nil,
        remoteURL: URL? = nil,
        direction: MuseChatMediaDirection,
        state: MuseChatMediaState,
        serverPath: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.localURL = localURL
        self.remoteURL = remoteURL
        self.direction = direction
        self.state = state
        self.serverPath = serverPath
    }
}

struct MuseUploadAttachment: Equatable, Identifiable {
    let id: UUID
    let name: String
    let mimeType: String
    let data: Data

    init(id: UUID = UUID(), name: String, mimeType: String, data: Data) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.data = data
    }
}

enum MuseMediaSource: Equatable {
    case dataURL(String)
    case daemonPath(String)
    case httpURL(String)
}

struct MuseMediaCandidate: Equatable {
    let dedupKey: String
    let kind: MuseChatMediaKind
    let mimeType: String?
    let name: String?
    let source: MuseMediaSource
    let fallbackHTTPURL: String?
}

// MARK: - 解析 Muse 回复里的媒体候选

enum MuseMediaCollector {
    static func nonEmptyString(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func parseMaybeJSONValue(_ value: Any) -> Any? {
        if value is [String: Any] || value is [Any] { return value }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                return try? JSONSerialization.jsonObject(
                    with: Data(trimmed.utf8),
                    options: [.fragmentsAllowed]
                )
            }
        }
        return nil
    }

    // MARK: 原始路径 / 去占位符

    static func isMuseDaemonRefString(_ raw: String) -> Bool {
        raw.hasPrefix("sandbox://")
            || raw.contains("/fs/raw/")
            || raw.contains("/media/raw/")
            || raw.hasPrefix("/home/hatch/")
            || raw.hasPrefix("workspace/")
            || (raw.hasPrefix("/") && !raw.hasPrefix("//"))
    }

    static func normalizeDaemonRelPath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 4096,
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            return nil
        }
        var path: String
        if trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") {
            guard let url = URL(string: trimmed) else { return nil }
            path = url.path
        } else if trimmed.hasPrefix("sandbox://") {
            let rest = String(trimmed.dropFirst("sandbox://".count))
            path = rest.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? rest
        } else {
            path = trimmed.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? trimmed
        }
        for marker in ["/fs/raw/", "fs/raw/", "/media/raw/", "media/raw/"] {
            if let range = path.range(of: marker) {
                path = String(path[range.upperBound...])
                break
            }
        }
        if path.hasPrefix("/home/hatch/workspace/") {
            path = "workspace/" + String(path.dropFirst("/home/hatch/workspace/".count))
        } else if path.hasPrefix("/home/hatch/") {
            let rest = String(path.dropFirst("/home/hatch/".count)).drop(while: { $0 == "/" })
            path = "workspace/" + String(rest)
        }
        let rel = String(path.drop(while: { $0 == "/" }))
        let segments = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard !rel.isEmpty,
              !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return nil
        }
        return rel
    }

    static func percentEncodePathSegments(_ rel: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return rel.split(separator: "/").map { segment in
            String(segment).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(segment)
        }.joined(separator: "/")
    }

    static func basename(_ raw: String) -> String? {
        let clean = raw.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? raw
        if let url = URL(string: clean), url.scheme != nil {
            let last = url.lastPathComponent
            if !last.isEmpty { return last.removingPercentEncoding ?? last }
        }
        let last = clean.split(separator: "/").last.map(String.init) ?? clean
        let trimmed = last.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : (trimmed.removingPercentEncoding ?? trimmed)
    }

    static func isHex16ImageFilename(_ segment: String) -> (path: String, shortName: String)? {
        let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean.contains(where: { $0.isWhitespace }) || clean.contains("[") || clean.contains("]") {
            return nil
        }
        let base = clean.split(separator: "/").last.map(String.init) ?? clean
        guard let dot = base.lastIndex(of: "."), dot > base.startIndex else { return nil }
        let stem = String(base[..<dot])
        let ext = String(base[base.index(after: dot)...]).lowercased()
        guard ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "svg"].contains(ext) else {
            return nil
        }
        guard stem.count >= 16, stem.allSatisfy({ $0.isHexDigit }) else { return nil }
        return (clean, "\(String(stem.prefix(8))).\(ext)")
    }

    static func shouldStripBracketMediaTag(_ inner: String) -> Bool {
        if inner.contains("\n") || inner.contains("[") { return false }
        let low = inner.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return low.hasPrefix("image:") || low.hasPrefix("file:") || isHex16ImageFilename(inner) != nil
    }

    static func stripSandboxPlaceholders(from text: String) -> String {
        let chars = Array(text)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if i + 2 < chars.count, chars[i] == "!", chars[i + 1] == "[" {
                var j = i + 2
                var closeBracket: Int?
                while j + 1 < chars.count {
                    if chars[j] == "]" && chars[j + 1] == "(" {
                        closeBracket = j
                        break
                    }
                    j += 1
                }
                if let closeBracket {
                    let label = String(chars[(i + 2)..<closeBracket])
                    if !label.contains("\n") {
                        let urlStart = closeBracket + 2
                        var closeParen: Int?
                        var k = urlStart
                        while k < chars.count {
                            if chars[k] == ")" {
                                closeParen = k
                                break
                            }
                            k += 1
                        }
                        if let closeParen {
                            let target = String(chars[urlStart..<closeParen])
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if target.hasPrefix("sandbox://")
                                || target.hasPrefix("/fs/raw/")
                                || target.hasPrefix("/media/raw/")
                                || target.hasPrefix("workspace/") {
                                i = closeParen + 1
                                continue
                            }
                        }
                    }
                }
            }
            if chars[i] == "[" && (i == 0 || chars[i - 1] != "!") {
                var j = i + 1
                var closeBracket: Int?
                while j < chars.count {
                    if chars[j] == "\n" || chars[j] == "[" { break }
                    if chars[j] == "]" {
                        closeBracket = j
                        break
                    }
                    j += 1
                }
                if let closeBracket {
                    let inner = String(chars[(i + 1)..<closeBracket])
                    let followedByParen = closeBracket + 1 < chars.count && chars[closeBracket + 1] == "("
                    if !followedByParen && shouldStripBracketMediaTag(inner) {
                        i = closeBracket + 1
                        continue
                    }
                }
            }
            out.append(chars[i])
            i += 1
        }
        var collapsed = out
        while collapsed.contains("\n\n\n") {
            collapsed = collapsed.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: MIME / 类型判断

    static func detectMimeFromMagic(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 8, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            return "image/png"
        }
        if bytes.count >= 3, Array(bytes[0..<3]) == [0xFF, 0xD8, 0xFF] {
            return "image/jpeg"
        }
        if bytes.count >= 12, Array(bytes[0..<4]) == Array("RIFF".utf8), Array(bytes[8..<12]) == Array("WEBP".utf8) {
            return "image/webp"
        }
        if data.starts(with: Data("GIF87a".utf8)) || data.starts(with: Data("GIF89a".utf8)) {
            return "image/gif"
        }
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) {
            return "video/mp4"
        }
        if bytes.count >= 4, Array(bytes[0..<4]) == [0x1A, 0x45, 0xDF, 0xA3] {
            return "video/webm"
        }
        if data.starts(with: Data("ID3".utf8))
            || (bytes.count >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
            return "audio/mpeg"
        }
        if bytes.count >= 12, Array(bytes[0..<4]) == Array("RIFF".utf8), Array(bytes[8..<12]) == Array("WAVE".utf8) {
            return "audio/wav"
        }
        if data.starts(with: Data("OggS".utf8)) { return "audio/ogg" }
        if data.starts(with: Data("%PDF-".utf8)) { return "application/pdf" }
        return nil
    }

    static func inferMimeFromExtension(_ nameOrPath: String) -> String? {
        let clean = nameOrPath.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init)
            ?? nameOrPath
        guard let dot = clean.lastIndex(of: "."), dot < clean.index(before: clean.endIndex) else {
            return nil
        }
        let ext = String(clean[clean.index(after: dot)...]).lowercased()
        if let ut = UTType(filenameExtension: ext), let mime = ut.preferredMIMEType {
            return mime
        }
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "ogg": return "audio/ogg"
        case "m4a": return "audio/mp4"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        case "md": return "text/markdown"
        case "json": return "application/json"
        case "csv": return "text/csv"
        case "zip": return "application/zip"
        default: return nil
        }
    }

    static func preferredExtension(forMime mime: String?) -> String? {
        guard let mime, !mime.isEmpty else { return nil }
        if let ext = UTType(mimeType: mime)?.preferredFilenameExtension, !ext.isEmpty {
            return ext
        }
        switch mime.lowercased() {
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/heic": return "heic"
        case "application/pdf": return "pdf"
        default: return nil
        }
    }

    static func classifyKind(path: String?, mime: String?, name: String?, hint: MuseChatMediaKind? = nil) -> MuseChatMediaKind {
        if let mime {
            let low = mime.lowercased()
            if low.hasPrefix("image/") { return .image }
            if low.hasPrefix("video/") || low.hasPrefix("audio/") { return .file }
        }
        if let hint, hint == .image { return .image }
        for candidate in [path, name].compactMap({ $0 }) {
            let clean = candidate.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init)
                ?? candidate
            if let dot = clean.lastIndex(of: "."), dot < clean.index(before: clean.endIndex) {
                let ext = String(clean[clean.index(after: dot)...]).lowercased()
                if let ut = UTType(filenameExtension: ext), ut.conforms(to: .image) {
                    return .image
                }
            }
        }
        return .file
    }

    static func defaultFilename(kind: MuseChatMediaKind, mime: String?) -> String {
        if let ext = preferredExtension(forMime: mime) {
            return kind == .image ? "image.\(ext)" : "file.\(ext)"
        }
        return kind == .image ? "image.png" : "file"
    }

    // MARK: 数据 / 路径解析

    static func decodeDataURL(_ string: String, maxBytes: Int) -> (data: Data, mime: String?)? {
        guard string.hasPrefix("data:"), let comma = string.firstIndex(of: ",") else { return nil }
        let headerStart = string.index(string.startIndex, offsetBy: 5)
        let header = String(string[headerStart..<comma])
        let payload = String(string[string.index(after: comma)...])
        let parts = header.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        let mime = parts.first.flatMap { $0.isEmpty ? nil : $0 }
        let isBase64 = parts.dropFirst().contains { $0.lowercased() == "base64" }
        let data: Data?
        if isBase64 {
            data = Data(base64Encoded: payload, options: [.ignoreUnknownCharacters])
        } else if let decoded = payload.removingPercentEncoding {
            data = Data(decoded.utf8)
        } else {
            data = Data(payload.utf8)
        }
        guard let data, !data.isEmpty, data.count <= maxBytes else { return nil }
        return (data, mime ?? detectMimeFromMagic(data))
    }

    static func extractPayloadBytes(_ raw: Data, maxBytes: Int) -> (data: Data, mime: String?)? {
        guard !raw.isEmpty else { return nil }
        if raw.first == UInt8(ascii: "{") {
            if let value = try? JSONSerialization.jsonObject(with: raw, options: [.fragmentsAllowed]),
               let dict = value as? [String: Any] {
                let mime = nonEmptyString(dict["mime_type"]) ?? nonEmptyString(dict["content_type"])
                for key in ["data_base64", "content_base64", "content", "data"] {
                    guard let text = nonEmptyString(dict[key]) else { continue }
                    let pure: String
                    if text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") {
                        pure = String(text[text.index(after: comma)...])
                    } else {
                        pure = text
                    }
                    if let decoded = Data(base64Encoded: pure, options: [.ignoreUnknownCharacters]),
                       !decoded.isEmpty,
                       decoded.count <= maxBytes {
                        return (decoded, detectMimeFromMagic(decoded) ?? mime)
                    }
                }
            }
        }
        if raw.count <= maxBytes {
            return (raw, detectMimeFromMagic(raw))
        }
        return nil
    }

    static func formatFSErrorDetail(_ value: Any) -> String {
        if value is NSNull { return "" }
        if let dict = value as? [String: Any] {
            for key in ["error", "message", "detail", "msg"] {
                if let text = nonEmptyString(dict[key]) { return String(text.prefix(180)) }
            }
        }
        if let text = nonEmptyString(value) { return String(text.prefix(180)) }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
           let text = String(data: data, encoding: .utf8) {
            return String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(180))
        }
        return ""
    }

    // MARK: 媒体候选收集

    static func candidates(from root: Any) -> [MuseMediaCandidate] {
        var out: [MuseMediaCandidate] = []
        var seen: Set<String> = []
        collectRecursive(root, depth: 0, out: &out, seen: &seen)
        return out
    }

    static func append(
        _ candidate: MuseMediaCandidate,
        to out: inout [MuseMediaCandidate],
        seen: inout Set<String>
    ) {
        if seen.insert(candidate.dedupKey).inserted {
            out.append(candidate)
            return
        }
        guard let index = out.firstIndex(where: { $0.dedupKey == candidate.dedupKey }) else { return }
        let existing = out[index]
        out[index] = MuseMediaCandidate(
            dedupKey: existing.dedupKey,
            kind: existing.kind == .file && candidate.kind != .file ? candidate.kind : existing.kind,
            mimeType: existing.mimeType ?? candidate.mimeType,
            name: existing.name ?? candidate.name,
            source: existing.source,
            fallbackHTTPURL: existing.fallbackHTTPURL ?? candidate.fallbackHTTPURL
        )
    }

    private static func collectRecursive(
        _ node: Any,
        depth: Int,
        out: inout [MuseMediaCandidate],
        seen: inout Set<String>
    ) {
        if depth > 16 || out.count >= 64 { return }
        if let array = node as? [Any] {
            for item in array { collectRecursive(item, depth: depth + 1, out: &out, seen: &seen) }
            return
        }
        guard let map = node as? [String: Any] else { return }

        let ptype = (nonEmptyString(map["type"]) ?? nonEmptyString(map["kind"]) ?? "").lowercased()
        let (variantURL, variantMime, variantPath) = extractVariantsForNode(map)
        let mime = nonEmptyString(map["mime_type"])
            ?? nonEmptyString(map["media_type"])
            ?? nonEmptyString(map["content_type"])
            ?? nonEmptyString(map["mimeType"])
            ?? variantMime
        let name = nonEmptyString(map["filename"])
            ?? nonEmptyString(map["file_name"])
            ?? nonEmptyString(map["name"])
            ?? nonEmptyString(map["title"])
            ?? nonEmptyString(map["alt"])
            ?? nonEmptyString(map["label"])

        if ptype == "tool_call" {
            if let result = map["result"] as? [String: Any],
               let rawMeta = result["metadata"] {
                let meta = (parseMaybeJSONValue(rawMeta) as? [String: Any])
                    ?? (rawMeta as? [String: Any])
                if let meta {
                    let fileType = nonEmptyString(meta["file_type"])
                    if let paths = meta["file_paths"] as? [Any] {
                        for rawPath in paths {
                            if let path = nonEmptyString(rawPath) {
                                pushDaemonCandidate(
                                    rawPath: path,
                                    hintedType: fileType,
                                    hintedMime: nil,
                                    hintedName: nil,
                                    fallbackHTTPURL: nil,
                                    out: &out,
                                    seen: &seen
                                )
                            }
                        }
                    }
                    if let output = meta["output"] {
                        extractMediaPathsFromMetadataOutput(output, depth: 0, out: &out, seen: &seen)
                    }
                }
            }
        }

        if ptype == "text", let text = nonEmptyString(map["text"]) {
            for candidate in markdownRelativeDaemonImages(in: text)
                + bracketMediaTags(in: text)
                + markdownMedia(in: text) {
                append(candidate, to: &out, seen: &seen)
            }
        }

        let rawBase64: String? = {
            if let value = nonEmptyString(map["data_base64"])
                ?? nonEmptyString(map["b64_json"])
                ?? nonEmptyString(map["base64"]) {
                return value
            }
            let typedBase64 = ["image", "base64", "video", "audio"].contains(ptype)
                || (mime.map { $0.hasPrefix("image/") || $0.hasPrefix("video/") || $0.hasPrefix("audio/") } ?? false)
            if typedBase64, let value = nonEmptyString(map["data"]) { return value }
            if let source = map["source"] as? [String: Any],
               (nonEmptyString(source["type"]) ?? "").lowercased() == "base64",
               let value = nonEmptyString(source["data"]) {
                return value
            }
            return nil
        }()
        let sourceMime: String? = {
            if let source = map["source"] as? [String: Any] {
                return nonEmptyString(source["media_type"]) ?? nonEmptyString(source["mime_type"])
            }
            return nil
        }()
        let effectiveMime = mime ?? sourceMime

        let urlField: String? = {
            if let value = nonEmptyString(map["url"]) { return value }
            if let imageURL = map["image_url"] {
                if let text = nonEmptyString(imageURL) { return text }
                if let dict = imageURL as? [String: Any], let text = nonEmptyString(dict["url"]) { return text }
            }
            for key in ["data_url", "href", "src", "uri", "file_url", "download_url", "media_url"] {
                if let value = nonEmptyString(map[key]) { return value }
            }
            return nil
        }()

        let pathField: String? = {
            for key in [
                "path", "file_path", "fs_path", "local_path", "relative_path",
                "image_path", "media_path", "output_path"
            ] {
                if let value = nonEmptyString(map[key]) { return value }
            }
            return variantPath
        }()

        var handled = false

        if let b64 = rawBase64 {
            let dataURL: String
            if b64.hasPrefix("data:") {
                dataURL = b64
            } else {
                let m = effectiveMime
                    ?? name.flatMap { inferMimeFromExtension($0) }
                    ?? "image/png"
                dataURL = "data:\(m);base64,\(b64)"
            }
            let kind = classifyKind(path: dataURL, mime: effectiveMime, name: name)
            let dedup = "b64:\(dataURL.count):\(String(dataURL.prefix(64)))"
            append(
                MuseMediaCandidate(
                    dedupKey: dedup,
                    kind: kind,
                    mimeType: effectiveMime,
                    name: name,
                    source: .dataURL(dataURL),
                    fallbackHTTPURL: variantURL
                ),
                to: &out,
                seen: &seen
            )
            handled = true
        }

        if !handled, let urlField {
            if urlField.hasPrefix("data:") {
                let kind = classifyKind(path: urlField, mime: effectiveMime, name: name)
                let dedup = "data:\(urlField.count):\(String(urlField.prefix(64)))"
                append(
                    MuseMediaCandidate(
                        dedupKey: dedup,
                        kind: kind,
                        mimeType: effectiveMime,
                        name: name,
                        source: .dataURL(urlField),
                        fallbackHTTPURL: variantURL
                    ),
                    to: &out,
                    seen: &seen
                )
                handled = true
            } else if isMuseDaemonRefString(urlField) {
                pushDaemonCandidate(
                    rawPath: urlField,
                    hintedType: ptype,
                    hintedMime: effectiveMime,
                    hintedName: name,
                    fallbackHTTPURL: variantURL,
                    out: &out,
                    seen: &seen
                )
                handled = true
            } else if urlField.hasPrefix("https://") || urlField.hasPrefix("http://") {
                var kind = classifyKind(path: urlField, mime: effectiveMime, name: name)
                let hasMediaType = [
                    "image", "image_url", "video", "audio", "file", "file_ref",
                    "attachment", "artifact", "media"
                ].contains(ptype) || map["image_url"] != nil
                let lowURL = urlField.lowercased()
                let looksDownload = lowURL.contains("/download")
                    || lowURL.contains("download=1")
                    || urlField.contains("media_grant=")
                if hasMediaType || kind == .image || looksDownload {
                    if kind == .file && (ptype.hasPrefix("image") || map["image_url"] != nil) {
                        kind = .image
                    }
                    append(
                        MuseMediaCandidate(
                            dedupKey: "url:\(urlField)",
                            kind: kind,
                            mimeType: effectiveMime,
                            name: name,
                            source: .httpURL(urlField),
                            fallbackHTTPURL: variantURL
                        ),
                        to: &out,
                        seen: &seen
                    )
                    handled = true
                }
            }
        }

        if !handled, let pathField {
            let inferred = classifyKind(path: pathField, mime: effectiveMime, name: name)
            let isMediaRef = [
                "image", "video", "audio", "file", "file_ref",
                "attachment", "artifact", "media"
            ].contains(ptype)
                || inferred == .image
                || map["image_path"] != nil
                || map["media_path"] != nil
                || variantURL != nil
            if isMediaRef {
                pushDaemonCandidate(
                    rawPath: pathField,
                    hintedType: ptype,
                    hintedMime: effectiveMime,
                    hintedName: name,
                    fallbackHTTPURL: variantURL,
                    out: &out,
                    seen: &seen
                )
                handled = true
            }
        }

        if !handled, let variantURL {
            let inferred = classifyKind(path: variantURL, mime: effectiveMime, name: name)
            let kind: MuseChatMediaKind
            if inferred == .file {
                kind = ptype == "video" || ptype == "audio" ? .file : .image
            } else {
                kind = inferred
            }
            append(
                MuseMediaCandidate(
                    dedupKey: "url:\(variantURL)",
                    kind: kind,
                    mimeType: effectiveMime,
                    name: name,
                    source: .httpURL(variantURL),
                    fallbackHTTPURL: nil
                ),
                to: &out,
                seen: &seen
            )
        }

        for key in [
            "payload", "content", "messages", "chat_events", "events", "resources",
            "attachments", "files", "media", "variants", "widgets", "placeholders",
            "transcript", "items", "images", "artifacts", "tool_result", "tool_call",
            "tool_calls", "result", "output", "part", "parts", "block", "blocks",
            "elements", "entries", "attachment", "file", "image", "data", "message",
            "delta", "metadata", "message", "stdout"
        ] {
            guard let child = map[key] else { continue }
            if let parsed = parseMaybeJSONValue(child) {
                collectRecursive(parsed, depth: depth + 1, out: &out, seen: &seen)
            } else {
                collectRecursive(child, depth: depth + 1, out: &out, seen: &seen)
            }
        }
    }

    private static func pushDaemonCandidate(
        rawPath: String,
        hintedType: String?,
        hintedMime: String?,
        hintedName: String?,
        fallbackHTTPURL: String?,
        out: inout [MuseMediaCandidate],
        seen: inout Set<String>
    ) {
        guard let rel = normalizeDaemonRelPath(rawPath) else { return }
        let mime = hintedMime ?? inferMimeFromExtension(rel)
        var kind = classifyKind(path: rel, mime: mime, name: hintedName)
        if kind == .file {
            switch hintedType?.lowercased() {
            case "image", "media": kind = .image
            case "video", "audio": kind = .file
            default: break
            }
        }
        append(
            MuseMediaCandidate(
                dedupKey: "daemon:\(rel)",
                kind: kind,
                mimeType: mime,
                name: hintedName ?? basename(rel),
                source: .daemonPath(rel),
                fallbackHTTPURL: fallbackHTTPURL
            ),
            to: &out,
            seen: &seen
        )
    }

    private static func extractVariantsForNode(
        _ map: [String: Any]
    ) -> (url: String?, mime: String?, path: String?) {
        if let variants = map["variants"] as? [String: Any] {
            let url = nonEmptyString(variants["original"])
                ?? nonEmptyString(variants["thumbnail"])
            if let url, url.hasPrefix("https://") || url.hasPrefix("http://") {
                return (url, nil, nil)
            }
        }
        for key in ["media", "metadata"] {
            if let child = map[key] {
                let result = extractVariantsFromMediaObject(child)
                if result.url != nil { return result }
            }
        }
        return (nil, nil, nil)
    }

    private static func extractVariantsFromMediaObject(
        _ raw: Any
    ) -> (url: String?, mime: String?, path: String?) {
        guard let parsed = parseMaybeJSONValue(raw),
              let dict = parsed as? [String: Any] else { return (nil, nil, nil) }
        if let inner = dict["media"] {
            let result = extractVariantsFromMediaObject(inner)
            if result.url != nil { return result }
        }
        let mime = nonEmptyString(dict["mime_type"])
            ?? nonEmptyString(dict["media_type"])
            ?? nonEmptyString(dict["content_type"])
            ?? nonEmptyString(dict["mimeType"])
        let path = nonEmptyString(dict["path"])
        var bestURL: String?
        if let variants = dict["variants"] as? [String: Any] {
            let url = nonEmptyString(variants["original"])
                ?? nonEmptyString(variants["thumbnail"])
            if let url, url.hasPrefix("https://") || url.hasPrefix("http://") {
                bestURL = url
            }
        }
        return (bestURL, mime, path)
    }

    private static func extractMediaPathsFromMetadataOutput(
        _ raw: Any,
        depth: Int,
        out: inout [MuseMediaCandidate],
        seen: inout Set<String>
    ) {
        if depth > 3 { return }
        let parsed: [String: Any]
        if let dict = raw as? [String: Any] {
            parsed = dict
        } else if let text = raw as? String,
                  let value = parseMaybeJSONValue(text) as? [String: Any] {
            parsed = value
        } else {
            return
        }
        let mediaType = nonEmptyString(parsed["media_type"]) ?? "image"
        if let paths = parsed["media_paths"] as? [Any] {
            for item in paths {
                if let path = nonEmptyString(item) {
                    pushDaemonCandidate(
                        rawPath: path,
                        hintedType: mediaType,
                        hintedMime: nil,
                        hintedName: nil,
                        fallbackHTTPURL: nil,
                        out: &out,
                        seen: &seen
                    )
                }
            }
        }
        for key in ["output", "stdout"] {
            if let child = parsed[key] {
                extractMediaPathsFromMetadataOutput(child, depth: depth + 1, out: &out, seen: &seen)
            }
        }
    }

    static func markdownRelativeDaemonImages(in text: String) -> [MuseMediaCandidate] {
        var out: [MuseMediaCandidate] = []
        var seen: Set<String> = []
        let chars = Array(text)
        var i = 0
        while i + 3 < chars.count {
            let isImage = chars[i] == "!" && chars[i + 1] == "["
            let isLink = chars[i] == "[" && (i == 0 || chars[i - 1] != "!")
            if isImage || isLink {
                let labelStart = isImage ? i + 2 : i + 1
                var j = labelStart
                var closeBracket: Int?
                while j + 1 < chars.count {
                    if chars[j] == "]" && chars[j + 1] == "(" {
                        closeBracket = j
                        break
                    }
                    j += 1
                }
                if let closeBracket {
                    let label = String(chars[labelStart..<closeBracket])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !label.contains("\n") {
                        let urlStart = closeBracket + 2
                        var k = urlStart
                        var closeParen: Int?
                        while k < chars.count {
                            if chars[k] == ")" {
                                closeParen = k
                                break
                            }
                            k += 1
                        }
                        if let closeParen {
                            let rawTarget = String(chars[urlStart..<closeParen])
                            let target = rawTarget
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .split(whereSeparator: \.isWhitespace)
                                .first
                                .map(String.init)?
                                .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                                ?? ""
                            if isMuseDaemonRefString(target) {
                                let inferred = classifyKind(
                                    path: target,
                                    mime: nil,
                                    name: label.isEmpty ? nil : label
                                )
                                let include = isImage
                                    || target.contains("/fs/raw/")
                                    || target.contains("/media/raw/")
                                    || target.hasPrefix("sandbox://")
                                    || target.hasPrefix("workspace/")
                                    || target.hasPrefix("/home/hatch/")
                                    || inferred != .file
                                if include {
                                    let hintedType = isImage && inferred == .file ? "image" : nil
                                    pushDaemonCandidate(
                                        rawPath: target,
                                        hintedType: hintedType,
                                        hintedMime: nil,
                                        hintedName: label.isEmpty ? nil : label,
                                        fallbackHTTPURL: nil,
                                        out: &out,
                                        seen: &seen
                                    )
                                }
                            }
                            i = closeParen + 1
                            continue
                        }
                    }
                }
            }
            i += 1
        }
        return out
    }

    static func markdownMedia(in text: String) -> [MuseMediaCandidate] {
        var out: [MuseMediaCandidate] = []
        var seen: Set<String> = []
        let chars = Array(text)
        var i = 0
        while i + 3 < chars.count {
            let isImage = chars[i] == "!" && chars[i + 1] == "["
            let isLink = chars[i] == "[" && (i == 0 || chars[i - 1] != "!")
            if isImage || isLink {
                let labelStart = isImage ? i + 2 : i + 1
                var j = labelStart
                var closeBracket: Int?
                while j + 1 < chars.count {
                    if chars[j] == "]" && chars[j + 1] == "(" {
                        closeBracket = j
                        break
                    }
                    j += 1
                }
                if let closeBracket {
                    let label = String(chars[labelStart..<closeBracket])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !label.contains("\n") {
                        let urlStart = closeBracket + 2
                        var k = urlStart
                        var closeParen: Int?
                        while k < chars.count {
                            if chars[k] == ")" {
                                closeParen = k
                                break
                            }
                            k += 1
                        }
                        if let closeParen {
                            let target = String(chars[urlStart..<closeParen])
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .split(whereSeparator: \.isWhitespace)
                                .first
                                .map(String.init)?
                                .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                                ?? ""
                            if target.hasPrefix("http://") || target.hasPrefix("https://") {
                                let looksMedia = looksLikeMediaURL(target)
                                if isImage || looksMedia {
                                    let kind: MuseChatMediaKind = isImage
                                        ? .image
                                        : classifyKind(path: target, mime: nil, name: label.isEmpty ? nil : label)
                                    let name = label.isEmpty ? basename(target) : label
                                    append(
                                        MuseMediaCandidate(
                                            dedupKey: "url:\(target)",
                                            kind: kind,
                                            mimeType: inferMimeFromExtension(target),
                                            name: name,
                                            source: .httpURL(target),
                                            fallbackHTTPURL: nil
                                        ),
                                        to: &out,
                                        seen: &seen
                                    )
                                }
                            } else if target.hasPrefix("data:") && isImage {
                                let dedup = "data:\(target.count):\(String(target.prefix(64)))"
                                append(
                                    MuseMediaCandidate(
                                        dedupKey: dedup,
                                        kind: .image,
                                        mimeType: nil,
                                        name: label.isEmpty ? nil : label,
                                        source: .dataURL(target),
                                        fallbackHTTPURL: nil
                                    ),
                                    to: &out,
                                    seen: &seen
                                )
                            }
                            i = closeParen + 1
                            continue
                        }
                    }
                }
            }
            i += 1
        }
        return out
    }

    private static func looksLikeMediaURL(_ url: String) -> Bool {
        let low = url.lowercased()
        if low.contains("media_grant=") || low.contains("/download") || low.contains("download=1") {
            return true
        }
        let clean = low.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? low
        guard let dot = clean.lastIndex(of: ".") else { return false }
        let ext = String(clean[clean.index(after: dot)...])
        return [
            "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "svg",
            "pdf", "txt", "md", "json", "csv", "zip", "doc", "docx", "xls", "xlsx",
            "ppt", "pptx", "mp3", "wav", "ogg", "m4a", "mp4", "mov", "webm"
        ].contains(ext)
    }

    static func bracketMediaTags(in text: String) -> [MuseMediaCandidate] {
        var out: [MuseMediaCandidate] = []
        var seen: Set<String> = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i] == "[" && (i == 0 || chars[i - 1] != "!") {
                var j = i + 1
                var closeBracket: Int?
                while j < chars.count {
                    if chars[j] == "\n" || chars[j] == "[" { break }
                    if chars[j] == "]" {
                        closeBracket = j
                        break
                    }
                    j += 1
                }
                if let closeBracket {
                    let followedByParen = closeBracket + 1 < chars.count && chars[closeBracket + 1] == "("
                    let inner = String(chars[(i + 1)..<closeBracket])
                    if !followedByParen && !inner.contains("[") && !inner.contains("\n") {
                        if let cand = parseBracketTag(inner) {
                            append(cand, to: &out, seen: &seen)
                            i = closeBracket + 1
                            continue
                        }
                    }
                }
            }
            i += 1
        }
        return out
    }

    private static func parseBracketTag(_ inner: String) -> MuseMediaCandidate? {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 4 { return nil }
        let low = trimmed.lowercased()
        if low.hasPrefix("image:") || low.hasPrefix("file:") {
            let isImageTag = low.hasPrefix("image:")
            let prefixLength = 6
            let rest = String(trimmed.dropFirst(prefixLength))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = rest.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { return nil }
            let mime = String(parts[0])
            let pathString = String(parts[1])
            if isImageTag && !mime.lowercased().hasPrefix("image/") { return nil }
            if pathString.isEmpty { return nil }
            if pathString.hasPrefix("https://") || pathString.hasPrefix("http://") {
                let kind = isImageTag
                    ? MuseChatMediaKind.image
                    : classifyKind(path: pathString, mime: mimeValue(mime), name: nil)
                return MuseMediaCandidate(
                    dedupKey: "url:\(pathString)",
                    kind: kind,
                    mimeType: mime,
                    name: basename(pathString),
                    source: .httpURL(pathString),
                    fallbackHTTPURL: nil
                )
            }
            guard let rel = normalizeDaemonRelPath(pathString) else { return nil }
            if isImageTag {
                let name = isHex16ImageFilename(rel)?.shortName ?? basename(rel)
                return MuseMediaCandidate(
                    dedupKey: "daemon:\(rel)",
                    kind: .image,
                    mimeType: mime,
                    name: name,
                    source: .daemonPath(rel),
                    fallbackHTTPURL: nil
                )
            }
            let kind = classifyKind(path: rel, mime: mimeValue(mime), name: nil)
            return MuseMediaCandidate(
                dedupKey: "daemon:\(rel)",
                kind: kind,
                mimeType: mime,
                name: basename(rel),
                source: .daemonPath(rel),
                fallbackHTTPURL: nil
            )
        }
        if let (pathString, shortName) = isHex16ImageFilename(trimmed) {
            guard let rel = normalizeDaemonRelPath(pathString) else { return nil }
            let mime = inferMimeFromExtension(rel) ?? "image/png"
            return MuseMediaCandidate(
                dedupKey: "daemon:\(rel)",
                kind: .image,
                mimeType: mime,
                name: shortName,
                source: .daemonPath(rel),
                fallbackHTTPURL: nil
            )
        }
        return nil
    }

    private static func mimeValue(_ raw: String) -> String? {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
    }
}

// MARK: - 临时文件

enum MuseMediaFileStore {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MuseChatMedia", isDirectory: true)
    }

    static func ensureDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func safeFilename(_ raw: String, mimeType: String? = nil) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: slash)...])
        }
        if name.isEmpty { name = "file" }
        let cleaned = String(name.map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-") {
                return ch
            }
            return "_"
        })
        var safe = cleaned.isEmpty ? "file" : cleaned
        if safe.count > 120 { safe = String(safe.prefix(120)) }
        if !safe.contains("."), let ext = MuseMediaCollector.preferredExtension(forMime: mimeType) {
            safe += "." + ext
        }
        return safe
    }

    static func writeTemporary(data: Data, filename: String, mimeType: String? = nil) -> URL? {
        ensureDirectory()
        let safe = safeFilename(filename, mimeType: mimeType)
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(safe)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static func copyTemporary(from source: URL, filename: String, mimeType: String? = nil) -> URL? {
        ensureDirectory()
        let safe = safeFilename(filename, mimeType: mimeType)
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(safe)
            try FileManager.default.copyItem(at: source, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    static func size(of url: URL) -> Int? {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize {
            return size
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let number = attributes[.size] as? NSNumber {
            return number.intValue
        }
        return nil
    }
}

// MARK: - 拉取图片 / 文件

@MainActor
enum MuseMediaHTTP {
    private static let sessionConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        return configuration
    }()

    private static let session = URLSession(configuration: sessionConfiguration)

    private static func session(for profileID: UUID) -> URLSession {
        ProfileProxySupport.session(
            for: profileID,
            base: sessionConfiguration,
            shared: session
        )
    }

    static func fetch(
        profileID: UUID,
        urlString: String,
        cookieHeader: String,
        maxBytes: Int
    ) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        if urlString.contains("media_grant=") {
            if let data = await fetchOnce(
                profileID: profileID,
                url: url,
                cookieHeader: nil,
                maxBytes: maxBytes
            ) {
                return data
            }
            if !cookieHeader.isEmpty && isFirstParty(url) {
                return await fetchOnce(
                    profileID: profileID,
                    url: url,
                    cookieHeader: cookieHeader,
                    maxBytes: maxBytes
                )
            }
            return nil
        }
        let cookie = isFirstParty(url) ? cookieHeader : ""
        return await fetchOnce(
            profileID: profileID,
            url: url,
            cookieHeader: cookie,
            maxBytes: maxBytes
        )
    }

    private static func fetchOnce(
        profileID: UUID,
        url: URL,
        cookieHeader: String?,
        maxBytes: Int
    ) async -> Data? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("https://muse.ai", forHTTPHeaderField: "Origin")
        request.setValue("https://muse.ai/", forHTTPHeaderField: "Referer")
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        guard let (data, response) = try? await session(for: profileID).data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty,
              data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private static func isFirstParty(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "muse.ai"
            || host.hasSuffix(".muse.ai")
            || host.hasSuffix(".metaaivm.com")
            || host.hasSuffix(".meta.ai")
    }
}

// MARK: - 走 Noise 连接的 /fs/* 与媒体解析

extension MuseNoiseConnection {
    private static func mediaError(_ message: String) -> NSError {
        NSError(domain: "MuseChatMedia", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func sendMuseFSWrite(
        path: String,
        dataBase64: String,
        overwrite: Bool,
        append: Bool,
        createParent: Bool,
        timeout: TimeInterval
    ) async throws -> (status: UInt64, json: Any) {
        let body: [String: Any] = [
            "path": path,
            "data_base64": dataBase64,
            "overwrite": overwrite,
            "append": append,
            "create_parent": createParent
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        let result = try await unary(
            service: 0,
            verb: "POST",
            path: "/fs/write",
            body: data,
            timeout: timeout
        )
        let json: Any
        if result.data.isEmpty {
            json = NSNull()
        } else if let parsed = try? JSONSerialization.jsonObject(
            with: result.data,
            options: [.fragmentsAllowed]
        ) {
            json = parsed
        } else {
            json = String(decoding: result.data, as: UTF8.self)
        }
        return (result.status, json)
    }

    private func uploadMuseChunkedBytes(
        relPath: String,
        filename: String,
        rawBytes: Data
    ) async throws -> Void {
        var writePath = "/\(relPath)"
        if rawBytes.isEmpty {
            var response = try await sendMuseFSWrite(
                path: writePath,
                dataBase64: "",
                overwrite: true,
                append: false,
                createParent: true,
                timeout: 20
            )
            if response.status == 400 {
                response = try await sendMuseFSWrite(
                    path: relPath,
                    dataBase64: "",
                    overwrite: true,
                    append: false,
                    createParent: true,
                    timeout: 20
                )
            }
            if !(200..<300).contains(Int(response.status)) {
                let detail = MuseMediaCollector.formatFSErrorDetail(response.json)
                throw Self.mediaError(
                    detail.isEmpty
                        ? "Muse 写入空文件「\(filename)」返回 HTTP \(response.status)"
                        : "Muse 写入空文件「\(filename)」返回 HTTP \(response.status)：\(detail)"
                )
            }
            return
        }

        var needSingleWriteFallback = false
        var lastAppendError: (status: UInt64, json: Any) = (400, NSNull())
        let chunks = stride(from: 0, to: rawBytes.count, by: MuseMediaLimits.fsChunkBytes).map { start in
            rawBytes.subdata(in: start..<min(start + MuseMediaLimits.fsChunkBytes, rawBytes.count))
        }
        for (index, chunk) in chunks.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            let base64 = chunk.base64EncodedString()
            var response = try await sendMuseFSWrite(
                path: writePath,
                dataBase64: base64,
                overwrite: index == 0,
                append: index > 0,
                createParent: index == 0,
                timeout: 30
            )
            if response.status == 400 && index == 0 && writePath != relPath {
                let retry = try await sendMuseFSWrite(
                    path: relPath,
                    dataBase64: base64,
                    overwrite: true,
                    append: false,
                    createParent: true,
                    timeout: 30
                )
                if (200..<300).contains(Int(retry.status)) {
                    writePath = relPath
                }
                response = retry
            }
            if response.status == 400 && index > 0 {
                lastAppendError = response
                needSingleWriteFallback = true
                break
            }
            if !(200..<300).contains(Int(response.status)) {
                let detail = MuseMediaCollector.formatFSErrorDetail(response.json)
                throw Self.mediaError(
                    detail.isEmpty
                        ? "Muse 分片上传「\(filename)」返回 HTTP \(response.status)"
                        : "Muse 分片上传「\(filename)」返回 HTTP \(response.status)：\(detail)"
                )
            }
        }

        if needSingleWriteFallback {
            if rawBytes.count > MuseMediaLimits.singleWriteFallbackMax {
                let detail = MuseMediaCollector.formatFSErrorDetail(lastAppendError.json)
                throw Self.mediaError(
                    detail.isEmpty
                        ? "Muse 分片追加上传「\(filename)」返回 HTTP \(lastAppendError.status)"
                        : "Muse 分片追加上传「\(filename)」返回 HTTP \(lastAppendError.status)：\(detail)"
                )
            }
            let fullBase64 = rawBytes.base64EncodedString()
            var response = try await sendMuseFSWrite(
                path: writePath,
                dataBase64: fullBase64,
                overwrite: true,
                append: false,
                createParent: true,
                timeout: 45
            )
            if response.status == 400 && writePath != relPath {
                response = try await sendMuseFSWrite(
                    path: relPath,
                    dataBase64: fullBase64,
                    overwrite: true,
                    append: false,
                    createParent: true,
                    timeout: 45
                )
            }
            if !(200..<300).contains(Int(response.status)) {
                let detail = MuseMediaCollector.formatFSErrorDetail(response.json)
                throw Self.mediaError(
                    detail.isEmpty
                        ? "Muse 上传「\(filename)」返回 HTTP \(response.status)"
                        : "Muse 上传「\(filename)」返回 HTTP \(response.status)：\(detail)"
                )
            }
        }
    }

    private func buildMuseUploadRelPath(filename: String, index: Int) -> String {
        let clean = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let dotIndex = clean.lastIndex(of: ".")
        let stem: String
        let ext: String
        if let dotIndex, dotIndex > clean.startIndex {
            stem = String(clean[..<dotIndex])
            ext = String(clean[dotIndex...])
        } else {
            stem = clean
            ext = ""
        }
        let safeStemRaw = String(stem.map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-") {
                return ch
            }
            return "_"
        }.prefix(48))
        let safeStem = safeStemRaw.isEmpty ? "file" : safeStemRaw
        let safeExt = String(ext.filter { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == ".")
        }.prefix(16))
        let tag = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6)).lowercased()
        return "workspace/user/files/\(safeStem)_\(index)_\(tag)\(safeExt)"
    }

    func uploadMuseAttachments(_ attachments: [MuseUploadAttachment]) async throws -> [[String: Any]] {
        if attachments.count > MuseMediaLimits.maxCount {
            throw Self.mediaError("一条消息最多 12 个附件")
        }
        var items: [[String: Any]] = []
        items.reserveCapacity(attachments.count + 1)
        var inlineImageBytes = 0
        for (index, attachment) in attachments.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            let mimeRaw = attachment.mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
            let mime = mimeRaw.isEmpty ? "application/octet-stream" : mimeRaw
            let relPath = buildMuseUploadRelPath(filename: attachment.name, index: index)
            let rawBytes = attachment.data

            if mime.lowercased().hasPrefix("image/"),
               !rawBytes.isEmpty,
               rawBytes.count <= MuseMediaLimits.inlineSingleImageMax,
               inlineImageBytes + rawBytes.count <= MuseMediaLimits.inlineTotalImageMax {
                inlineImageBytes += rawBytes.count
                items.append([
                    "type": "image",
                    "mime_type": mime,
                    "data_base64": rawBytes.base64EncodedString(),
                    "filename": attachment.name
                ])
                continue
            }

            try await uploadMuseChunkedBytes(
                relPath: relPath,
                filename: attachment.name,
                rawBytes: rawBytes
            )
            items.append([
                "type": "file_ref",
                "mime_type": mime,
                "path": relPath,
                "filename": attachment.name
            ])
        }
        return items
    }

    func fetchDaemonFileBytes(
        rawPath: String,
        maxBytes: Int,
        allowThumbnail: Bool
    ) async -> (data: Data, mime: String?)? {
        guard let rel = MuseMediaCollector.normalizeDaemonRelPath(rawPath) else { return nil }
        var candidatePaths: [String] = [rel]
        if !rel.hasPrefix("workspace/") {
            candidatePaths.append("workspace/\(rel)")
        } else if rel.hasPrefix("workspace/") {
            let stripped = String(rel.dropFirst("workspace/".count))
            if !stripped.isEmpty { candidatePaths.append(stripped) }
        }
        var seenPaths: Set<String> = []
        candidatePaths = candidatePaths.filter { seenPaths.insert($0).inserted }

        for candidatePath in candidatePaths {
            let encoded = MuseMediaCollector.percentEncodePathSegments(candidatePath)
            guard !encoded.isEmpty else { continue }
            let rawEndpoint = "/fs/raw/\(encoded)"
            if let result = try? await unary(
                service: 0,
                verb: "GET",
                path: rawEndpoint,
                body: Data(),
                timeout: 15
            ),
               (200..<300).contains(Int(result.status)),
               let payload = MuseMediaCollector.extractPayloadBytes(result.data, maxBytes: maxBytes) {
                return payload
            }

            let absolutePath = "/\(candidatePath)"
            for readPath in [absolutePath, candidatePath] {
                guard let body = try? JSONSerialization.data(withJSONObject: ["path": readPath]) else {
                    continue
                }
                if let result = try? await unary(
                    service: 0,
                    verb: "POST",
                    path: "/fs/read",
                    body: body,
                    timeout: 15
                ),
                   (200..<300).contains(Int(result.status)),
                   let payload = MuseMediaCollector.extractPayloadBytes(result.data, maxBytes: maxBytes) {
                    return payload
                }
            }

            if allowThumbnail {
                let thumbEndpoint = "/fs/thumbnail/\(encoded)"
                if let result = try? await unary(
                    service: 0,
                    verb: "GET",
                    path: thumbEndpoint,
                    body: Data(),
                    timeout: 12
                ),
                   (200..<300).contains(Int(result.status)),
                   let payload = MuseMediaCollector.extractPayloadBytes(result.data, maxBytes: maxBytes) {
                    return payload
                }
            }
        }
        return nil
    }

    func resolveMuseMediaCandidates(
        _ candidates: [MuseMediaCandidate],
        cookieHeader: String,
        profileID: UUID
    ) async -> [MuseChatMediaItem] {
        var items: [MuseChatMediaItem] = []
        var seenKeys: Set<String> = []
        var seenURLs: Set<String> = []
        for candidate in candidates {
            if items.count >= MuseMediaLimits.maxCount { break }
            if Task.isCancelled { break }
            guard seenKeys.insert(candidate.dedupKey).inserted else { continue }
            let maxBytes = candidate.kind == .image
                ? MuseMediaLimits.imageFetchMax
                : MuseMediaLimits.fileFetchMax

            switch candidate.source {
            case .dataURL(let dataURL):
                guard !seenURLs.contains(dataURL) else { continue }
                guard let decoded = MuseMediaCollector.decodeDataURL(dataURL, maxBytes: maxBytes) else {
                    continue
                }
                let mime = candidate.mimeType
                    ?? decoded.mime
                    ?? MuseMediaCollector.detectMimeFromMagic(decoded.data)
                    ?? "application/octet-stream"
                let refined = MuseMediaCollector.classifyKind(
                    path: candidate.name,
                    mime: mime,
                    name: candidate.name
                )
                let finalKind = candidate.kind == .image && refined == .file ? .image : refined
                let name = candidate.name
                    ?? MuseMediaCollector.defaultFilename(kind: finalKind, mime: mime)
                guard let local = MuseMediaFileStore.writeTemporary(
                    data: decoded.data,
                    filename: name,
                    mimeType: mime
                ) else { continue }
                seenURLs.insert(dataURL)
                items.append(
                    MuseChatMediaItem(
                        id: candidate.dedupKey,
                        kind: finalKind,
                        filename: name,
                        mimeType: mime,
                        sizeBytes: decoded.data.count,
                        localURL: local,
                        remoteURL: nil,
                        direction: .incoming,
                        state: .received
                    )
                )

            case .daemonPath(let path):
                if let fetched = await fetchDaemonFileBytes(
                    rawPath: path,
                    maxBytes: maxBytes,
                    allowThumbnail: candidate.kind == .image
                ) {
                    let mime = candidate.mimeType
                        ?? fetched.mime
                        ?? MuseMediaCollector.inferMimeFromExtension(path)
                        ?? "application/octet-stream"
                    let refined = MuseMediaCollector.classifyKind(
                        path: path,
                        mime: mime,
                        name: candidate.name
                    )
                    let finalKind = candidate.kind == .image && refined == .file ? .image : refined
                    let name = candidate.name
                        ?? MuseMediaCollector.basename(path)
                        ?? MuseMediaCollector.defaultFilename(kind: finalKind, mime: mime)
                    if let local = MuseMediaFileStore.writeTemporary(
                        data: fetched.data,
                        filename: name,
                        mimeType: mime
                    ) {
                        items.append(
                            MuseChatMediaItem(
                                id: candidate.dedupKey,
                                kind: finalKind,
                                filename: name,
                                mimeType: mime,
                                sizeBytes: fetched.data.count,
                                localURL: local,
                                remoteURL: nil,
                                direction: .incoming,
                                state: .received
                            )
                        )
                    }
                } else if let fallback = candidate.fallbackHTTPURL, !fallback.isEmpty {
                    if let data = await MuseMediaHTTP.fetch(
                        profileID: profileID,
                        urlString: fallback,
                        cookieHeader: cookieHeader,
                        maxBytes: maxBytes
                    ) {
                        let mime = candidate.mimeType
                            ?? MuseMediaCollector.detectMimeFromMagic(data)
                            ?? MuseMediaCollector.inferMimeFromExtension(fallback)
                            ?? "application/octet-stream"
                        let refined = MuseMediaCollector.classifyKind(
                            path: fallback,
                            mime: mime,
                            name: candidate.name
                        )
                        let finalKind = candidate.kind == .image && refined == .file ? .image : refined
                        let name = candidate.name
                            ?? MuseMediaCollector.basename(fallback)
                            ?? MuseMediaCollector.defaultFilename(kind: finalKind, mime: mime)
                        if let local = MuseMediaFileStore.writeTemporary(
                            data: data,
                            filename: name,
                            mimeType: mime
                        ) {
                            items.append(
                                MuseChatMediaItem(
                                    id: candidate.dedupKey,
                                    kind: finalKind,
                                    filename: name,
                                    mimeType: mime,
                                    sizeBytes: data.count,
                                    localURL: local,
                                    remoteURL: nil,
                                    direction: .incoming,
                                    state: .received
                                )
                            )
                        }
                    } else if candidate.kind == .image, let url = URL(string: fallback) {
                        let name = candidate.name
                            ?? MuseMediaCollector.basename(fallback)
                            ?? "image"
                        items.append(
                            MuseChatMediaItem(
                                id: candidate.dedupKey,
                                kind: .image,
                                filename: name,
                                mimeType: candidate.mimeType,
                                sizeBytes: nil,
                                localURL: nil,
                                remoteURL: url,
                                direction: .incoming,
                                state: .received
                            )
                        )
                    }
                }

            case .httpURL(let rawURL):
                guard let url = URL(string: rawURL) else { continue }
                if let data = await MuseMediaHTTP.fetch(
                    profileID: profileID,
                    urlString: rawURL,
                    cookieHeader: cookieHeader,
                    maxBytes: maxBytes
                ) {
                    let mime = candidate.mimeType
                        ?? MuseMediaCollector.detectMimeFromMagic(data)
                        ?? MuseMediaCollector.inferMimeFromExtension(rawURL)
                        ?? "application/octet-stream"
                    let refined = MuseMediaCollector.classifyKind(
                        path: rawURL,
                        mime: mime,
                        name: candidate.name
                    )
                    let finalKind = candidate.kind == .image && refined == .file ? .image : refined
                    let name = candidate.name
                        ?? MuseMediaCollector.basename(rawURL)
                        ?? MuseMediaCollector.defaultFilename(kind: finalKind, mime: mime)
                    if let local = MuseMediaFileStore.writeTemporary(
                        data: data,
                        filename: name,
                        mimeType: mime
                    ) {
                        items.append(
                            MuseChatMediaItem(
                                id: candidate.dedupKey,
                                kind: finalKind,
                                filename: name,
                                mimeType: mime,
                                sizeBytes: data.count,
                                localURL: local,
                                remoteURL: nil,
                                direction: .incoming,
                                state: .received
                            )
                        )
                    }
                } else {
                    let name = candidate.name
                        ?? MuseMediaCollector.basename(rawURL)
                        ?? MuseMediaCollector.defaultFilename(kind: candidate.kind, mime: candidate.mimeType)
                    items.append(
                        MuseChatMediaItem(
                            id: candidate.dedupKey,
                            kind: candidate.kind,
                            filename: name,
                            mimeType: candidate.mimeType,
                            sizeBytes: nil,
                            localURL: nil,
                            remoteURL: url,
                            direction: .incoming,
                            state: .received
                        )
                    )
                }
            }
        }
        return items
    }
}
