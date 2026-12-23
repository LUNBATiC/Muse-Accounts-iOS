import Compression
import Foundation
import PDFKit

/// 附件正文提取：把 PDF、Word（docx）和 Excel（xlsx）附件里能读到的文字抽出来，
/// 好让直连对话和群聊把文字随消息一并发给 AI。只读附件本身，不改任何消息或账号资料。
enum AttachmentTextExtractor {
    /// 一条附件最多带上这么多字，免得把消息拖得太长。
    static let maxCharacters = 200_000

    enum Outcome: Equatable {
        case extracted(String)
        case noText
        case notSupported
    }

    /// 这个文件名（或 MIME）是不是能提取正文的 PDF、docx、xlsx。
    static func isSupported(filename: String, mimeType: String? = nil) -> Bool {
        documentKind(filename: filename, mimeType: mimeType) != nil
    }

    static func extract(data: Data, filename: String, mimeType: String? = nil) -> Outcome {
        guard let kind = documentKind(filename: filename, mimeType: mimeType) else {
            return .notSupported
        }
        let text: String?
        switch kind {
        case .pdf:
            text = extractPDF(data)
        case .docx:
            text = extractDOCX(data)
        case .xlsx:
            text = extractXLSX(data)
        }
        guard let text, !text.isEmpty else { return .noText }
        return .extracted(text)
    }

    /// 把一份附件的正文写成随消息发出的那一段，方便几位成员一起看。
    static func block(filename: String, text: String) -> String {
        "【附件「\(filename)」的文字】\n\(text)"
    }

    /// 把提取出来的几段正文接在原来的话后面；没有可提取的正文时原样返回。
    static func prompt(_ prompt: String, blocks: [String]) -> String {
        guard !blocks.isEmpty else { return prompt }
        let section = "以下是附件里提取出的文字：\n\n" + blocks.joined(separator: "\n\n")
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? section : trimmed + "\n\n" + section
    }

    // MARK: - 文件类型

    private enum DocumentKind {
        case pdf
        case docx
        case xlsx
    }

