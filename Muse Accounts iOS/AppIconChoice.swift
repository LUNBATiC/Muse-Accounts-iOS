import SwiftUI
import UIKit

/// 主屏幕图标：单独挑选、单独保存，和按钮、开关的色调互不影响。
/// 每个图标都来自用户给的原图。
enum AppIconChoice: String, CaseIterable, Identifiable {
    case blue = "default"
    case skyBlue
    case azure
    case cobalt
    case sapphire
    case nightBlue
    case green
    case leafGreen
    case brightGreen
    case emerald
    case forest
    case navy
    case roseGold
    case wine
    case pearl
    case black
    case titanium

    static let storageKey = "muse-accounts:ios:app-icon:v2"
    /// 旧版本把图标色调和内部色调存在一起，升级时按旧值找回最接近的一款。
    private static let legacyToneKey = "muse-accounts:ios:icon-tint:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blue: return "蓝色"
        case .skyBlue: return "湖蓝"
        case .azure: return "亮蓝"
        case .cobalt: return "湛蓝"
        case .sapphire: return "宝蓝"
        case .nightBlue: return "深蓝"
        case .green: return "绿色"
        case .leafGreen: return "草绿"
        case .brightGreen: return "亮绿"
        case .emerald: return "墨绿"
        case .forest: return "深墨绿"
        case .navy: return "藏蓝"
        case .roseGold: return "玫瑰金"
        case .wine: return "酒红"
        case .pearl: return "珍珠白"
        case .black: return "黑色"
        case .titanium: return "钛金属"
        }
    }

    /// 图标的主要颜色，取不到预览图时用它画个底。
    var color: Color {
        switch self {
        case .blue: return Color(red: 0.180, green: 0.353, blue: 0.914)
        case .skyBlue: return Color(red: 0.133, green: 0.435, blue: 0.796)
        case .azure: return Color(red: 0.153, green: 0.298, blue: 0.847)
        case .cobalt: return Color(red: 0.161, green: 0.322, blue: 0.843)
        case .sapphire: return Color(red: 0.094, green: 0.255, blue: 0.796)
        case .nightBlue: return Color(red: 0.094, green: 0.271, blue: 0.627)
        case .green: return Color(red: 0.227, green: 0.620, blue: 0.294)
        case .leafGreen: return Color(red: 0.294, green: 0.580, blue: 0.345)
        case .brightGreen: return Color(red: 0.341, green: 0.651, blue: 0.357)
        case .emerald: return Color(red: 0.141, green: 0.365, blue: 0.204)
        case .forest: return Color(red: 0.184, green: 0.275, blue: 0.231)
        case .navy: return Color(red: 0.145, green: 0.251, blue: 0.443)
        case .roseGold: return Color(red: 0.718, green: 0.584, blue: 0.475)
        case .wine: return Color(red: 0.435, green: 0.098, blue: 0.149)
        case .pearl: return Color(red: 0.800, green: 0.788, blue: 0.792)
        case .black: return Color(red: 0.220, green: 0.220, blue: 0.227)
        case .titanium: return Color(red: 0.560, green: 0.530, blue: 0.520)
        }
    }

    /// 图标选择器里显示的预览图名字。
    var previewName: String {
        "IconLook-\(self == .blue ? "default" : rawValue)"
    }

    /// 资源目录里的图标集名字；nil 表示 App 自带的默认图标。
    var alternateIconName: String? {
        self == .blue ? nil : "AppIcon-\(rawValue)"
    }

    /// 现在用的图标，没选过就按旧版本的图标色调找回接近的一款。
    static var active: AppIconChoice {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: storageKey),
           let choice = AppIconChoice(rawValue: saved) {
            return choice
        }
        return legacy(defaults.string(forKey: legacyToneKey))
    }

    private static func legacy(_ name: String?) -> AppIconChoice {
        switch name {
        case "blue", "teal": return .blue
        case "green": return .emerald
        case "orange", "pink": return .roseGold
        case "red": return .wine
        case "graphite": return .black
        default: return .blue
        }
    }

    /// 换到主屏幕上的这个图标，按钮与开关的色调不受影响。
    static func apply(_ choice: AppIconChoice, completion: ((Error?) -> Void)? = nil) {
        guard UIApplication.shared.supportsAlternateIcons else {
            UserDefaults.standard.set(choice.rawValue, forKey: storageKey)
            completion?(nil)
            return
        }
        UIApplication.shared.setAlternateIconName(choice.alternateIconName) { error in
            DispatchQueue.main.async {
                if error == nil {
                    UserDefaults.standard.set(choice.rawValue, forKey: storageKey)
                }
                completion?(error)
            }
        }
    }
}
