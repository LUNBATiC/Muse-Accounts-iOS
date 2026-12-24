import SwiftUI
import UIKit
import WebKit

/// One account's live page: its web view, its loading state, and the coordinator that
/// receives messages from the page. A page outlives the screen that showed it, which is
/// what makes returning to an account instant instead of a full reload.
@MainActor
final class MusePage {
    let profileID: UUID
    let siteAddress: String
    /// 这个账号网页使用的时区、语言与浏览器标识；设置变化时页面会重新创建。
    let webIdentity: ProfileWebIdentity
    let webView: WKWebView
    let controls: MuseWebViewControls
    private let websiteDataStore: WKWebsiteDataStore?
    private var activeProxyNodeID: UUID?

    /// Set by the screen showing the page, so the page's own back gesture can pop it.
    var onBack: (() -> Void)?
    var lastUsed = Date()

    init(
        profileID: UUID,
        siteAddress: String,
        webIdentity: ProfileWebIdentity,
        build: (WKWebViewConfiguration) -> WKWebView
    ) {
        self.profileID = profileID
        self.siteAddress = siteAddress
        self.webIdentity = webIdentity

        let controls = MuseWebViewControls()
        self.controls = controls

        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        let isMusePage = MuseSite.isMuse(siteAddress)
        // Muse's own page keeps its media ready; other sites don't autoplay video,
        // which keeps their pages lighter and smoother to scroll.
        configuration.mediaTypesRequiringUserActionForPlayback = isMusePage ? [] : .all
        configuration.defaultWebpagePreferences.preferredContentMode =
            UIDevice.current.userInterfaceIdiom == .pad ? .desktop : .mobile

        let userContentController = WKUserContentController()
        let coordinator = MuseWebView.Coordinator(controls: controls)
        // 这个账号设置的时区与语言在页面脚本运行前注入，只对这个账号的网页生效。
        if let identityScript = webIdentity.injectionScript {
            userContentController.addUserScript(
                WKUserScript(
                    source: identityScript,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false
                )
            )
        }
        // Passkeys don't work inside an app's web view, where sites like Google's
        // otherwise ask for one over Bluetooth and stall; reporting none available
        // lets them fall back to a password sign-in.
        userContentController.addUserScript(
            WKUserScript(
                source: MuseWebView.passkeyFallbackScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        // Reading the newest message works on every site: Muse and the common AI sites
        // use their own selectors, and anything else falls back to the generic ones.
        // Only Muse gets the chrome cleanup, which is specific to its own layout.
        userContentController.add(coordinator, name: "latestMessage")
        // 网页里的下载（blob:、data:、跨域的 download 链接）交给 App 存进“文件”App。
        userContentController.add(coordinator, name: "fileDownload")
        userContentController.addUserScript(
            WKUserScript(
                source: MuseDownloadObserver.script(),
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        userContentController.addUserScript(
            WKUserScript(
                source: MuseMessageObserver.script(adapter: SiteAdapter.forAddress(siteAddress)),
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        if isMusePage {
            userContentController.addUserScript(
                WKUserScript(
                    source: MuseWebView.chromeCleanupScript,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true
                )
            )
            // 额度／用量只从 Muse 自己的页面上读，别家网站的“限额”之类文字不算，
            // 读不到就不发任何东西。
            userContentController.add(coordinator, name: "quotaInfo")
            userContentController.addUserScript(
                WKUserScript(
                    source: MuseQuotaObserver.script(),
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true
                )
            )
        }
        configuration.userContentController = userContentController

        if #available(iOS 17.0, *) {
            let store = WKWebsiteDataStore(forIdentifier: profileID)
            configuration.websiteDataStore = store
            self.websiteDataStore = store
        } else {
            configuration.websiteDataStore = .nonPersistent()
            self.websiteDataStore = nil
        }

        let webView = build(configuration)
        // 设置了这个账号的浏览器标识时，网页读到的 User-Agent 换成这里填写的值。
        if !webIdentity.userAgent.isEmpty {
            webView.customUserAgent = webIdentity.userAgent
        }
        let pageBackground = UIColor(red: 0.055, green: 0.055, blue: 0.06, alpha: 1)
        webView.isOpaque = false
        webView.backgroundColor = pageBackground
        webView.underPageBackgroundColor = pageBackground
        webView.scrollView.isOpaque = false
        webView.scrollView.backgroundColor = pageBackground
        webView.uiDelegate = coordinator
        webView.navigationDelegate = coordinator
        // The page's own back-forward gesture would compete with the edge gesture
        // below, so the edge gesture handles both going back and leaving the account.
        webView.allowsBackForwardNavigationGestures = false

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(
            coordinator,
            action: #selector(MuseWebView.Coordinator.handleRefresh(_:)),
            for: .valueChanged
        )
        webView.scrollView.refreshControl = refreshControl

        let edgePan = UIScreenEdgePanGestureRecognizer(
            target: coordinator,
            action: #selector(MuseWebView.Coordinator.handleBackEdgePan(_:))
        )
        edgePan.edges = .left
        edgePan.delegate = coordinator
        webView.addGestureRecognizer(edgePan)

        let forwardEdgePan = UIScreenEdgePanGestureRecognizer(
            target: coordinator,
            action: #selector(MuseWebView.Coordinator.handleForwardEdgePan(_:))
        )
        forwardEdgePan.edges = .right
        forwardEdgePan.delegate = coordinator
        webView.addGestureRecognizer(forwardEdgePan)

        coordinator.observeProgress(of: webView)
        controls.attach(webView)
        controls.fallbackURL = URL(string: siteAddress) ?? MuseWebView.homeURL
        self.webView = webView
        self.coordinator = coordinator
        coordinator.page = self
        controls.prepareLoad = { [weak self] in
            self?.applyCurrentProxyConfiguration()
        }

        if controls.prepareForNavigation() {
            if let url = URL(string: siteAddress) {
                webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy))
            } else {
                webView.load(URLRequest(url: MuseWebView.homeURL, cachePolicy: .useProtocolCachePolicy))
            }
        }
    }

    /// 每次真正加载前按当前账号设置和代理池挑节点；代理池全都不可用时返回明确原因。
    private func applyCurrentProxyConfiguration() -> String? {
        let resolution = ProfileProxySupport.resolve(for: profileID)
        switch resolution {
        case .direct:
            if #available(iOS 17.0, *) {
                websiteDataStore?.proxyConfigurations = []
            }
            activeProxyNodeID = nil
            return nil
        case .proxy(let proxy, let nodeID):
            if #available(iOS 17.0, *) {
                websiteDataStore?.proxyConfigurations = [proxy]
            }
            activeProxyNodeID = nodeID
            return nil
        case .unavailable(let message):
            if #available(iOS 17.0, *) {
                websiteDataStore?.proxyConfigurations = []
            }
            activeProxyNodeID = nil
            return message
        }
    }