    private static func documentKind(filename: String, mimeType: String?) -> DocumentKind? {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf":
            return .pdf
        case "docx":
            return .docx
        case "xlsx":
            return .xlsx
        default:
            break
        }
        guard let mimeType else { return nil }
        switch mimeType.lowercased() {
        case "application/pdf":
            return .pdf
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document":
            return .docx
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet":
            return .xlsx
        default:
            return nil
        }
    }

    // MARK: - PDF

    private static func extractPDF(_ data: Data) -> String? {
        guard let document = PDFDocument(data: data),
              !document.isLocked,
              document.pageCount > 0 else {
            return nil
        }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let pageText = page.string ?? ""
            if !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pages.append(pageText)
            }
        }
        return normalized(pages.joined(separator: "\n\n"))
    }

    // MARK: - Word（docx）

    private static func extractDOCX(_ data: Data) -> String? {
        guard let archive = AttachmentZipArchive(data: data),
              let xmlData = archive.read("word/document.xml") else {
            return nil
        }
        let xml = String(data: xmlData, encoding: .utf8)
            ?? String(decoding: xmlData, as: UTF8.self)
        return normalized(wordText(from: xml))
    }

    private static func wordText(from xml: String) -> String {
        var output = ""
        var cursor = xml.startIndex
        while cursor < xml.endIndex,
              let open = xml.range(of: "<", range: cursor..<xml.endIndex),
              let close = xml.range(of: ">", range: open.upperBound..<xml.endIndex) {
            let tag = xml[open.lowerBound..<close.upperBound]
            let name = tagName(tag)
            let closed = tag.hasPrefix("</")
            let selfClosing = tag.hasSuffix("/>")
            if !closed, name == "w:t", !selfClosing {
                let contentStart = close.upperBound
                if let end = xml.range(of: "</w:t>", range: contentStart..<xml.endIndex) {
                    output += decodeEntities(String(xml[contentStart..<end.lowerBound]))
                    cursor = end.upperBound
                    continue
                }
            } else if closed, name == "w:p" {
                output += "\n"
            } else if !closed, name == "w:tab" {
                output += "\t"
            } else if !closed, name == "w:br" || name == "w:cr" {
                output += "\n"
            } else if closed, name == "w:tc" {
                output += "\t"
            }
            cursor = close.upperBound
        }
        return output
    }

    // MARK: - Excel（xlsx）

    private static func extractXLSX(_ data: Data) -> String? {
        guard let archive = AttachmentZipArchive(data: data) else { return nil }
        var sharedStrings: [String] = []
        if let sharedData = archive.read("xl/sharedStrings.xml") {
            let xml = String(data: sharedData, encoding: .utf8)
                ?? String(decoding: sharedData, as: UTF8.self)
            sharedStrings = sharedStringValues(from: xml)
        }
        let sheetNames = archive.entryNames
            .filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }
            .sorted()
        var sheets: [String] = []
        for name in sheetNames {
            guard let sheetData = archive.read(name) else { continue }
            let xml = String(data: sheetData, encoding: .utf8)
                ?? String(decoding: sheetData, as: UTF8.self)
            let text = worksheetText(from: xml, sharedStrings: sharedStrings)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sheets.append(text)
            }
        }
        guard !sheets.isEmpty else { return nil }
        return normalized(sheets.joined(separator: "\n\n"))
    }

    private static func sharedStringValues(from xml: String) -> [String] {
        var values: [String] = []
        var cursor = xml.startIndex
        while cursor < xml.endIndex,
              let open = xml.range(of: "<si", range: cursor..<xml.endIndex),
              let openClose = xml.range(of: ">", range: open.upperBound..<xml.endIndex) {
            let openTag = xml[open.lowerBound..<openClose.upperBound]
            guard tagName(openTag) == "si", !openTag.hasPrefix("</") else {
                cursor = openClose.upperBound
                continue
            }
            if openTag.hasSuffix("/>") {
                values.append("")
                cursor = openClose.upperBound
                continue
            }
            guard let end = xml.range(of: "</si>", range: openClose.upperBound..<xml.endIndex) else {
                break
            }
            let body = String(xml[openClose.upperBound..<end.lowerBound])
            let text = textElementContents(in: body).joined()
            values.append(decodeEntities(text))
            cursor = end.upperBound
        }
        return values
    }

    private static func worksheetText(from xml: String, sharedStrings: [String]) -> String {
        var rows: [String] = []
        var cursor = xml.startIndex
        while cursor < xml.endIndex,
              let open = xml.range(of: "<row", range: cursor..<xml.endIndex),
              let openClose = xml.range(of: ">", range: open.upperBound..<xml.endIndex) {
            let openTag = xml[open.lowerBound..<openClose.upperBound]
            guard tagName(openTag) == "row", !openTag.hasPrefix("</") else {
                cursor = openClose.upperBound
                continue
            }
            if openTag.hasSuffix("/>") {
                cursor = openClose.upperBound
                continue
            }
            guard let end = xml.range(of: "</row>", range: openClose.upperBound..<xml.endIndex) else {
                break
            }
            let body = String(xml[openClose.upperBound..<end.lowerBound])
            let cells = cellValues(from: body, sharedStrings: sharedStrings)
            let line = cells.joined(separator: "\t").trimmingCharacters(in: .whitespaces)
            if !line.isEmpty {
                rows.append(line)
            }
            cursor = end.upperBound
        }
        return rows.joined(separator: "\n")
    }

    private static func cellValues(from xml: String, sharedStrings: [String]) -> [String] {
        var values: [String] = []
        var cursor = xml.startIndex
        while cursor < xml.endIndex,
              let open = xml.range(of: "<c", range: cursor..<xml.endIndex),
              let openClose = xml.range(of: ">", range: open.upperBound..<xml.endIndex) {
            let openTag = xml[open.lowerBound..<openClose.upperBound]
            guard tagName(openTag) == "c", !openTag.hasPrefix("</") else {
                cursor = openClose.upperBound
                continue
            }
            let selfClosing = openTag.hasSuffix("/>")
            let type = attributeValue("t", in: String(openTag)) ?? ""
            var body = ""
            if !selfClosing {
                if let end = xml.range(of: "</c>", range: openClose.upperBound..<xml.endIndex) {
                    body = String(xml[openClose.upperBound..<end.lowerBound])
                    cursor = end.upperBound
                } else {
                    cursor = openClose.upperBound
                }
            } else {
                cursor = openClose.upperBound
            }
            if type == "inlineStr" {
                let inline = textElementContents(in: body).joined()
                values.append(decodeEntities(inline))
                continue
            }
            let rawValue = valueElement(in: body) ?? ""
            switch type {
            case "s":
                let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if let index = Int(trimmed), index >= 0, index < sharedStrings.count {
                    values.append(sharedStrings[index])
                } else {
                    values.append("")
                }
            case "b":
                let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                values.append(trimmed == "1" ? "TRUE" : "FALSE")
            default:
                values.append(decodeEntities(rawValue))
            }
        }
        return values
    }

    private static func textElementContents(in xml: String) -> [String] {
        var values: [String] = []
        var cursor = xml.startIndex
        while cursor < xml.endIndex,
              let open = xml.range(of: "<t", range: cursor..<xml.endIndex),
              let close = xml.range(of: ">", range: open.upperBound..<xml.endIndex) {
            let tag = xml[open.lowerBound..<close.upperBound]
            guard tagName(tag) == "t", !tag.hasPrefix("</") else {
                cursor = close.upperBound
                continue
            }
            if tag.hasSuffix("/>") {
                cursor = close.upperBound
                continue
            }
            guard let end = xml.range(of: "</t>", range: close.upperBound..<xml.endIndex) else {
                break
            }
            values.append(String(xml[close.upperBound..<end.lowerBound]))
            cursor = end.upperBound
        }
        return values
    }

    private static func valueElement(in xml: String) -> String? {
        guard let open = xml.range(of: "<v"),
              let close = xml.range(of: ">", range: open.upperBound..<xml.endIndex) else {
            return nil
        }
        let tag = xml[open.lowerBound..<close.upperBound]
        guard tagName(tag) == "v", !tag.hasSuffix("/>") else { return nil }
        guard let end = xml.range(of: "</v>", range: close.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[close.upperBound..<end.lowerBound])
    }

    // MARK: - XML 工具

    private static func tagName(_ tag: Substring) -> String {
        var inner = tag
        if inner.hasPrefix("<") { inner = inner.dropFirst() }
        if inner.hasPrefix("/") { inner = inner.dropFirst() }
        let name = inner.prefix { !$0.isWhitespace && $0 != ">" && $0 != "/" }
        return String(name)
    }

    private static func attributeValue(_ name: String, in tag: String) -> String? {
        let needle = name + "=\""
        guard let start = tag.range(of: needle) else { return nil }
        let valueStart = start.upperBound
        guard let end = tag.range(of: "\"", range: valueStart..<tag.endIndex) else { return nil }
        return String(tag[valueStart..<end.lowerBound])
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
        guard result.contains("&") else { return result }
        var output = ""
        var index = result.startIndex
        while let amp = result.range(of: "&", range: index..<result.endIndex),
              let semi = result.range(of: ";", range: amp.upperBound..<result.endIndex) {
            output += result[index..<amp.lowerBound]
            let entity = String(result[amp.upperBound..<semi.lowerBound])
            if entity == "amp" {
                output += "&"
            } else if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                if let value = UInt32(entity.dropFirst(2), radix: 16),
                   let scalar = UnicodeScalar(value) {
                    output.append(Character(scalar))
                } else {
                    output += "&\(entity);"
                }
            } else if entity.hasPrefix("#"),
                      let value = UInt32(entity.dropFirst(), radix: 10),
                      let scalar = UnicodeScalar(value) {
                output.append(Character(scalar))
            } else {
                output += "&\(entity);"
            }
            index = semi.upperBound
        }
        output += result[index..<result.endIndex]
        return output
    }

    private static func normalized(_ raw: String) -> String? {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        var previousBlank = false
        for rawLine in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if previousBlank { continue }
                previousBlank = true
                lines.append("")
            } else {
                previousBlank = false
                lines.append(line)
            }
        }
        while lines.first == "" { lines.removeFirst() }
        while lines.last == "" { lines.removeLast() }
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        return text.count > maxCharacters ? String(text.prefix(maxCharacters)) : text
    }
}

