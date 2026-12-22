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
    @Published private(set) var downloadNotice: String?

    private weak var webView: WKWebView?

    /// Where a reload goes when the page has no loaded address yet.
    var fallbackURL = MuseWebView.homeURL

    /// 每次真正加载前调用，用来按当前代理设置或代理池换节点；返回非空表示这次加载要明确失败。
    var prepareLoad: (() -> String?)?

    func prepareForNavigation() -> Bool {
        if let message = prepareLoad?() {
            progress = 0
            loadError = message
            return false
        }
        loadError = nil
        return true
    }

    /// Failures that arrive while the page is being torn down or reloaded on purpose
    /// are the OS cancelling a load, not something the user should see.
    var isSuppressingFailures = false

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func reload() {
        guard let webView else { return }
        guard prepareForNavigation() else { return }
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
        guard prepareForNavigation() else { return }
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

    /// Opens a page in this account's own page, keeping its session. Only
    /// validated https addresses are opened.
    func openAddress(_ address: String) {
        guard let webView, let validAddress = MuseSite.validated(address),
              let url = URL(string: validAddress) else { return }
        guard prepareForNavigation() else { return }
        progress = 0
        webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy))
    }

    /// Searches the page's own text and reports how many matches it found,
    /// highlighting them without changing the page or its session.
    func find(_ query: String) async -> Int {
        guard let webView else { return 0 }
        let script = MuseWebView.findHelperScript
            + "\nwindow.__museFind.search(\(MuseWebView.javascriptString(query)))"
        let value = try? await webView.evaluateJavaScript(script)
        return (value as? NSNumber)?.intValue ?? 0
    }

    /// Moves the highlight to one match and scrolls the page to it.
    func selectFindMatch(_ index: Int) async {
        guard let webView else { return }
        _ = try? await webView.evaluateJavaScript(
            "window.__museFind && window.__museFind.go(\(index))"
        )
    }

    /// Removes every find highlight, leaving the page where it is.
    func clearFindHighlights() async {
        guard let webView else { return }
        _ = try? await webView.evaluateJavaScript(
            "window.__museFind && window.__museFind.clear()"
        )
    }

    /// 只读当前页面显示的文字，不改网页、页面里的输入或它的会话。
    func readableText() async -> String {
        guard let webView else { return "" }
        let script = #"""
        (() => {
          const body = document.body;
          if (!body) { return ""; }
          return (body.innerText || "").replace(/\u00a0/g, " ").trim();
        })()
        """#
        let value = try? await webView.evaluateJavaScript(script)
        return (value as? String) ?? ""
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

    /// Shows a short notice when a download finishes or fails, so the user
    /// always learns where the file went or why it did not arrive.
    func recordDownloadNotice(_ message: String) {
        downloadNotice = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if downloadNotice == message {
                downloadNotice = nil
            }
        }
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

    /// In-app web views cannot use passkeys. Most sites notice and offer a password
    /// instead, but a few (Google's sign-in, Claude's) ask for one over Bluetooth and
    /// stall there instead. Only those hosts get passkeys hidden; every other site
    /// keeps whatever passkey support its own browser context gives it.
    static let passkeyFallbackScript = #"""
    (() => {
      const host = (location.hostname || "").toLowerCase();
      const blocked = [
        "google.com",
        "googleapis.com",
        "gstatic.com",
        "claude.ai",
        "anthropic.com"
      ];
      const isBlocked = blocked.some((domain) => host === domain || host.endsWith("." + domain));
      if (!isBlocked) { return; }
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

    /// Page-side half of the find bar: it marks every match inside a highlight
    /// container and scrolls to the one being stepped through.
    static let findHelperScript = #"""
    (() => {
      if (window.__museFind) { return true; }
      const HIGHLIGHT = "muse-accounts-find";
      const ACTIVE = "muse-accounts-find-active";
      const style = document.createElement("style");
      style.setAttribute("data-muse-accounts", "find-highlight");
      style.textContent = `
        mark.${HIGHLIGHT} { background: #ffd60a; color: #000; border-radius: 2px; }
        mark.${ACTIVE} { background: #ff9f0a; }
      `;
      const attachStyle = () => {
        const target = document.head || document.documentElement;
        if (target && !style.isConnected) target.appendChild(style);
      };
      attachStyle();
      document.addEventListener("DOMContentLoaded", attachStyle, { once: true });

      const skipTags = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEXTAREA", "INPUT", "SELECT", "IFRAME"]);

      function isSkipped(node) {
        let element = node.parentElement;
        while (element) {
          if (skipTags.has(element.tagName)) { return true; }
          if (element.isContentEditable) { return true; }
          if (element.classList && element.classList.contains(HIGHLIGHT)) { return true; }
          element = element.parentElement;
        }
        return false;
      }

      // Plain text nodes are wrapped in a mark, so the page's own markup and
      // listeners stay exactly as they were.
      function highlight(query) {
        const filter = document.createTreeWalker(
          document.body || document.documentElement,
          NodeFilter.SHOW_TEXT,
          {
            acceptNode: (node) => {
              if (!node.nodeValue || !node.nodeValue.trim()) { return NodeFilter.FILTER_REJECT; }
              if (isSkipped(node)) { return NodeFilter.FILTER_REJECT; }
              return NodeFilter.FILTER_ACCEPT;
            }
          }
        );
        const nodes = [];
        while (filter.nextNode()) { nodes.push(filter.currentNode); }
        const lowered = query.toLowerCase();
        let count = 0;
        nodes.forEach((node) => {
          const text = node.nodeValue;
          const lower = text.toLowerCase();
          let index = lower.indexOf(lowered);
          if (index === -1) { return; }
          const fragment = document.createDocumentFragment();
          let cursor = 0;
          while (index !== -1) {
            if (index > cursor) { fragment.appendChild(document.createTextNode(text.slice(cursor, index))); }
            const mark = document.createElement("mark");
            mark.className = HIGHLIGHT;
            mark.textContent = text.slice(index, index + query.length);
            mark.dataset.museFindIndex = String(count);
            fragment.appendChild(mark);
            count += 1;
            cursor = index + query.length;
            index = lower.indexOf(lowered, cursor);
          }
          if (cursor < text.length) { fragment.appendChild(document.createTextNode(text.slice(cursor))); }
          if (node.parentNode) { node.parentNode.replaceChild(fragment, node); }
        });
        return count;
      }

      function marks() { return Array.from(document.querySelectorAll(`mark.${HIGHLIGHT}`)); }

      function clear() {
        marks().forEach((mark) => {
          const parent = mark.parentNode;
          if (!parent) { return; }
          parent.replaceChild(document.createTextNode(mark.textContent), mark);
          parent.normalize();
        });
      }

      window.__museFind = {
        search(query) {
          clear();
          if (!query) { return 0; }
          const count = highlight(query);
          if (count > 0) { window.__museFind.go(0); }
          return count;
        },
        go(index) {
          const all = marks();
          if (!all.length) { return 0; }
          const safe = ((index % all.length) + all.length) % all.length;
          all.forEach((mark, position) => {
            mark.classList.toggle(ACTIVE, position === safe);
          });
          all[safe].scrollIntoView({ block: "center", inline: "nearest" });
          return safe;
        },
        clear,
      };
      return true;
    })();
    """#

    /// A JavaScript string literal built from Swift text, so a query's quotes
    /// and backslashes cannot break out of the script.
    static func javascriptString(_ text: String) -> String {
        var escaped = "\""
        for character in text {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default: escaped.append(character)
            }
        }
        return escaped + "\""
    }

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
                Haptics.selectionChanged()
            } else {
                page?.onBack?()
            }
        }

        /// 从右边缘往左滑页面前进一页，并给出和返回一样的轻微震动反馈。
        @objc func handleForwardEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            let translation = gesture.translation(in: gesture.view)
            guard translation.x < -60 else { return }
            guard let webView = gesture.view as? WKWebView, webView.canGoForward else { return }
            webView.goForward()
            Haptics.selectionChanged()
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
            if message.name == "fileDownload" {
                guard let body = message.body as? [String: Any] else { return }
                let name = (body["name"] as? String) ?? "下载文件"
                if body["error"] as? Bool == true {
                    controls.recordDownloadNotice("下载失败：网页没有给出 \(name)")
                    return
                }
                guard let base64 = body["base64"] as? String,
                      let data = Data(base64Encoded: base64) else {
                    return
                }
                if let saved = MuseDownloadStore.save(data, named: name) {
                    controls.recordDownloadNotice("已下载 \(saved)，已存到“文件”App")
                } else {
                    controls.recordDownloadNotice("下载失败：无法写入文件")
                }
                return
            }
            if message.name == "quotaInfo" {
                guard let text = message.body as? String,
                      let profileID = page?.profileID else {
                    return
                }
                MusePagePool.shared.onQuotaCaptured?(profileID, text)
                return
            }
            guard message.name == "latestMessage",
                  let text = message.body as? String,
                  let profileID = page?.profileID else {
                return
            }
            MusePagePool.shared.onPreviewCaptured?(profileID, text)
            MusePagePool.shared.onLoginRequired?(profileID, false, nil)
        }

        func observeProgress(of webView: WKWebView) {
            progressObservation = webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] webView, _ in
                self?.controls.recordProgress(webView.estimatedProgress)
            }
            urlObservation = webView.observe(\.url, options: [.initial, .new]) { [weak self] webView, _ in
                self?.controls.recordCurrentURL(webView.url)
                self?.recordLoginState(webView.url)
            }
        }

        /// Muse sends the account back to its sign-in page when the login ran out,
        /// so the card can show that it needs signing in again.
        func recordLoginState(_ url: URL?) {
            guard let profileID = page?.profileID, let url else { return }
            let path = url.path.lowercased()
            let isLogin = path.contains("login") || path.contains("signin") || path.contains("sign-in") || path.contains("auth")
            MusePagePool.shared.onLoginRequired?(
                profileID,
                isLogin,
                isLogin ? url.absoluteString : nil
            )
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
            page?.recordProxySuccess()
            // 打开操作要求的用量读取要等页面真的加载完才做，读不到就保留原来的用量。
            page?.pageDidFinishLoading()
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
            // 服务器标了附件的响应也当下载，哪怕是图片或 PDF。
            if let http = navigationResponse.response as? HTTPURLResponse,
               let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
               disposition.lowercased().contains("attachment") {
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
            if nsError.domain == NSURLErrorDomain,
               nsError.code != NSURLErrorNotConnectedToInternet,
               nsError.code != NSURLErrorDataNotAllowed {
                page?.recordProxyFailure()
            }
            page?.pageDidFailLoading()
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
        guard let destination = MuseDownloadStore.destinationURL(named: suggestedFilename) else {
            completionHandler(nil)
            return
        }
        completionHandler(destination)
        DownloadNoticeNames.shared.set(destination.lastPathComponent, for: download)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let name = DownloadNoticeNames.shared.pop(for: download) ?? "文件"
        controls.recordDownloadNotice("已下载 \(name)，已存到“文件”App")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        DownloadNoticeNames.shared.pop(for: download)
        let message: String
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorNotConnectedToInternet {
            message = "下载失败：网络已断开"
        } else {
            message = "下载失败：\(error.localizedDescription)"
        }
        controls.recordDownloadNotice(message)
    }
}

/// Remembers the file name each download was saved under, so the notice shown
/// when it finishes can tell the user what to look for in the Files app.
private final class DownloadNoticeNames {
    static let shared = DownloadNoticeNames()

    private var names = [ObjectIdentifier: String]()

    func set(_ name: String, for download: WKDownload) {
        names[ObjectIdentifier(download)] = name
    }

    func pop(for download: WKDownload) -> String? {
        names.removeValue(forKey: ObjectIdentifier(download))
    }
}

struct MuseAccountView: View {
    let profile: MuseProfile
    /// A saved page to load instead of the account's start page, when reopened
    /// straight from the account's 最近访问 list.
    var initialAddress: String? = nil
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
        // 键盘弹出时不压缩网页高度，网页自己滚动到输入框，不会跳回页面顶部。
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onAppear {
            statusControls = page.controls
            page.onBack = { dismiss() }
            page.lastUsed = Date()
            MusePagePool.shared.markActive(profile.id)
            if let initialAddress {
                page.controls.openAddress(initialAddress)
            }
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
    @State private var isFindingText = false
    @State private var findQuery = ""
    @State private var findMatchCount = 0
    @State private var findMatchIndex = 0
    @FocusState private var isFindFieldFocused: Bool
    @State private var findDebounceTask: Task<Void, Never>?
    @State private var translationText = ""
    @State private var isShowingTranslation = false
    @State private var isPreparingTranslation = false
    @State private var translationAlertMessage: String?
    @AppStorage("muse-accounts:ios:web-translate-offset-x:v1") private var storedTranslateOffsetX = 0.0
    @AppStorage("muse-accounts:ios:web-translate-offset-y:v1") private var storedTranslateOffsetY = 0.0
    @State private var draggingTranslateOffset: CGSize?
    @State private var didDragTranslate = false
    @State private var translateDragResetTask: Task<Void, Never>?

    init(controls: MuseWebViewControls, profile: MuseProfile, onExit: @escaping () -> Void) {
        self.controls = controls
        self.profile = profile
        self.onExit = onExit
        // A page restored from the pool already has its content, so it needs no splash.
        _isSplashVisible = State(initialValue: !controls.hasLoadedContent)
    }

    var body: some View {
        GeometryReader { proxy in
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

            // 翻译在账号自己的起始页也保留；查找和最近访问只在页面离开起始页后出现，
            // 免得盖住网站自己的控件。
            if controls.hasLoadedContent || isAwayFromHome {
                HStack(spacing: 8) {
                    if controls.hasLoadedContent {
                        translatePageButton(in: proxy.size)
                    }
                    if isAwayFromHome {
                        findButton
                        visitedPagesButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 12)
                .padding(.top, 10)
                .zIndex(2)
            }
            if isFindingText {
                findBar
                    .padding(.horizontal, 12)
                    .padding(.top, isAwayFromHome ? 58 : 8)
                    .zIndex(3)
            }
            if let notice = controls.downloadNotice {
                Text(notice)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 96)
                    .transition(.opacity)
                    .zIndex(4)
            }
        }
        .sheet(isPresented: $isShowingVisitedPages) {
            VisitedPagesSheet(profile: profile) { address in
                controls.openAddress(address)
            }
        }
        .appTranslationPresentation(
            isPresented: $isShowingTranslation,
            text: translationText
        )
        .alert(
            "无法翻译",
            isPresented: Binding(
                get: { translationAlertMessage != nil },
                set: { if !$0 { translationAlertMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(translationAlertMessage ?? "")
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

    /// 翻译按钮的默认中心：在右上角；和查找、最近访问并排时在它们左边。
    private func translateButtonBaseCenter(in containerSize: CGSize) -> CGPoint {
        let side: CGFloat = 44
        let trailingCenter = containerSize.width - 12 - side / 2
        let x = isAwayFromHome ? trailingCenter - (side + 8) * 2 : trailingCenter
        return CGPoint(x: x, y: 10 + side / 2)
    }

    /// 把拖动后的位置限制在网页区域内，不让按钮被拖出屏幕。
    private func clampedTranslateOffset(_ offset: CGSize, in containerSize: CGSize) -> CGSize {
        let half: CGFloat = 22
        let base = translateButtonBaseCenter(in: containerSize)
        let minX = min(half, containerSize.width / 2)
        let maxX = max(minX, containerSize.width - half)
        let minY = min(half, containerSize.height / 2)
        let maxY = max(minY, containerSize.height - half)
        let centerX = min(max(base.x + offset.width, minX), maxX)
        let centerY = min(max(base.y + offset.height, minY), maxY)
        return CGSize(width: centerX - base.x, height: centerY - base.y)
    }

    /// 读取当前页面的文字，交给 iOS 自带的翻译面板显示译文。
    /// 按钮默认在右上角，可以按住拖到别处并记住位置，免得挡住网页自己的按钮。
    private func translatePageButton(in containerSize: CGSize) -> some View {
        let shownOffset = draggingTranslateOffset
            ?? clampedTranslateOffset(
                CGSize(width: storedTranslateOffsetX, height: storedTranslateOffsetY),
                in: containerSize
            )
        return Button {
            // 拖动松手时按钮也可能收到一次点按，别把它当成翻译。
            guard !didDragTranslate else { return }
            preparePageTranslation()
        } label: {
            Group {
                if isPreparingTranslation {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("翻译页面", systemImage: "character.bubble")
                        .font(.footnote.weight(.semibold))
                        .labelStyle(.iconOnly)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!controls.hasLoadedContent || isPreparingTranslation)
        .accessibilityLabel(isPreparingTranslation ? "正在读取页面文字" : "翻译当前页面")
        .accessibilityHint("按住可以拖到别处")
        .offset(x: shownOffset.width, y: shownOffset.height)
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    didDragTranslate = true
                    let proposed = CGSize(
                        width: CGFloat(storedTranslateOffsetX) + value.translation.width,
                        height: CGFloat(storedTranslateOffsetY) + value.translation.height
                    )
                    draggingTranslateOffset = clampedTranslateOffset(proposed, in: containerSize)
                }
                .onEnded { value in
                    let proposed = CGSize(
                        width: CGFloat(storedTranslateOffsetX) + value.translation.width,
                        height: CGFloat(storedTranslateOffsetY) + value.translation.height
                    )
                    let final = clampedTranslateOffset(proposed, in: containerSize)
                    storedTranslateOffsetX = Double(final.width)
                    storedTranslateOffsetY = Double(final.height)
                    draggingTranslateOffset = nil
                    translateDragResetTask?.cancel()
                    translateDragResetTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled else { return }
                        didDragTranslate = false
                    }
                }
        )
    }

    private func preparePageTranslation() {
        guard !isPreparingTranslation else { return }
        isPreparingTranslation = true
        Task { @MainActor in
            let text = await controls.readableText()
            isPreparingTranslation = false
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                translationAlertMessage = "当前页面没有可翻译的文字。"
                return
            }
            translationText = trimmed
            isShowingTranslation = true
        }
    }

    /// Opens the find bar for the page being shown.
    private var findButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) {
                isFindingText = true
            }
            isFindFieldFocused = true
        } label: {
            Label("查找文字", systemImage: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .labelStyle(.iconOnly)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("在页面中查找文字")
    }

    /// A compact bar over the page: the query, how many matches it found, and
    /// the way between them.
    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.footnote)
                .foregroundStyle(.secondary)
            TextField("在页面中查找", text: $findQuery)
                .textFieldStyle(.plain)
                .font(.footnote)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($isFindFieldFocused)
                .submitLabel(.search)
                .onSubmit { runFind() }
                .onChange(of: findQuery) { _, _ in
                    runFind()
                }
            if !findQuery.isEmpty {
                Text(findMatchCount == 0 ? "无结果" : "\(findMatchIndex + 1)/\(findMatchCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(findMatchCount == 0 ? .secondary : .primary)
                    .accessibilityLabel(
                        findMatchCount == 0
                            ? "没有找到"
                            : "第 \(findMatchIndex + 1) 个，共 \(findMatchCount) 个"
                    )
                Button {
                    stepFind(-1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.plain)
                .disabled(findMatchCount == 0)
                .accessibilityLabel("上一个匹配")
                Button {
                    stepFind(1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.plain)
                .disabled(findMatchCount == 0)
                .accessibilityLabel("下一个匹配")
            }
            Button("完成") {
                closeFind()
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
    }

    private func runFind() {
        let query = findQuery
        // Debounce typing so a long conversation is not searched for every keystroke.
        findDebounceTask?.cancel()
        findDebounceTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            guard !query.isEmpty else {
                await controls.clearFindHighlights()
                guard findQuery == query else { return }
                findMatchCount = 0
                findMatchIndex = 0
                return
            }
            let count = await controls.find(query)
            // A slower search must not overwrite the result of a newer query.
            guard findQuery == query else { return }
            findMatchCount = count
            findMatchIndex = 0
        }
    }

    private func stepFind(_ step: Int) {
        guard findMatchCount > 0 else { return }
        let next = ((findMatchIndex + step) % findMatchCount + findMatchCount) % findMatchCount
        findMatchIndex = next
        Task {
            await controls.selectFindMatch(next)
        }
    }

    private func closeFind() {
        isFindFieldFocused = false
        withAnimation(.easeOut(duration: 0.2)) {
            isFindingText = false
        }
        findQuery = ""
        findMatchCount = 0
        findMatchIndex = 0
        Task {
            await controls.clearFindHighlights()
        }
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
