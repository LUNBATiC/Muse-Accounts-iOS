import Foundation

/// 工作区（编组）的显示顺序：先按「工作区管理」里拖动保存的顺序排列，
/// 没有保存过位置的编组再按名称排在后面。
enum WorkspaceOrdering {
    static let storageKey = "muse-accounts:ios:group-order:v1"

    /// 账号资料里出现过的编组，按自定义顺序排好。
    static func names(from profiles: [MuseProfile], storedOrder: String) -> [String] {
        let all = Set(profiles.map(\.group).filter { !$0.isEmpty })
        return sorted(Array(all), storedOrder: storedOrder)
    }

    static func sorted(_ names: [String], storedOrder: String, unnamedLast: Bool = false) -> [String] {
        let saved = decode(storedOrder)
        return names.sorted { first, second in
            if unnamedLast {
                if first.isEmpty { return false }
                if second.isEmpty { return true }
            }
            let firstIndex = saved.firstIndex(of: first)
            let secondIndex = saved.firstIndex(of: second)
            switch (firstIndex, secondIndex) {
            case let (.some(a), .some(b)):
                return a < b
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return first.localizedStandardCompare(second) == .orderedAscending
            }
        }
    }

    static func decode(_ storedOrder: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(storedOrder.utf8))) ?? []
    }

    static func encode(_ names: [String]) -> String? {
        guard let data = try? JSONEncoder().encode(names) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