    func recordProxySuccess() {
        ProfileProxySupport.recordSuccess(for: activeProxyNodeID)
    }

    func recordProxyFailure() {
        ProfileProxySupport.recordFailure(for: activeProxyNodeID)
    }

    private(set) var coordinator: MuseWebView.Coordinator!

    /// 刚为需重新登录的账号打开页面后，等页面加载完就马上读一次额度／用量。
    private var refreshesQuotaOnLoad = false

    /// 页面加载完成后读一次额度／用量；还在加载就等加载完再读。
    func refreshQuotaWhenLoaded() {
        if webView.isLoading {
            refreshesQuotaOnLoad = true
        } else {
            refreshQuotaNow()
        }
    }

    /// 让页面立刻读一遍页面上显示的额度／用量；读不到时沿用原来的用量。
    func refreshQuotaNow() {
        webView.evaluateJavaScript(
            "window.__maamQuotaNow && window.__maamQuotaNow()",
            completionHandler: nil
        )
    }

    /// 单个账号卡片手动「刷新用量」：让页面立刻读一次它显示的额度／用量，
    /// 把读到的文字交回；读不到或脚本出错时交回 nil，原来的用量保持不变。
    func refreshQuotaNowForCard(completion: @escaping @MainActor (String?) -> Void) {
        webView.callAsyncJavaScript(
            "return await window.__maamRefreshQuotaNow();",
            arguments: [:],
            in: nil,
            in: .page
        ) { result in
            Task { @MainActor in
                let value = try? result.get()
                let text = value as? String
                completion(text?.isEmpty == false ? text : nil)
            }
        }
    }

    /// 页面导航完成时调用：打开操作要求的用量读取在这里补上。
    func pageDidFinishLoading() {
        guard refreshesQuotaOnLoad else { return }
        refreshesQuotaOnLoad = false
        refreshQuotaNow()
    }

    /// 页面加载失败时不再等这一次读取，原来的用量保持不变。
    func pageDidFailLoading() {
        refreshesQuotaOnLoad = false
    }

    /// Releases everything the page holds, so a dropped page really frees its process.
    func tearDown() {
        controls.isSuppressingFailures = true
        webView.stopLoading()
        coordinator.stopObservingProgress()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "latestMessage")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "quotaInfo")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "fileDownload")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }
}

/// Keeps a small number of recently used account pages alive. Switching between them
/// restores the exact conversation and scroll position instead of reloading.
@MainActor
final class MusePagePool {
    static let shared = MusePagePool()

    /// Called when a page captures a newer latest-message preview.
    var onPreviewCaptured: ((UUID, String) -> Void)?

    /// Called when an account's page lands on (or leaves) its sign-in page; the
    /// address is the sign-in page it stopped on, nil once it is fine.
    var onLoginRequired: ((UUID, Bool, String?) -> Void)?

