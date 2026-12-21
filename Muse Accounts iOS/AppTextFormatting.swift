import Foundation

/// Shared formatters for text that is rebuilt on every row and card update.
/// Allocating a formatter per row on each render was showing up as a scroll
/// stutter, so every time label now uses one long-lived instance.
@MainActor
enum AppTimeFormat {
    static let relativeShort: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    static let relativeFullChinese: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .full
        return formatter
    }()

    static let clock = make("HH:mm")
    static let monthDayClock = make("M月d日 HH:mm")
    static let fullDateTime = make("yyyy-MM-dd HH:mm")
    static let shortDateTime = make("MM-dd HH:mm")
    static let mediumDateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static func make(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter
    }
}

/// A tiny cache for the cleaned message preview shown on cards, so scrolling
/// does not re-run the same text cleanup for every visible row on every frame.
@MainActor
enum AppTextCache {
    private static let cleanedPreviews = NSCache<NSString, NSString>()

    static func cleanedPreview(_ text: String) -> String {
        let key = text as NSString
        if let hit = cleanedPreviews.object(forKey: key) {
            return hit as String
        }
        var cleaned = text
        for symbol in ["**", "__", "##", "###", "`", "> ", "• "] {
            cleaned = cleaned.replacingOccurrences(of: symbol, with: symbol == "> " || symbol == "• " ? "" : "")
        }
        cleaned = cleaned.replacingOccurrences(of: "\n", with: " ")
        let words = cleaned.split(separator: " ")
        let filtered = words.filter { word in
            let lower = word.lowercased()
            return lower != "首页" && lower != "上一页" && lower != "下一页" && lower != "返回顶部"
                && lower != "menu" && lower != "home" && lower != "skip to content"
        }
        let result = filtered.joined(separator: " ")
        cleanedPreviews.setObject(result as NSString, forKey: key)
        return result
    }
}
