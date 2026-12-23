import Foundation
import WebKit

/// Muse 自己的订阅接口读到的一次额度，已经整理成账号卡片上那一行文字。
struct MuseQuotaInfo: Equatable {
    let text: String
}

/// 协议直连读取额度的三种结果：读到、登录已失效、这一轮失败（交给网页抓取）。
enum MuseQuotaOutcome {
    case success(MuseQuotaInfo)
    case needsAuth
    case fallback
}

/// 直接从账号自己的网页数据存储取 Muse 的 Cookie，向 Muse 的订阅接口询问套餐名、
/// 已用百分比、重置时间与额外额度。不打开网页，也不改动账号资料。
@MainActor
enum MuseQuotaProtocol {
    private static let origin = "https://muse.ai"
    private static let defaultActionID = "40e0249eeae158685b6a8d0c3b203f53dd4f2c7d63"
    private static let discoveryCooldown: TimeInterval = 300

    /// 自己的会话：不读也不写系统共享的 Cookie，每次请求只带该账号自己那份。
    private static let sessionConfiguration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 45
        return configuration
    }()

    private static let session = URLSession(configuration: sessionConfiguration)

    private static func session(for profileID: UUID) -> URLSession {
        ProfileProxySupport.session(
            for: profileID,
            base: sessionConfiguration,
            shared: session
        )
    }

    private static var cachedActionID: String?
    private static var lastDiscoveryAttemptAt: Date?

    private enum AuthAttempt {
        case ok
        case needsAuth
        case fallback
    }

    private enum SubscriptionAttempt {
        case success(MuseQuotaInfo)
        case needsAuth
        case fallback
    }

    /// 不打开网页试读一次额度；只有真正读到内容时才返回 .success。
    static func fetch(profileID: UUID) async -> MuseQuotaOutcome {
        let cookieHeader = await cookieHeader(for: profileID)
        guard !cookieHeader.isEmpty else { return .needsAuth }

        // 登录检查只用来判断「明确掉线」，它自己读不出来时不当成失败：
        // 那一步的返回格式一变就把整个额度读取挡住了。
        switch await authCheck(profileID: profileID, cookieHeader: cookieHeader) {
        case .needsAuth:
            return .needsAuth
        case .ok, .fallback:
            break
        }

        let actionID = cachedActionID ?? defaultActionID
        switch await postSubscription(profileID: profileID, cookieHeader: cookieHeader, actionID: actionID) {
        case .success(let info):
            cachedActionID = actionID
            return .success(info)
        case .needsAuth:
            return .needsAuth
        case .fallback:
            break
        }

        // 默认的 action 可能随 Muse 更新换掉，换一个再从首页脚本里找。
        if let fresh = await discoverActionID(profileID: profileID, cookieHeader: cookieHeader),
           fresh != actionID {
            cachedActionID = fresh
            switch await postSubscription(profileID: profileID, cookieHeader: cookieHeader, actionID: fresh) {
            case .success(let info):
                return .success(info)
            case .needsAuth:
                return .needsAuth
            case .fallback:
                return .fallback
            }
        }
        return .fallback
    }

    // MARK: - 请求

    private static func authCheck(profileID: UUID, cookieHeader: String) async -> AuthAttempt {
        guard let url = URL(string: "\(origin)/api/auth/check") else { return .fallback }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        addHeaders(to: &request, cookieHeader: cookieHeader, accept: "application/json")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)

        guard let (data, response) = try? await session(for: profileID).data(for: request) else { return .fallback }
        await storeCookies(from: response, for: profileID)

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { return .needsAuth }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ok = object["ok"] as? Bool {
            return ok ? .ok : .needsAuth
        }
        return .fallback
    }

    private static func postSubscription(
        profileID: UUID,
        cookieHeader: String,
        actionID: String
    ) async -> SubscriptionAttempt {
        guard let url = URL(string: "\(origin)/") else { return .fallback }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        addHeaders(to: &request, cookieHeader: cookieHeader, accept: "text/x-component")
        request.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(actionID, forHTTPHeaderField: "Next-Action")
        request.httpBody = Data("[{\"includeAgreement\":true}]".utf8)

        guard let (data, response) = try? await session(for: profileID).data(for: request) else { return .fallback }
        await storeCookies(from: response, for: profileID)

        guard let http = response as? HTTPURLResponse else { return .fallback }
        if http.statusCode == 401 || http.statusCode == 403 { return .needsAuth }
        guard (200..<300).contains(http.statusCode) else { return .fallback }
        guard let body = String(data: data, encoding: .utf8),
              let text = parseSubscriptionResponse(body) else { return .fallback }
        return .success(MuseQuotaInfo(text: text))
    }

    private static func addHeaders(to request: inout URLRequest, cookieHeader: String, accept: String) {
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue(
            "\"Chromium\";v=\"136\", \"Google Chrome\";v=\"136\", \"Not.A/Brand\";v=\"99\"",
            forHTTPHeaderField: "sec-ch-ua"
        )
        request.setValue("?0", forHTTPHeaderField: "sec-ch-ua-mobile")
        request.setValue("\"macOS\"", forHTTPHeaderField: "sec-ch-ua-platform")
    }

    // MARK: - 从账号自己的网页数据存储取 Cookie

    private static func cookieHeader(for profileID: UUID) async -> String {
        let cookies = await cookies(for: profileID)
        let museCookies = cookies.filter { cookie in
            let domain = cookie.domain
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domain == "muse.ai" || domain.hasSuffix(".muse.ai")
        }
        guard !museCookies.isEmpty else { return "" }
        // 路径更长的 Cookie 排在前面，和浏览器的发送顺序一致。
        return museCookies
            .sorted { $0.path.count > $1.path.count }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    private static func cookies(for profileID: UUID) async -> [HTTPCookie] {
        guard #available(iOS 17.0, *) else { return [] }
        let store = WKWebsiteDataStore(forIdentifier: profileID).httpCookieStore
        return await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    /// 平台在响应里换了 Cookie 时写回该账号自己的存储，下一次仍取到同一份登录态。
    private static func storeCookies(from response: URLResponse, for profileID: UUID) async {
        guard #available(iOS 17.0, *),
              let http = response as? HTTPURLResponse,
              let url = http.url else { return }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                headers[key] = value
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        guard !cookies.isEmpty else { return }
        let store = WKWebsiteDataStore(forIdentifier: profileID).httpCookieStore
        for cookie in cookies {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) {
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - 从首页脚本里找订阅 action

    private static func discoverActionID(profileID: UUID, cookieHeader: String) async -> String? {
        if let last = lastDiscoveryAttemptAt, Date().timeIntervalSince(last) < discoveryCooldown {
            return nil
        }
        lastDiscoveryAttemptAt = Date()

        guard let homeURL = URL(string: "\(origin)/") else { return nil }
        var homeRequest = URLRequest(url: homeURL)
        // 首页要按网页要，不能写 application/json：那样拿回来的是 RSC 数据，
        // 里面没有 /_next/static 的脚本地址，action 就永远找不到。
        addHeaders(
            to: &homeRequest,
            cookieHeader: cookieHeader,
            accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        )
        guard let (homeData, homeResponse) = try? await session(for: profileID).data(for: homeRequest) else { return nil }
        await storeCookies(from: homeResponse, for: profileID)
        guard let html = String(data: homeData, encoding: .utf8) else { return nil }

        for path in nextScriptPaths(in: html) {
            guard let scriptURL = URL(string: origin + path) else { continue }
            var request = URLRequest(url: scriptURL)
            addHeaders(to: &request, cookieHeader: cookieHeader, accept: "application/json")
            guard let (data, response) = try? await session(for: profileID).data(for: request) else { continue }
            await storeCookies(from: response, for: profileID)
            guard let script = String(data: data, encoding: .utf8) else { continue }
            if let id = extractActionID(from: script) {
                lastDiscoveryAttemptAt = nil
                return id
            }
        }
        return nil
    }

    private static func nextScriptPaths(in html: String) -> [String] {
        var paths: [String] = []
        var searchStart = html.startIndex
        while let range = html.range(of: "/_next/static/", range: searchStart..<html.endIndex) {
            let rest = html[range.lowerBound...]
            let end = rest.firstIndex(where: { $0 == "\"" || $0 == "'" }) ?? rest.endIndex
            let path = String(rest[..<end])
            if path.hasSuffix(".js"), !paths.contains(path) {
                paths.append(path)
                if paths.count >= 12 { break }
            }
            if end == rest.endIndex { break }
            searchStart = rest.index(after: end)
        }
        return paths
    }

    private static func extractActionID(from script: String) -> String? {
        guard let range = script.range(of: "fetchSubscriptionAction") else { return nil }
        let position = script.distance(from: script.startIndex, to: range.lowerBound)
        let start = max(0, position - 220)
        let startIndex = script.index(script.startIndex, offsetBy: start)
        let endIndex = script.index(script.startIndex, offsetBy: position)
        let slice = String(script[startIndex..<endIndex])
        let reference: Substring
        if let referenceRange = slice.range(of: "createServerReference", options: .backwards) {
            reference = slice[referenceRange.lowerBound...]
        } else {
            reference = slice[...]
        }
        for part in reference.split(separator: "\"", omittingEmptySubsequences: true).reversed() {
            if (32...64).contains(part.count), part.allSatisfy(\.isHexDigit) {
                return String(part)
            }
        }
        return nil
    }

    // MARK: - 读 Muse 的订阅响应

    /// RSC 响应每行一段 JSON；逐行找出带 subscription.usage 的那一块。
    private static func parseSubscriptionResponse(_ body: String) -> String? {
        for rawLine in body.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let start = line.firstIndex(where: { $0 == "{" || $0 == "[" }) else { continue }
            let json = String(line[start...])
            if let text = quotaText(fromJSON: json) { return text }
            let unescaped = json.replacingOccurrences(of: "\\\"", with: "\"")
            if unescaped != json, let text = quotaText(fromJSON: unescaped) { return text }
        }
        return nil
    }

    private static func quotaText(fromJSON line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return findSubscription(in: value, depth: 0)
    }

    private static func findSubscription(in value: Any, depth: Int) -> String? {
        guard depth <= 8 else { return nil }
        if let node = value as? [String: Any], let text = subscriptionText(from: node) {
            return text
        }
        if let node = value as? [String: Any] {
            for child in node.values {
                if let found = findSubscription(in: child, depth: depth + 1) { return found }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let found = findSubscription(in: child, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    private static func subscriptionText(from node: [String: Any]) -> String? {
        let subscription: [String: Any]
        if let sub = node["subscription"] as? [String: Any], sub["usage"] != nil {
            subscription = sub
        } else {
            subscription = node
        }
        guard let usage = subscription["usage"] as? [String: Any] else { return nil }
        let usageKeys = ["state", "percentUsed", "percent_used", "quotaStatus", "quota_status"]
        guard usageKeys.contains(where: { usage[$0] != nil }) else { return nil }

        let subType = string(subscription["subscriptionType"] ?? subscription["subscription_type"]) ?? ""
        let tierName = string((subscription["tier"] as? [String: Any])?["name"])
        let planLabel = string(subscription["usageRowLabel"] ?? subscription["usage_row_label"])
            ?? tierName
            ?? defaultPlanLabel(for: subType)

        let state = string(usage["state"]) ?? ""
        let quotaStatus = string(usage["quotaStatus"] ?? usage["quota_status"]) ?? ""
        let rawPercent = number(usage["percentUsed"] ?? usage["percent_used"])
        let usedPercent: Int?
        if state != "UNLIMITED" {
            if let rawPercent, rawPercent.isFinite {
                usedPercent = Int(min(max(rawPercent.rounded(), 0), 100))
            } else if quotaStatus == "DEPLETED" {
                usedPercent = 100
            } else {
                usedPercent = nil
            }
        } else {
            usedPercent = nil
        }

        let rawValue = string(subscription["usageRowValueLabel"] ?? subscription["usage_row_value_label"])
        let planValue: String
        if let rawValue {
            planValue = rawValue
        } else if state == "UNLIMITED" {
            planValue = "无限额度"
        } else if let usedPercent {
            planValue = "已使用 \(usedPercent)%"
        } else if quotaStatus == "DEPLETED" {
            planValue = "已用尽"
        } else if quotaStatus == "LOW" {
            planValue = "额度偏低"
        } else {
            planValue = "额度充足"
        }

        var planSubtext = string(
            subscription["statusSubtitle"]
                ?? subscription["status_subtitle"]
                ?? subscription["usageRowFooter"]
                ?? subscription["usage_row_footer"]
        )
        if planSubtext == nil,
           let resetsAt = number(usage["resetsAt"] ?? usage["resets_at"]) {
            planSubtext = resetText(from: resetsAt)
        }

        let topupValue = string(subscription["topupRowValueLabel"] ?? subscription["topup_row_value_label"])
        let topupBalance = number(subscription["topupBalance"] ?? subscription["topup_balance"])
        let topupTotal = number(subscription["topupTotal"] ?? subscription["topup_total"])
        let hasTopup = topupValue != nil || (topupTotal ?? 0) > 0

        // 顺序和 Muse 自己的用量面板一致：先是套餐，再是重置时间那一行，最后是已用多少。
        var parts: [String] = [planLabel]
        if let planSubtext, !planSubtext.isEmpty {
            parts.append(planSubtext)
        }
        parts.append(planValue)
        if hasTopup {
            let extraLabel = string(subscription["topupRowLabel"] ?? subscription["topup_row_label"])
                ?? "额外的使用额度"
            let extraPercent: Int?
            if let topupTotal, topupTotal > 0, let topupBalance {
                extraPercent = Int(min(max((((topupTotal - topupBalance) / topupTotal) * 100).rounded(), 0), 100))
            } else {
                extraPercent = nil
            }
            let extraValue = topupValue ?? extraPercent.map { "已使用 \($0)%" }
            parts.append(extraLabel)
            if let extraValue { parts.append(extraValue) }
            parts.append("从不过期")
        }

        let text = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "，")
        return text.isEmpty ? nil : text
    }

    private static func defaultPlanLabel(for subscriptionType: String) -> String {
        switch subscriptionType.uppercased() {
        case "PAID", "PRO", "PROFESSIONAL":
            return "订阅版"
        case "COMPLIMENTARY", "GIFT":
            return "赠送版"
        case "TRIAL":
            return "试用版"
        case "BASIC", "STARTER":
            return "基础版"
        case "TEAM", "BUSINESS":
            return "团队版"
        case "ENTERPRISE":
            return "企业版"
        case "FREE":
            return "免费版"
        default:
            return "基础额度"
        }
    }

    /// 重置时间写成具体日期（例如「重置时间：12月23日」），不写「约 5 天后」：
    /// 这句话会存进账号里，隔一天再看仍是旧的天数，日期才一直成立。
    private static func resetText(from rawTimestamp: Double) -> String? {
        guard rawTimestamp.isFinite,
              rawTimestamp > 1_000_000_000,
              rawTimestamp < 10_000_000_000_000 else {
            return nil
        }
        let seconds = rawTimestamp > 100_000_000_000
            ? Int64((rawTimestamp / 1000).rounded())
            : Int64(rawTimestamp.rounded())
        let now = Int64(Date().timeIntervalSince1970)
        if seconds - now <= 60 { return "即将重置" }
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        let calendar = Calendar(identifier: .gregorian)
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = sameYear ? "M月d日" : "yyyy年M月d日"
        return "重置时间：\(formatter.string(from: date))"
    }

    private static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        // 有些字段会以字符串形式给回来（"1"、"12.5"），照样当数字用。
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return Double(trimmed)
        }
        return nil
    }
}

/// 在 App 启动或回到前台时，给已经用过的 Muse / Hark / Cue / Dot / 小豆 账号不打开网页读一次额度。
/// 同一账号一分钟内不重复请求；失败时保留原来的用量与网页抓取。
@MainActor
final class MuseQuotaRefresher {
    static let shared = MuseQuotaRefresher()

    private var lastAttemptAt: [UUID: Date] = [:]
    private var isRunning = false
    private let minimumInterval: TimeInterval = 60

    /// 只挑已经打开过或保存过量用记录的 Muse / Hark / Cue / Dot / 小豆 账号；全新账号还没登录，不急着标状态。
    func refreshIfNeeded(profiles: [MuseProfile], store: ProfileStore) {
        guard !isRunning else { return }
        let now = Date()
        let candidates = profiles.filter { profile in
            guard profile.isMuseSite || profile.isHarkSite || profile.isCueSite
                || profile.isDotSite || profile.isDoubaoSite else {
                return false
            }
            let hasQuota = !(profile.quotaText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
            guard profile.hasBeenOpened || hasQuota else { return false }
            if let last = lastAttemptAt[profile.id], now.timeIntervalSince(last) < minimumInterval {
                return false
            }
            return true
        }
        guard !candidates.isEmpty else { return }
        for profile in candidates {
            lastAttemptAt[profile.id] = now
        }
        isRunning = true
        Task { @MainActor in
            defer { self.isRunning = false }
            for profile in candidates {
                guard let current = store.profile(with: profile.id),
                      current.isMuseSite || current.isHarkSite || current.isCueSite
                        || current.isDotSite || current.isDoubaoSite else {
                    continue
                }
                let outcome: MuseQuotaOutcome
                if current.isDoubaoSite {
                    outcome = await DoubaoQuotaProtocol.fetch(profileID: current.id)
                } else if current.isDotSite {
                    outcome = await DotQuotaProtocol.fetch(profileID: current.id)
                } else if current.isCueSite {
                    outcome = await CueQuotaProtocol.fetch(profileID: current.id)
                } else if current.isHarkSite {
                    outcome = await HarkQuotaProtocol.fetch(profileID: current.id)
                } else {
                    outcome = await MuseQuotaProtocol.fetch(profileID: current.id)
                }
                MuseQuotaRefresher.apply(outcome, profileID: current.id, store: store)
            }
        }
    }

    /// 把一次协议结果写进账号；只有真正读到内容时才改写用量，未登录时只标状态。
    static func apply(_ outcome: MuseQuotaOutcome, profileID: UUID, store: ProfileStore) {
        switch outcome {
        case .success(let info):
            let text = info.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, store.profile(with: profileID) != nil else { return }
            store.updateQuota(profileID, text: text, refreshesTimestamp: true)
            if store.profile(with: profileID)?.needsReLogin == true {
                store.setNeedsReLogin(profileID, false)
            }
        case .needsAuth:
            guard let profile = store.profile(with: profileID) else { return }
            // 保留页面上原本停着的登录地址，只把「需重新登录」标上。
            store.setNeedsReLogin(profileID, true, loginPageAddress: profile.loginPageAddress)
        case .fallback:
            break
        }
    }
}
