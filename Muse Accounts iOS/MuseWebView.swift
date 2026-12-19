import SwiftUI
import UIKit
import WebKit

/// Owns one account page's navigation and loading state, so the surrounding
/// controls, progress bar and error handling can all be native SwiftUI.
final class MuseWebViewControls: ObservableObject {
    @Published private(set) var progress: Double = 0
    @Published private(set) var loadError: String?
    @Published private(set) var hasLoadedContent = false
    @Published private(set) var currentURL: URL?

    private weak var webView: WKWebView?

    /// Where a reload goes when the page has no loaded address yet.
    var fallbackURL = MuseWebView.homeURL

    /// Failures that arrive while the page is being torn down or reloaded on purpose
    /// are the OS cancelling a load, not something the user should see.
    var isSuppressingFailures = false

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func reload() {
        guard let webView else { return }
        loadError = nil
        if let url = webView.url {
            webView.load(URLRequest(url: url))
        } else {
            webView.load(URLRequest(url: fallbackURL))
        }
    }

    /// Loads the account's own start page again, no matter how far the page
    /// has wandered into other pages or sites.
    func goHome() {
        guard let webView else { return }
        loadError = nil
        progress = 0
        webView.load(URLRequest(url: fallbackURL, cachePolicy: .useProtocolCachePolicy))
    }

    /// Goes back one page in the account's own web history; false when there is
    /// no page to go back to, so the caller can leave the account instead.
    @discardableResult
    func goBack() -> Bool {
        guard let webView, webView.canGoBack else { return false }
        webView.goBack()
        return true
    }

    /// Opens a page in this account's own page, keeping its session.
    func openAddress(_ address: String) {
        guard let webView, let url = URL(string: address) else { return }
        loadError = nil
        progress = 0
        webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy))
    }

    func recordCurrentURL(_ url: URL?) {
        currentURL = url
    }

    func dismissError() {
        loadError = nil
    }

    func recordProgress(_ value: Double) {
        progress = value
    }

    func recordSuccess() {
        hasLoadedContent = true
        loadError = nil
        progress = 1
    }

    func recordFailure(_ message: String) {
        guard !isSuppressingFailures else { return }
        progress = 0
        loadError = message
    }
}

struct MuseWebView: UIViewRepresentable {
    let profile: MuseProfile

    static let homeURL = URL(string: "https://muse.ai/")!

    func makeCoordinator() -> Coordinator {
        MusePagePool.shared.page(for: profile).coordinator
    }

    func makeUIView(context: Context) -> MuseWebViewContainer {
        let container = MuseWebViewContainer()
        let page = MusePagePool.shared.page(for: profile)
        page.onBack = { [weak page] in
            page?.webView.goBack()
        }
        container.host(page.webView)
        return container
    }

    func updateUIView(_ container: MuseWebViewContainer, context: Context) {
        let page = MusePagePool.shared.page(for: profile)
        container.host(page.webView)
    }

    static func dismantleUIView(_ container: MuseWebViewContainer, coordinator: Coordinator) {
        container.detachHosted()
    }

