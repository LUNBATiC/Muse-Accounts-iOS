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
    case white
    case silver
    case gold
    case yellow
    case emerald
    case cyan
    case azure
    case violet
    case magenta
    case plum
    case peach
    case sand

    static let appToneKey = "muse-accounts:ios:app-tint:v1"
    static let iconToneKey = "muse-accounts:ios:icon-tint:v1"
    /// 自选颜色：存成 #RRGGBB，appToneKey 为 custom 时使用。
    static let customToneKey = "muse-accounts:ios:custom-tint:v1"
    static let customName = "custom"

    /// 当前选中的内部色调，包含用户自选的颜色。
    static var activeColor: Color {
        let name = UserDefaults.standard.string(forKey: appToneKey) ?? AppTint.purple.rawValue
        return color(for: name)
    }

    static func color(for name: String) -> Color {
        if name == customName,
           let hex = UserDefaults.standard.string(forKey: customToneKey),
           let custom = color(fromHex: hex) {
            return custom
        }
        return AppTint(rawValue: name)?.color ?? AppTint.purple.color
    }

    static func color(fromHex hex: String) -> Color? {
        guard let parts = components(fromHex: hex) else { return nil }
        return Color(red: parts.red, green: parts.green, blue: parts.blue)
    }

    static func components(fromHex hex: String) -> (red: Double, green: Double, blue: Double)? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (
            Double((value >> 16) & 0xFF) / 255,
            Double((value >> 8) & 0xFF) / 255,
            Double(value & 0xFF) / 255
        )
    }

    static func hex(from color: Color) -> String {
        let uiColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(
            format: "#%02X%02X%02X",
            Int(round(red * 255)),
            Int(round(green * 255)),
            Int(round(blue * 255))
        )
    }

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
        case .white: return "纯白"
        case .silver: return "银色"
        case .gold: return "金色"
        case .yellow: return "明黄"
        case .emerald: return "翡翠绿"
        case .cyan: return "湖青"
        case .azure: return "湖蓝"
        case .violet: return "紫罗兰"
        case .magenta: return "品红"
        case .plum: return "梅紫"
        case .peach: return "蜜桃"
        case .sand: return "沙金"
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
        case .white: return Color(red: 0.960, green: 0.960, blue: 0.980)
        case .silver: return Color(red: 0.720, green: 0.740, blue: 0.780)
        case .gold: return Color(red: 0.920, green: 0.760, blue: 0.360)
        case .yellow: return Color(red: 0.985, green: 0.840, blue: 0.220)
        case .emerald: return Color(red: 0.090, green: 0.760, blue: 0.520)
        case .cyan: return Color(red: 0.150, green: 0.820, blue: 0.820)
        case .azure: return Color(red: 0.250, green: 0.620, blue: 0.980)
        case .violet: return Color(red: 0.620, green: 0.380, blue: 0.960)
        case .magenta: return Color(red: 0.900, green: 0.320, blue: 0.760)
        case .plum: return Color(red: 0.680, green: 0.320, blue: 0.620)
        case .peach: return Color(red: 0.980, green: 0.620, blue: 0.470)
        case .sand: return Color(red: 0.820, green: 0.700, blue: 0.470)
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
