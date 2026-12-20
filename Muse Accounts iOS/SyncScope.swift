import Foundation

/// 云同步带上哪些账号：留空表示全部，否则只上传勾选的那几个。
enum SyncScope {
    static let storageKey = "muse-accounts:ios:sync-scope:v1"

    static var raw: String {
        UserDefaults.standard.string(forKey: storageKey) ?? ""
    }

    /// 是否只同步部分账号。
    static var isLimited: Bool { !raw.isEmpty }

    static var selectedIDs: Set<UUID> { ids(from: raw) }

    /// 真正要上传的账号；勾选的账号全被删掉时退回全部，避免把云端清空。
    static func accounts(from profiles: [MuseProfile]) -> [MuseProfile] {
        guard isLimited else { return profiles }
        let selected = selectedIDs
        let kept = profiles.filter { selected.contains($0.id) }
        return kept.isEmpty ? profiles : kept
    }

    static func ids(from raw: String) -> Set<UUID> {
        Set(raw.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }

    static func raw(from ids: Set<UUID>) -> String {
        ids.map(\.uuidString).sorted().joined(separator: ",")
    }
}
