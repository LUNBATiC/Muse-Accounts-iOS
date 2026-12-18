import Foundation

/// How long a cached latest-message preview is kept before it expires.
enum PreviewExpiry: Int, CaseIterable, Identifiable {
    case never = 0
    case oneDay = 86_400
    case sevenDays = 604_800
    case thirtyDays = 2_592_000

    static let storageKey = "muse-accounts:ios:preview-expiry:v1"

    var id: Int { rawValue }

    var interval: TimeInterval { TimeInterval(rawValue) }

    var title: String {
        switch self {
        case .never:
            return "永不"
        case .oneDay:
            return "1 天"
        case .sevenDays:
            return "7 天"
        case .thirtyDays:
            return "30 天"
        }
    }

    static var current: PreviewExpiry {
        PreviewExpiry(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .never
    }
}
