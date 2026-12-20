import SwiftUI
import UIKit

/// The accent tone used inside the app and the tone picked for the home-screen
/// icon, both chosen by the user and kept locally on the device.
enum AppTint: String, CaseIterable, Identifiable {
    case purple
    case indigo
    case blue
    case sky
    case teal
    case mint
    case green
    case lime
    case amber
    case orange
    case coral
    case pink
    case rose
    case red
    case brown
    case graphite

    static let appToneKey = "muse-accounts:ios:app-tint:v1"
    static let iconToneKey = "muse-accounts:ios:icon-tint:v1"

    /// Tones that also ship an alternate home-screen icon.
    static var iconChoices: [AppTint] {
        allCases.filter { $0 == .purple || $0.alternateIconName != nil }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .purple: return "蓝紫"
        case .indigo: return "靛蓝"
        case .blue: return "蓝色"
        case .sky: return "天蓝"
        case .teal: return "青色"
        case .mint: return "薄荷"
        case .green: return "绿色"
        case .lime: return "青柠"
        case .amber: return "琥珀"
        case .orange: return "橙色"
        case .coral: return "珊瑚"
        case .pink: return "粉色"
        case .rose: return "玫红"
        case .red: return "红色"
        case .brown: return "棕色"
        case .graphite: return "石墨"
        }
    }

    /// The colour used for buttons, switches, links and selections in the app.
    var color: Color {
        switch self {
        case .purple: return Color(red: 0.420, green: 0.361, blue: 0.949)
        case .indigo: return Color(red: 0.345, green: 0.337, blue: 0.839)
        case .blue: return Color(red: 0.204, green: 0.451, blue: 0.949)
        case .sky: return Color(red: 0.220, green: 0.639, blue: 0.961)
        case .teal: return Color(red: 0.157, green: 0.659, blue: 0.800)
        case .mint: return Color(red: 0.118, green: 0.784, blue: 0.639)
        case .green: return Color(red: 0.204, green: 0.722, blue: 0.451)
        case .lime: return Color(red: 0.529, green: 0.761, blue: 0.267)
        case .amber: return Color(red: 0.961, green: 0.702, blue: 0.145)
        case .orange: return Color(red: 0.949, green: 0.553, blue: 0.161)
        case .coral: return Color(red: 0.961, green: 0.451, blue: 0.353)
        case .pink: return Color(red: 0.949, green: 0.380, blue: 0.659)
        case .rose: return Color(red: 0.910, green: 0.267, blue: 0.435)
        case .red: return Color(red: 0.922, green: 0.298, blue: 0.298)
        case .brown: return Color(red: 0.639, green: 0.463, blue: 0.337)
        case .graphite: return Color(red: 0.451, green: 0.471, blue: 0.521)
        }
    }

    /// The alternate app icon set for this tone, or nil for the default icon.
    var alternateIconName: String? {
        switch self {
        case .blue, .teal, .green, .orange, .pink, .red, .graphite:
            return "AppIcon-\(rawValue)"
        default:
            return nil
        }
    }

    /// Switches the home-screen icon to the tone picked by the user.
    static func applyIcon(for name: String) {
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let tint = AppTint(rawValue: name) ?? .purple
        UIApplication.shared.setAlternateIconName(tint.alternateIconName) { _ in }
    }
}
