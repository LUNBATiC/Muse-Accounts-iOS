import Foundation

/// Asks GitHub for the newest release of this app, so "is there a newer build" is answered
/// inside the app instead of by guessing which file in Releases is current.
enum UpdateChecker {
    static let repository = "LUNBATiC/Muse-Accounts-iOS"
    static let releasesPage = "https://github.com/LUNBATiC/Muse-Accounts-iOS/releases"

    struct Info {
        let currentVersion: String
        let latestVersion: String
        let isNewer: Bool
        let notes: String
        let pageURL: URL?
        let assetName: String?
    }

    enum CheckError: LocalizedError {
        case badResponse(Int)
        case noRelease

        var errorDescription: String? {
            switch self {
            case .badResponse(let code):
                "检查更新失败（HTTP \(code)）。"
            case .noRelease:
                "仓库还没有发布任何版本。"
            }
        }
    }

    /// The version this build reports, as "1.7.0（build 236）".
    static var currentVersionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version)（build \(build)）"
    }

    private static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func check() async throws -> Info {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw CheckError.noRelease
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Muse-Accounts-iOS", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw CheckError.noRelease }
            guard (200..<300).contains(http.statusCode) else {
                throw CheckError.badResponse(http.statusCode)
            }
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CheckError.noRelease
        }
        let tag = (json["tag_name"] as? String) ?? ""
        let notes = (json["body"] as? String) ?? ""
        var pageURL: URL?
        if let raw = json["html_url"] as? String {
            pageURL = URL(string: raw)
        }
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        let asset = assets.first { ($0["name"] as? String)?.hasSuffix(".ipa") == true }
        let assetName = asset?["name"] as? String

        let latest = cleanVersion(tag)
        return Info(
            currentVersion: currentVersionLabel,
            latestVersion: latest.isEmpty ? currentVersion : latest,
            isNewer: isNewer(current: currentVersion, latest: latest),
            notes: notes,
            pageURL: pageURL ?? URL(string: releasesPage),
            assetName: assetName
        )
    }

    /// Strips a leading "v" and anything from a build or pre-release suffix.
    private static func cleanVersion(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("v") {
            text = String(text.dropFirst())
        }
        if let cut = text.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            text = String(text[..<cut])
        }
        return text
    }

    /// Compares dot-separated numbers, so 1.10.0 counts as newer than 1.9.2.
    private static func isNewer(current: String, latest: String) -> Bool {
        let currentParts = cleanVersion(current).split(separator: ".").map { Int($0) ?? 0 }
        let latestParts = cleanVersion(latest).split(separator: ".").map { Int($0) ?? 0 }
        guard !latestParts.isEmpty else { return false }
        let count = max(currentParts.count, latestParts.count)
        for index in 0..<count {
            let currentValue = index < currentParts.count ? currentParts[index] : 0
            let latestValue = index < latestParts.count ? latestParts[index] : 0
            if latestValue != currentValue {
                return latestValue > currentValue
            }
        }
        return false
    }
}