    /// Called when a page shows a quota／usage line the app had not seen yet.
    var onQuotaCaptured: ((UUID, String) -> Void)?

    /// Three chat pages is roughly 200–450MB; more than that and iOS starts killing
    /// processes under memory pressure. A room in progress pins its own pages, and the
    /// pool grows just enough to hold them.
    private let baseCapacity = 3
    private var pages: [UUID: MusePage] = [:]
    private var activeProfileID: UUID?
    /// Pages that must not be evicted while a room is using them.
    private var pinnedIDs: Set<UUID> = []

    private var capacity: Int { max(baseCapacity, pinnedIDs.count + 1) }

    private init() {}

    /// 当前显示在屏幕上的账号页面；没在显示时是 nil。
    var activePage: MusePage? {
        guard let activeProfileID else { return nil }
        return pages[activeProfileID]
    }

    /// 最近用过的账号页面：内置大脑和群聊默认操作它（先看屏幕上的，再看最近用过的）。
    var latestPage: MusePage? {
        if let active = activePage { return active }
        return pages.values.max { $0.lastUsed < $1.lastUsed }
    }

    /// 多 AI 群聊进行中，把这些账号的页面钉住，不让它们被换出。
    func pin(_ profileIDs: Set<UUID>) {
        pinnedIDs = profileIDs
        evictBeyondCapacity()
    }

    /// 只松开这些账号的页面，别的钉住页面照旧。
    func unpin(_ profileIDs: Set<UUID>) {
        pinnedIDs.subtract(profileIDs)
        evictBeyondCapacity()
    }

    func page(for profile: MuseProfile) -> MusePage {
        let profileID = profile.id
        let webIdentity = profile.webIdentity
        if let existing = pages[profileID],
           existing.siteAddress == profile.siteAddress,
           existing.webIdentity == webIdentity {
            existing.lastUsed = Date()
            return existing
        }
        if pages[profileID] != nil {
            // The account now opens another site, or its time zone, language or
            // browser name changed, so its old page no longer applies. Its saved
            // website session stays in its own data store either way.
            evict(profileID)
        }

        let page = MusePage(
            profileID: profileID,
            siteAddress: profile.siteAddress,
            webIdentity: webIdentity
        ) { configuration in
            WKWebView(frame: .zero, configuration: configuration)
        }
        pages[profileID] = page
        evictBeyondCapacity()
        return page
    }

    func pageIfPresent(for profileID: UUID) -> MusePage? {
        pages[profileID]
    }

    /// Marks the page on screen, so it is never evicted underneath the user.
    func markActive(_ profileID: UUID?) {
        activeProfileID = profileID
    }

    /// Removes one account's page. Used when its session is cleared or the account
    /// is deleted, so the freed data is not still held by a live page.
    func evict(_ profileID: UUID) {
        guard let page = pages.removeValue(forKey: profileID) else { return }
        if activeProfileID == profileID {
            activeProfileID = nil
        }
        page.tearDown()
    }

    /// A memory warning means the pool is no longer a luxury worth keeping.
    func evictAllButActive() {
        for profileID in pages.keys where profileID != activeProfileID {
            evict(profileID)
        }
    }

    /// App 进入后台时放掉不在屏幕上、也没被群聊用着的页面，降低被系统回收的风险；
    /// 正在看的页面和群聊钉住的页面保持不动。
    func evictIdlePages() {
        for profileID in Array(pages.keys)
        where profileID != activeProfileID && !pinnedIDs.contains(profileID) {
            evict(profileID)
        }
    }

    /// 代理池里的节点变了：把这个池正在用的账号页面换掉，下次打开按新节点重新加载。
    func evictPages(usingProxyPool poolID: UUID) {
        let ids = pages.keys.filter { profileID in
            ProfileProxyStore.shared.settings(for: profileID).assignedPoolID == poolID
        }
        for id in ids {
            evict(id)
        }
    }

    private func evictBeyondCapacity() {
        while pages.count > capacity {
            let candidates = pages.filter {
                $0.key != activeProfileID && !pinnedIDs.contains($0.key)
            }
            guard let oldest = candidates.min(by: { $0.value.lastUsed < $1.value.lastUsed }) else {
                return
            }
            evict(oldest.key)
        }
    }
}

/// A cheap UIView whose only job is to host whichever page's web view is current.
/// Swapping hosts here avoids moving a web view out of a live SwiftUI hierarchy.
final class MuseWebViewContainer: UIView {
    private weak var hosted: WKWebView?

    func host(_ webView: WKWebView) {
        guard hosted !== webView else {
            webView.frame = bounds
            return
        }
        hosted?.removeFromSuperview()
        hosted = webView
        webView.removeFromSuperview()
        addSubview(webView)
        webView.frame = bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    func detachHosted() {
        hosted?.removeFromSuperview()
        hosted = nil
    }
}
