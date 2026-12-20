import SwiftUI
import UIKit

/// 主屏幕图标：单独挑选、单独保存，和按钮、开关的色调互不影响。
enum AppIconChoice: String, CaseIterable, Identifiable {
    case bluePurple = "default"
    case glossBlue = "blueGloss"
    case glossGreen = "greenGloss"
    case glossMint = "mintGloss"
    case glossRoseGold = "roseGoldGloss"
    case matteGreen = "greenMatte"
    case matteForest = "forestMatte"
    case matteNavy = "navyMatte"
    case matteBlue = "blueMatte"
    case matteSky = "skyMatte"
    case inkBlack = "black"
    case pearlWhite = "pearl"
    case wineRed = "wine"

    static let storageKey = "muse-accounts:ios:app-icon:v1"
    /// 旧版本把图标色调和内部色调存在一起，升级时按旧值找回最接近的一款。
    private static let legacyToneKey = "muse-accounts:ios:icon-tint:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bluePurple: return "默认蓝紫"
        case .glossBlue: return "亮蓝"
        case .glossGreen: return "亮绿"
        case .glossMint: return "翠绿"
        case .glossRoseGold: return "玫瑰金"
        case .matteGreen: return "绿"
        case .matteForest: return "墨绿"
        case .matteNavy: return "藏蓝"
        case .matteBlue: return "蓝"
        case .matteSky: return "天蓝"
        case .inkBlack: return "黑"
        case .pearlWhite: return "珍珠白"
        case .wineRed: return "酒红"
        }
    }

    /// 图标的主要颜色，取不到图片时用它画个预览。
    var color: Color {
        switch self {
        case .bluePurple, .matteBlue: return Color(red: 0.145, green: 0.420, blue: 0.925)
        case .glossBlue: return Color(red: 0.118, green: 0.353, blue: 0.902)
        case .glossGreen: return Color(red: 0.235, green: 0.769, blue: 0.325)
        case .glossMint: return Color(red: 0.204, green: 0.812, blue: 0.294)
        case .glossRoseGold: return Color(red: 0.796, green: 0.627, blue: 0.529)
        case .matteGreen: return Color(red: 0.235, green: 0.686, blue: 0.275)
        case .matteForest: return Color(red: 0.176, green: 0.365, blue: 0.231)
        case .matteNavy: return Color(red: 0.173, green: 0.247, blue: 0.490)
        case .matteSky: return Color(red: 0.357, green: 0.553, blue: 0.902)
        case .inkBlack: return Color(red: 0.110, green: 0.110, blue: 0.118)
        case .pearlWhite: return Color(red: 0.910, green: 0.898, blue: 0.875)
        case .wineRed: return Color(red: 0.557, green: 0.106, blue: 0.173)
        }
    }

    /// 图标选择器里显示的预览图名字。
    var previewName: String {
        "IconLook-\(self == .bluePurple ? "default" : rawValue)"
    }

    /// 资源目录里的图标集名字；nil 表示 App 自带的默认图标。
    var alternateIconName: String? {
        self == .bluePurple ? nil : "AppIcon-\(rawValue)"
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
        case "blue": return .matteBlue
        case "teal": return .matteSky
        case "green": return .matteGreen
        case "orange": return .glossRoseGold
        case "pink", "red": return .wineRed
        case "graphite": return .inkBlack
        default: return .bluePurple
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
