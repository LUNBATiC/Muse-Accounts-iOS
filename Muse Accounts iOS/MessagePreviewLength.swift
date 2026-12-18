import Foundation

enum MessagePreviewLength: Int, CaseIterable, Identifiable {
    case short = 80
    case standard = 240
    case long = 480

    static let storageKey = "muse-accounts:ios:message-preview-length:v1"

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .short:
            return "短（80 字）"
        case .standard:
            return "标准（240 字）"
        case .long:
            return "长（480 字）"
        }
    }

    static var current: MessagePreviewLength {
        MessagePreviewLength(rawValue: UserDefaults.standard.integer(forKey: storageKey)) ?? .standard
    }
}
