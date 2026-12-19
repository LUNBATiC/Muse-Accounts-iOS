import SwiftUI
import UIKit

/// The accent tone used inside the app and the tone picked for the home-screen
/// icon, both chosen by the user and kept locally on the device.
enum AppTint: String, CaseIterable, Identifiable {
    case purple
    case blue
    case teal
    case green
    case orange
    case pink
    case red
    case graphite

    static let appToneKey = "muse-accounts:ios:app-tint:v1"
    static let iconToneKey = "muse-accounts:ios:icon-tint:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .purple: return "蓝紫"
        case .blue: return "蓝色"
        case .teal: return "青色"
        case .green: return "绿色"
        case .orange: return "橙色"
        case .pink: return "粉色"
        case .red: return "红色"
        case .graphite: return "石墨"
        }
    }

    /// The colour used for buttons, switches, links and selections in the app.
    var color: Color {
        switch self {
        case .purple: return Color(red: 0.420, green: 0.361, blue: 0.949)
        case .blue: return Color(red: 0.204, green: 0.451, blue: 0.949)
        case .teal: return Color(red: 0.157, green: 0.659, blue: 0.800)
        case .green: return Color(red: 0.204, green: 0.722, blue: 0.451)
        case .orange: return Color(red: 0.949, green: 0.553, blue: 0.161)
        case .pink: return Color(red: 0.949, green: 0.380, blue: 0.659)
        case .red: return Color(red: 0.922, green: 0.298, blue: 0.298)
        case .graphite: return Color(red: 0.451, green: 0.471, blue: 0.521)
        }
    }

    /// The alternate app icon set for this tone, or nil for the default icon.
    var alternateIconName: String? {
        self == .purple ? nil : "AppIcon-\(rawValue)"
    }

    /// Switches the home-screen icon to the tone picked by the user.
    static func applyIcon(for name: String) {
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let tint = AppTint(rawValue: name) ?? .purple
        UIApplication.shared.setAlternateIconName(tint.alternateIconName) { _ in }
    }
}
