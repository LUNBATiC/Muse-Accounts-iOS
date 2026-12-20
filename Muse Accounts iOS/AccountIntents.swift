import AppIntents
import Foundation

/// The app's own address, so Siri, Shortcuts and a QR code can point at one account
/// instead of only opening the list.
enum AccountDeepLink {
    static let scheme = "museaccounts"

    static var accountsURL: URL {
        URL(string: "\(scheme)://accounts") ?? URL(string: "\(scheme)://")!
    }

    static var addURL: URL {
        URL(string: "\(scheme)://add") ?? accountsURL
    }

    static func openURL(_ profileID: UUID) -> URL {
        URL(string: "\(scheme)://open/\(profileID.uuidString)") ?? accountsURL
    }

    /// The saved list file, read without loading the whole app, so an intent can find an
    /// account by name while the UI is not running.
    static var profilesFileURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("muse-accounts-profiles-v1.json")
    }

    static func savedProfiles() -> [MuseProfile] {
        guard let data = try? Data(contentsOf: profilesFileURL),
              let profiles = try? JSONDecoder().decode([MuseProfile].self, from: data) else {
            return []
        }
        return profiles
    }

    /// A profile by exact name first, then by a name that contains the text.
    static func profileID(matching name: String) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profiles = savedProfiles()
        guard !trimmed.isEmpty else { return nil }
        if let exact = profiles.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact.id
        }
        return profiles.first { $0.name.localizedCaseInsensitiveContains(trimmed) }?.id
    }

    /// Reads an incoming URL into what the app should do.
    enum Action: Equatable {
        case openAccount(UUID)
        case addAccount
        case showAccounts
        case none
    }

    static func action(for url: URL) -> Action {
        guard url.scheme?.lowercased() == scheme else { return .none }
        let host = (url.host ?? "").lowercased()
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch host {
        case "open":
            if let id = UUID(uuidString: path) { return .openAccount(id) }
            return .showAccounts
        case "add":
            return .addAccount
        case "sync", "accounts":
            return .showAccounts
        default:
            if path == "add" { return .addAccount }
            if let id = UUID(uuidString: path) { return .openAccount(id) }
            return .none
        }
    }
}

/// A request an intent leaves behind for the app to pick up when it opens. The scheme URL
/// still works from Shortcuts and a QR code; this covers Siri, which may not open one.
enum PendingDeepLink {
    private static let key = "muse-accounts:ios:pending-deep-link"

    static func setPending(_ action: AccountDeepLink.Action) {
        let value: String
        switch action {
        case .openAccount(let id):
            value = "open/\(id.uuidString)"
        case .addAccount:
            value = "add"
        case .showAccounts, .none:
            value = "accounts"
        }
        UserDefaults.standard.set(value, forKey: key)
    }

    /// Reads and clears the request, so it is acted on exactly once.
    static func takePending() -> AccountDeepLink.Action? {
        guard let value = UserDefaults.standard.string(forKey: key) else { return nil }
        UserDefaults.standard.removeObject(forKey: key)
        if value == "add" { return .addAccount }
        if value == "accounts" { return .showAccounts }
        if value.hasPrefix("open/"),
           let id = UUID(uuidString: String(value.dropFirst("open/".count))) {
            return .openAccount(id)
        }
        return .none
    }
}

/// "Open <account> in Muse Accounts": the iOS equivalent of the desktop app's number keys.
struct OpenAccountIntent: AppIntent {
    static var title: LocalizedStringResource = "打开账号"
    static var description = IntentDescription("在 Muse Accounts 中打开指定账号。")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "账号名称")
    var name: String

    static var parameterSummary: some ParameterSummary {
        Summary("打开 \(\.$name)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let id = AccountDeepLink.profileID(matching: name) {
            PendingDeepLink.setPending(.openAccount(id))
            return .result(dialog: "正在打开 \(name)。")
        }
        PendingDeepLink.setPending(.showAccounts)
        return .result(dialog: "没有找到「\(name)」，已打开账号列表。")
    }
}

/// "How many accounts do I have": a quick answer without opening the app.
struct AccountCountIntent: AppIntent {
    static var title: LocalizedStringResource = "统计账号数量"
    static var description = IntentDescription("说出 Muse Accounts 里保存了多少个账号。")

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let count = AccountDeepLink.savedProfiles().count
        return .result(value: count, dialog: "现在有 \(count) 个账号。")
    }
}

/// "Add an account": opens the app straight on the add dialog.
struct AddAccountIntent: AppIntent {
    static var title: LocalizedStringResource = "添加账号"
    static var description = IntentDescription("打开 Muse Accounts 的添加账号界面。")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        PendingDeepLink.setPending(.addAccount)
        return .result(dialog: "正在打开添加账号。")
    }
}
