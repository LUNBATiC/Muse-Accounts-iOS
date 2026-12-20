import Foundation
import SwiftUI
import WebKit

/// One cookie line read from a pasted cookies.txt or a JSON export.
struct ImportedCookie: Identifiable, Equatable {
    var id: String { "\(domain)|\(path)|\(name)" }
    let domain: String
    let path: String
    let name: String
    let value: String
    let isSecure: Bool
    let expiresAt: Date?
}

/// Brings a login the user exported elsewhere into one account's own web storage.
///
/// The app never reads a password and never stores a cookie itself: the cookies go straight
/// into that account's `WKWebsiteDataStore`, are never part of a backup or a cloud sync, and
/// only the domains the account's own site uses are accepted.
enum CookieImport {
    /// Domains a paste is allowed to touch, for the address this account opens.
    static func allowedDomains(for address: String) -> [String] {
        let host = MuseSite.host(of: address).lowercased()
        guard !host.isEmpty else { return [] }
        if MuseSite.isMuse(address) {
            // A Muse login is a Meta login: Muse recognises the account's email only when
            // both the Muse and the Meta cookies are present.
            return [
                "muse.ai",
                "meta.com",
                "metaaivm.com",
                "meta.ai",
                "facebook.com",
                "fb.com",
                "instagram.com",
                "accountscenter.meta.com"
            ]
        }
        // A custom site: only itself, and not its parent domain, so a paste cannot
        // silently carry a cookie for a host the account never opens.
        var domains = [host]
        if host.hasPrefix("www.") {
            domains.append(String(host.dropFirst(4)))
        }
        return domains
    }

    /// Every cookie a paste contains, in file order, before domain filtering.
    static func parse(_ text: String) -> [ImportedCookie] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
            return parseJSON(trimmed)
        }
        return parseNetscape(trimmed)
    }

    /// Netscape cookies.txt: domain, flag, path, secure, expiry, name, value, tab separated.
    private static func parseNetscape(_ text: String) -> [ImportedCookie] {
        var cookies: [ImportedCookie] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = String(rawLine)
            if line.hasPrefix("#HttpOnly_") {
                line = String(line.dropFirst("#HttpOnly_".count))
            } else if line.hasPrefix("#") {
                continue
            }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 7 else { continue }
            let domain = fields[0].trimmingCharacters(in: .whitespaces)
            let path = fields[2].trimmingCharacters(in: .whitespaces)
            let secure = fields[3].trimmingCharacters(in: .whitespaces).lowercased() == "true"
            let expires = Double(fields[4].trimmingCharacters(in: .whitespaces))
            let name = String(fields[5])
            // The value may itself contain tabs, so everything after the sixth field counts.
            let value = fields[6...].joined(separator: "\t")
            guard !domain.isEmpty, !name.isEmpty else { continue }
            cookies.append(
                ImportedCookie(
                    domain: domain,
                    path: path.isEmpty ? "/" : path,
                    name: name,
                    value: value,
                    isSecure: secure,
                    expiresAt: expires.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                )
            )
        }
        return cookies
    }

    /// The JSON shape browser extensions export: an array of objects, or `{cookies: [...]}`.
    private static func parseJSON(_ text: String) -> [ImportedCookie] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        let array: [[String: Any]]
        if let direct = object as? [[String: Any]] {
            array = direct
        } else if let wrapped = object as? [String: Any], let nested = wrapped["cookies"] as? [[String: Any]] {
            array = nested
        } else {
            return []
        }

        return array.compactMap { item -> ImportedCookie? in
            guard let domain = (item["domain"] as? String)?.trimmingCharacters(in: .whitespaces),
                  let name = item["name"] as? String, !name.isEmpty else { return nil }
            let value = (item["value"] as? String) ?? ""
            let path = (item["path"] as? String) ?? "/"
            let secure = (item["secure"] as? Bool) ?? (item["isSecure"] as? Bool) ?? false
            var expiresAt: Date?
            if let number = item["expirationDate"] as? Double, number > 0 {
                expiresAt = Date(timeIntervalSince1970: number)
            } else if let number = item["expires"] as? Double, number > 0 {
                expiresAt = Date(timeIntervalSince1970: number)
            } else if let text = item["expires"] as? String, let number = Double(text), number > 0 {
                expiresAt = Date(timeIntervalSince1970: number)
            }
            return ImportedCookie(
                domain: domain,
                path: path.isEmpty ? "/" : path,
                name: name,
                value: value,
                isSecure: secure,
                expiresAt: expiresAt
            )
        }
    }

    /// Only the cookies belonging to the domains this account's own site uses.
    static func filtered(_ cookies: [ImportedCookie], for address: String) -> [ImportedCookie] {
        let allowed = allowedDomains(for: address)
        guard !allowed.isEmpty else { return [] }
        return cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return allowed.contains { domain == $0 || domain.hasSuffix("." + $0) }
        }
    }

    /// Writes the cookies into one account's own storage, returning how many landed.
    @MainActor
    static func apply(_ cookies: [ImportedCookie], to profileID: UUID) async -> Int {
        guard #available(iOS 17.0, *) else { return 0 }
        let store = WKWebsiteDataStore(forIdentifier: profileID).httpCookieStore
        var written = 0
        for cookie in cookies {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .domain: cookie.domain,
                .path: cookie.path,
                .name: cookie.name,
                .value: cookie.value
            ]
            if cookie.isSecure {
                properties[.secure] = "TRUE"
            }
            if let expiresAt = cookie.expiresAt {
                properties[.expires] = expiresAt
            }
            guard let httpCookie = HTTPCookie(properties: properties) else { continue }
            await withCheckedContinuation { continuation in
                store.setCookie(httpCookie) {
                    continuation.resume()
                }
            }
            written += 1
        }
        return written
    }
}

/// The sheet that takes a pasted cookie export for one account.
struct CookieImportView: View {
    @Environment(\.dismiss) private var dismiss

    let profile: MuseProfile
    let onImported: (Int) -> Void

    @State private var text = ""
    @State private var isWorking = false
    @State private var resultMessage: String?

    private var parsed: [ImportedCookie] {
        CookieImport.filtered(CookieImport.parse(text), for: profile.siteAddress)
    }

    private var allowedList: String {
        CookieImport.allowedDomains(for: profile.siteAddress).joined(separator: "、")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 140)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            text = pasted
                        }
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                } header: {
                    Text("粘贴 Cookie")
                } footer: {
                    Text("支持 Netscape cookies.txt 与浏览器扩展导出的 JSON。只会取 \(allowedList) 的 Cookie，其余会被忽略。")
                }

                Section {
                    if let resultMessage {
                        Text(resultMessage)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("识别到 \(parsed.count) 条可用 Cookie")
                            .foregroundStyle(parsed.isEmpty ? .secondary : .primary)
                    }
                } footer: {
                    Text("Cookie 只会写进这个账号自己的网页存储，不会进入备份、iCloud 或云同步。导入后请重新打开该账号。")
                }
            }
            .navigationTitle("导入登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        importCookies()
                    }
                    .disabled(parsed.isEmpty || isWorking)
                }
            }
        }
    }

    private func importCookies() {
        let cookies = parsed
        guard !cookies.isEmpty else { return }
        isWorking = true
        Task {
            let written = await CookieImport.apply(cookies, to: profile.id)
            isWorking = false
            resultMessage = "已写入 \(written) 条 Cookie，请重新打开 \(profile.name) 查看登录状态。"
            onImported(written)
        }
    }
}
