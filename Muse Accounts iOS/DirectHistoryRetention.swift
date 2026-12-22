import Foundation

/// 每个账号的直连对话在这台手机上保留多少条最近消息；「全部」不清理。
enum DirectHistoryRetention: Int, CaseIterable, Identifiable {
    case fifty = 50
    case hundred = 100
    case twoHundred = 200
    case all = 0

    static let storageKey = "muse-accounts:ios:direct-history-retention:v1"

    var id: Int { rawValue }

    /// 要保留的条数；「全部」返回 nil，表示一条也不清理。
    var limit: Int? {
        self == .all ? nil : rawValue
    }

    var title: String {
        switch self {
        case .fifty:
            return "50 条"
        case .hundred:
            return "100 条"
        case .twoHundred:
            return "200 条"
        case .all:
            return "全部"
        }
    }

    static var current: DirectHistoryRetention {
        DirectHistoryRetention(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .all
    }
}