// MARK: - 最小 ZIP 读取（docx / xlsx 的正文都在 ZIP 里的 XML）

private struct AttachmentZipArchive {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let data: Data
    private let entries: [String: Entry]

    var entryNames: [String] { Array(entries.keys) }

    init?(data: Data) {
        guard let eocd = Self.findEndOfCentralDirectory(in: data),
              let total = Self.u16(data, at: eocd + 10),
              let centralOffset = Self.u32(data, at: eocd + 16) else {
            return nil
        }
        var parsed: [String: Entry] = [:]
        var offset = Int(centralOffset)
        for _ in 0..<Int(total) {
            guard let signature = Self.u32(data, at: offset), signature == 0x02014b50 else { break }
            guard let method = Self.u16(data, at: offset + 10),
                  let compressed = Self.u32(data, at: offset + 20),
                  let uncompressed = Self.u32(data, at: offset + 24),
                  let nameLength = Self.u16(data, at: offset + 28),
                  let extraLength = Self.u16(data, at: offset + 30),
                  let commentLength = Self.u16(data, at: offset + 32),
                  let localOffset = Self.u32(data, at: offset + 42) else {
                break
            }
            let nameStart = data.startIndex + offset + 46
            let nameEnd = nameStart + Int(nameLength)
            guard nameEnd <= data.endIndex else { break }
            let nameSlice = data.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameSlice, encoding: .utf8)
                ?? String(decoding: nameSlice, as: UTF8.self)
            parsed[name] = Entry(
                name: name,
                method: method,
                compressedSize: Int(compressed),
                uncompressedSize: Int(uncompressed),
                localHeaderOffset: Int(localOffset)
            )
            offset += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
        }
        guard !parsed.isEmpty else { return nil }
        self.data = data
        self.entries = parsed
    }

    func read(_ name: String) -> Data? {
        guard let entry = entries[name] else { return nil }
        let local = entry.localHeaderOffset
        guard let signature = Self.u32(data, at: local), signature == 0x04034b50 else { return nil }
        guard let nameLength = Self.u16(data, at: local + 26),
              let extraLength = Self.u16(data, at: local + 28) else {
            return nil
        }
        let dataStart = local + 30 + Int(nameLength) + Int(extraLength)
        guard dataStart >= 0, dataStart + entry.compressedSize <= data.count else { return nil }
        let start = data.startIndex + dataStart
        let compressed = data.subdata(in: start..<(start + entry.compressedSize))
        switch entry.method {
        case 0:
            return compressed
        case 8:
            return Self.inflateRaw(compressed, expectedSize: entry.uncompressedSize)
        default:
            return nil
        }
    }

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        let count = data.count
        guard count >= 22 else { return nil }
        let lowest = max(0, count - 22 - 65_535)
        var fallback: Int?
        var offset = count - 22
        while offset >= lowest {
            if u32(data, at: offset) == 0x06054b50 {
                let commentLength = Int(u16(data, at: offset + 20) ?? 0)
                if offset + 22 + commentLength == count {
                    return offset
                }
                if fallback == nil { fallback = offset }
            }
            offset -= 1
        }
        return fallback
    }

    private static func inflateRaw(_ compressed: Data, expectedSize: Int) -> Data? {
        if compressed.isEmpty { return Data() }
        var capacity = max(expectedSize, min(max(compressed.count * 4, 64), 32 * 1024 * 1024))
        for _ in 0..<6 {
            var output = Data(count: capacity)
            let decoded = compressed.withUnsafeBytes { source -> Int in
                output.withUnsafeMutableBytes { destination -> Int in
                    guard let sourceBase = source.bindMemory(to: UInt8.self).baseAddress,
                          let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return compression_decode_buffer(
                        destinationBase,
                        capacity,
                        sourceBase,
                        compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decoded > 0 {
                if decoded < capacity {
                    output.removeSubrange(decoded..<capacity)
                }
                return output
            }
            if capacity >= 32 * 1024 * 1024 { break }
            capacity = min(capacity * 2, 32 * 1024 * 1024)
        }
        return nil
    }

    private static func u16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, data.startIndex + offset + 2 <= data.endIndex else { return nil }
        let index = data.startIndex + offset
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private static func u32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, data.startIndex + offset + 4 <= data.endIndex else { return nil }
        let index = data.startIndex + offset
        return UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }
}