    /// In-app web views cannot use passkeys, so sites like Google ask for one over
    /// Bluetooth and stall. Reporting none available lets them fall back to a password.
    static let passkeyFallbackScript = #"""
    (() => {
      try {
        if (window.PublicKeyCredential) {
          window.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable = () => Promise.resolve(false);
          window.PublicKeyCredential.isConditionalMediationAvailable = () => Promise.resolve(false);
        }
      } catch (e) {}
      try {
        if (navigator.credentials) {
          const unsupported = () => Promise.reject(new DOMException("Passkey unavailable here", "NotSupportedError"));
          navigator.credentials.get = unsupported;
          navigator.credentials.create = unsupported;
        }
      } catch (e) {}
    })();
    """#

    /// Trimmed to what a single-account in-app browser never needs: the site's
    /// own "get the app" banners would otherwise cover page content.
    static let chromeCleanupScript = #"""
    (() => {
      const css = `
        :root { -webkit-tap-highlight-color: transparent; }
        html, body { overscroll-behavior-y: contain; }
        [class*="smart-banner" i],
        [id*="smartbanner" i],
        [class*="smartbanner" i],
        [class*="install-banner" i],
        [class*="app-banner" i],
        [class*="download-app" i],
        [class*="add-to-home" i],
        [data-testid*="app-banner" i],
        [data-testid*="install-app" i] {
          display: none !important;
        }
      `;

      const style = document.createElement("style");
      style.setAttribute("data-muse-accounts", "chrome-cleanup");
      style.textContent = css;

      function attach() {
        const target = document.head || document.documentElement;
        if (target && !style.isConnected) target.appendChild(style);
      }

      attach();
      document.addEventListener("DOMContentLoaded", attach, { once: true });
    })();
    """#

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
        let controls: MuseWebViewControls
        weak var page: MusePage?
        private var progressObservation: NSKeyValueObservation?
        private var urlObservation: NSKeyValueObservation?
        private var lastEdgeSwipeAt: Date?

        init(controls: MuseWebViewControls) {
            self.controls = controls
        }

        @objc func handleBackEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            let translation = gesture.translation(in: gesture.view)
            guard translation.x > 60 else { return }
            let now = Date()
            let isDoubleSwipe = lastEdgeSwipeAt.map { now.timeIntervalSince($0) < 0.6 } ?? false
            lastEdgeSwipeAt = isDoubleSwipe ? nil : now

            // One swipe goes back to the previous page; two quick swipes leave the
            // account for the list, so browsing never strands the user in the page.
            if !isDoubleSwipe, let webView = gesture.view as? WKWebView, webView.canGoBack {
                webView.goBack()
            } else {
                page?.onBack?()
            }
        }

        /// The edge gesture keeps working alongside the page's own scrolling and
        /// gestures, so a site's scripts cannot swallow the way out.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == "latestMessage",
                  let text = message.body as? String,
                  let profileID = page?.profileID else {
                return
            }
            MusePagePool.shared.onPreviewCaptured?(profileID, text)
        }

        func observeProgress(of webView: WKWebView) {
            progressObservation = webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] webView, _ in
                self?.controls.recordProgress(webView.estimatedProgress)
            }
            urlObservation = webView.observe(\.url, options: [.initial, .new]) { [weak self] webView, _ in
                self?.controls.recordCurrentURL(webView.url)
            }
        }

        func stopObservingProgress() {
            progressObservation = nil
            urlObservation = nil
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            sender.endRefreshing()
            controls.reload()
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            controls.recordProgress(max(webView.estimatedProgress, 0.03))
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            controls.recordProgress(max(webView.estimatedProgress, 0.03))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.scrollView.refreshControl?.endRefreshing()
            controls.recordSuccess()
            // A finished navigation is a page worth being able to reopen, so its
            // address and title are kept for this account only.
            if let profileID = page?.profileID {
                VisitedPageStore.shared.record(
                    profileID: profileID,
                    address: webView.url,
                    title: webView.title
                )
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            webView.scrollView.refreshControl?.endRefreshing()
            handleNavigationFailure(error)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            webView.scrollView.refreshControl?.endRefreshing()
            handleNavigationFailure(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // Reload the page the user was on rather than dropping back to the start page.
            let currentURL = webView.url
            webView.reload()
            if currentURL == nil {
                let address = page?.siteAddress ?? MuseWebView.homeURL.absoluteString
                webView.load(URLRequest(url: URL(string: address) ?? MuseWebView.homeURL))
            }
        }

        /// Links that ask for a new window (sign-in hand-offs, attachment previews, help
        /// pages) would otherwise do nothing at all. They open in this same page instead,
        /// which keeps the account's session and needs no second browser.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        /// Muse's export and attachment links are downloads; without this they fail silently.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.shouldPerformDownload else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.download)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.prompt)
        }

        /// A page that is merely interrupted (a cancelled load, a download, or a
        /// redirect the site recovers from) is not a failure worth covering the page for.
        private func handleNavigationFailure(_ error: Error) {
            let nsError = error as NSError
            guard nsError.domain == NSURLErrorDomain || nsError.domain == "WebKitErrorDomain" else {
                return
            }
            switch nsError.code {
            case NSURLErrorCancelled, 102:
                return
            default:
                break
            }
            controls.recordFailure(Self.friendlyMessage(for: nsError))
        }

        private static func friendlyMessage(for error: NSError) -> String {
            guard error.domain == NSURLErrorDomain else {
                return "页面暂时无法加载。"
            }
            switch error.code {
            case NSURLErrorNotConnectedToInternet:
                return "网络似乎已断开，请检查连接。"
            case NSURLErrorTimedOut:
                return "连接超时，Muse 没有及时响应。"
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
                return "无法连接到 Muse 服务器。"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
                return "与 Muse 的安全连接失败。"
            default:
                return "页面暂时无法加载。"
            }
        }
    }
}

extension MuseWebView.Coordinator: WKDownloadDelegate {
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        // Documents is the only folder the app may write to without the user picking one,
        // and it is where the Files app shows what was downloaded.
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            completionHandler(nil)
            return
        }
        var destination = directory.appendingPathComponent(suggestedFilename)
        if FileManager.default.fileExists(atPath: destination.path) {
            let base = destination.deletingPathExtension().lastPathComponent
            let extensionName = destination.pathExtension
            let stamp = Int(Date().timeIntervalSince1970)
            let name = extensionName.isEmpty ? "\(base)-\(stamp)" : "\(base)-\(stamp).\(extensionName)"
            destination = directory.appendingPathComponent(name)
        }
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {}

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {}
}

struct MuseAccountView: View {
    let profile: MuseProfile
    var onSessionViewClosed: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var statusControls: MuseWebViewControls?

    /// The page is kept by the pool, so returning to an account restores the exact
    /// conversation and scroll position it was left at.
    private var page: MusePage {
        MusePagePool.shared.page(for: profile)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Fills the status bar and Dynamic Island area with the page's own colour,
            // so the only thing that moves down is Muse's interface.
            Color(red: 0.055, green: 0.055, blue: 0.06)
                .ignoresSafeArea()

            MuseWebView(profile: profile)

            if let statusControls {
                MusePageStatusOverlay(
                    controls: statusControls,
                    profile: profile,
                    onExit: { dismiss() }
                )
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            statusControls = page.controls
            page.onBack = { dismiss() }
            page.lastUsed = Date()
            MusePagePool.shared.markActive(profile.id)
            Haptics.accountOpened()
        }
        .onDisappear {
            // The screen is gone but the page stays pooled; the dismantle hook still
            // hears about it, matching how a pending session clear is completed.
            MusePagePool.shared.markActive(nil)
            onSessionViewClosed()
        }
    }
}

/// Watches one page's loading state and shows its splash, progress and failures.
private struct MusePageStatusOverlay: View {
    @ObservedObject var controls: MuseWebViewControls
    let profile: MuseProfile
    let onExit: () -> Void

    @State private var isSplashVisible: Bool
    /// Set for a moment after the address is copied, so the tap has a visible result.
    @State private var copyNotice: String?
    @State private var isShowingVisitedPages = false

    init(controls: MuseWebViewControls, profile: MuseProfile, onExit: @escaping () -> Void) {
        self.controls = controls
        self.profile = profile
        self.onExit = onExit
        // A page restored from the pool already has its content, so it needs no splash.
        _isSplashVisible = State(initialValue: !controls.hasLoadedContent)
    }

    var body: some View {
        ZStack(alignment: .top) {
            if isSplashVisible {
                MuseLoadingSplashView(profile: profile)
                    .transition(.opacity)
                    .zIndex(1)
            }

            if controls.loadError == nil, controls.progress > 0, controls.progress < 1 {
                ProgressView(value: controls.progress)
                    .progressViewStyle(.linear)
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                    .zIndex(2)
            }

            if isAwayFromHome {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        homeButton
                        reloadButton
                        copyAddressButton
                    }
                    if let copyNotice {
                        Text(copyNotice)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
                .padding(.top, 10)
                .zIndex(2)
            }

            if let message = controls.loadError {
                if controls.hasLoadedContent {
                    failureBanner(message)
                        .zIndex(2)
                } else {
                    failurePanel(message)
                        .zIndex(3)
                }
            }

            if controls.hasLoadedContent {
                visitedPagesButton
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 12)
                    .padding(.top, 10)
                    .zIndex(2)
            }
        }
        .sheet(isPresented: $isShowingVisitedPages) {
            VisitedPagesSheet(profile: profile) { address in
                controls.openAddress(address)
            }
        }
        .onChange(of: controls.hasLoadedContent) { _, hasLoaded in
            guard hasLoaded else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                isSplashVisible = false
            }
        }
        .task {
            // A page that is restored from the pool already has its content, so the
            // splash is only a flicker; a fresh page needs the short minimum.
            if !controls.hasLoadedContent {
                try? await Task.sleep(for: .milliseconds(320))
            }
            guard controls.hasLoadedContent else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                isSplashVisible = false
            }
        }
    }

    /// The account page always has a way back to its own start page, even when
    /// the page has opened other websites that leave no browser history behind.
    private var isAwayFromHome: Bool {
        guard let currentURL = controls.currentURL else { return false }
        let homeURL = URL(string: profile.siteAddress) ?? MuseWebView.homeURL
        // A site's own chat pages change their path all the time, so only another
        // host counts as being away from the account's home page.
        return currentURL.host?.lowercased() != homeURL.host?.lowercased()
    }

    private var currentSiteHost: String? {
        guard let host = controls.currentURL?.host, !host.isEmpty else { return nil }
        return host
    }

    private var homeButton: some View {
        Button {
            controls.goHome()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Label(
                    profile.isMuseSite ? "回到 Muse 主页" : "回到主页",
                    systemImage: "house.fill"
                )
                .font(.footnote.weight(.semibold))
                if let currentSiteHost {
                    Label(currentSiteHost, systemImage: "globe")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel("当前网站：\(currentSiteHost)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(profile.isMuseSite ? "回到 Muse 主页" : "回到主页")
    }

    /// Reloads the page the account is on right now, without leaving it or
    /// touching the account's saved session.
    private var reloadButton: some View {
        Button {
            controls.reload()
        } label: {
            Label("刷新页面", systemImage: "arrow.clockwise")
                .font(.footnote.weight(.semibold))
                .labelStyle(.iconOnly)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("刷新页面")
    }

    /// Copies the address of the page the account is on right now, so it can be
    /// pasted elsewhere without typing it again.
    private var copyAddressButton: some View {
        Button {
            guard let address = controls.currentURL?.absoluteString, !address.isEmpty else { return }
            UIPasteboard.general.string = address
            withAnimation(.easeOut(duration: 0.2)) {
                copyNotice = "已复制网址"
            }
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                withAnimation(.easeOut(duration: 0.25)) {
                    copyNotice = nil
                }
            }
        } label: {
            Label("复制网址", systemImage: "link")
                .font(.footnote.weight(.semibold))
                .labelStyle(.iconOnly)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("复制当前网页网址")
    }

    /// Opens this account's short list of visited pages.
    private var visitedPagesButton: some View {
        Button {
            isShowingVisitedPages = true
        } label: {
            Label("最近访问", systemImage: "clock.arrow.circlepath")
                .font(.footnote.weight(.semibold))
                .labelStyle(.iconOnly)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("最近访问的页面")
    }

    /// Shown only when there is nothing to look at yet.
    private func failurePanel(_ message: String) -> some View {
        VStack(spacing: 10) {
            Label("网页连接暂时失败", systemImage: "wifi.exclamationmark")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("重试") {
                controls.reload()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(Color.black.ignoresSafeArea())
    }

    /// Shown over a page that already loaded, so the page stays usable.
    private func failureBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.footnote)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("重试") {
                controls.reload()
            }
            .font(.footnote.weight(.semibold))
            Button {
                controls.dismissError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}
