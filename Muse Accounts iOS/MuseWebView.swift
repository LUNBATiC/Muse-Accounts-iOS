import SwiftUI
import WebKit

/// Owns one account page's navigation and loading state, so the surrounding
/// controls, progress bar and error handling can all be native SwiftUI.
final class MuseWebViewControls: ObservableObject {
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var loadError: String?
    @Published private(set) var hasLoadedContent = false

    private weak var webView: WKWebView?

    /// Failures that arrive while the page is being torn down or reloaded on purpose
    /// are the OS cancelling a load, not something the user should see.
    fileprivate var isSuppressingFailures = false

    func attach(_ webView: WKWebView) {
        self.webView = webView
        publishNavigationState(from: webView)
    }

    func goBack() {
        webView?.goBack()
        refreshNavigationState()
    }

    func goForward() {
        webView?.goForward()
        refreshNavigationState()
    }

    func reload() {
        guard let webView else { return }
        loadError = nil
        if let url = webView.url {
            webView.load(URLRequest(url: url))
        } else {
            webView.load(URLRequest(url: MuseWebView.homeURL))
        }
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
        refreshNavigationState()
    }

    func recordFailure(_ message: String) {
        guard !isSuppressingFailures else { return }
        progress = 0
        loadError = message
        refreshNavigationState()
    }

    private func refreshNavigationState() {
        guard let webView else { return }
        publishNavigationState(from: webView)
    }

    private func publishNavigationState(from webView: WKWebView) {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }
}

struct MuseWebView: UIViewRepresentable {
    let profileID: UUID
    let controls: MuseWebViewControls
    let onDismantle: () -> Void
    let onLatestMessageChanged: (String) -> Void

    static let homeURL = URL(string: "https://muse.ai/")!

    func makeCoordinator() -> Coordinator {
        Coordinator(
            controls: controls,
            onDismantle: onDismantle,
            onLatestMessageChanged: onLatestMessageChanged
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.preferredContentMode =
            UIDevice.current.userInterfaceIdiom == .pad ? .desktop : .mobile

        let userContentController = WKUserContentController()
        userContentController.add(context.coordinator, name: "latestMessage")
        userContentController.addUserScript(
            WKUserScript(
                source: Self.chromeCleanupScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        userContentController.addUserScript(
            WKUserScript(
                source: Self.latestMessageObserverScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController = userContentController

        if #available(iOS 17.0, *) {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profileID)
        } else {
            configuration.websiteDataStore = .nonPersistent()
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.underPageBackgroundColor = .black
        webView.scrollView.isOpaque = false
        webView.scrollView.backgroundColor = .black
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(
            context.coordinator,
            action: #selector(Coordinator.handleRefresh(_:)),
            for: .valueChanged
        )
        webView.scrollView.refreshControl = refreshControl

        context.coordinator.observeProgress(of: webView)
        controls.attach(webView)
        webView.load(URLRequest(url: Self.homeURL, cachePolicy: .useProtocolCachePolicy))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.controls.isSuppressingFailures = true
        webView.stopLoading()
        coordinator.stopObservingProgress()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "latestMessage")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        DispatchQueue.main.async {
            coordinator.onDismantle()
        }
    }

    /// Trimmed to what a single-account in-app browser never needs: the site's
    /// own "get the app" banners would otherwise cover page content.
    private static let chromeCleanupScript = #"""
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

    private static let latestMessageObserverScript = #"""
    (() => {
      const handler = window.webkit?.messageHandlers?.latestMessage;
      if (!handler) return;

      const messageSelectors = [
        "[data-message-author-role]",
        "[data-message-id]",
        "[data-message-content]",
        '[data-testid*="conversation-turn" i]',
        '[data-testid*="message-content" i]',
        '[class*="chat-message" i]',
        '[class*="message-bubble" i]'
      ];
      const contentSelector = [
        "[data-message-content]",
        '[class*="message-content" i]',
        '[class*="markdown" i]',
        '[class*="prose" i]',
        '[class*="bubble-content" i]'
      ].join(",");
      const chromeSelector = [
        "button", "input", "textarea", "select", "svg", "nav", "footer",
        '[role="button"]', '[role="textbox"]', '[aria-hidden="true"]',
        '[contenteditable="true"]',
        '[class*="timestamp" i]', '[class*="avatar" i]',
        '[class*="toolbar" i]', '[class*="action" i]',
        '[class*="reaction" i]', '[class*="sidebar" i]', '[class*="header" i]'
      ].join(",");

      let lastSentText = "";
      let debounceTimer = null;
      let contentObserver = null;
      let observedRoot = null;

      function isVisible(element) {
        const rect = element.getBoundingClientRect();
        if (rect.width <= 0 || rect.height <= 0) return false;
        const style = window.getComputedStyle(element);
        return style.display !== "none" && style.visibility !== "hidden" && style.opacity !== "0";
      }

      // Collects readable text while walking past buttons, labels and other UI chrome.
      function collectText(element) {
        if (!element) return "";
        const parts = [];
        const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT, {
          acceptNode(node) {
            const parent = node.parentElement;
            if (!parent || parent.closest(chromeSelector) || !isVisible(parent)) {
              return NodeFilter.FILTER_REJECT;
            }
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        while (walker.nextNode()) {
          const value = walker.currentNode.nodeValue;
          if (value && value.trim()) parts.push(value.trim());
        }
        return parts.join(" ").replace(/\s+/g, " ").trim();
      }

      function findMessages() {
        const candidates = new Set();
        for (const selector of messageSelectors) {
          for (const element of document.querySelectorAll(selector)) {
            if (element instanceof HTMLElement && isVisible(element)) candidates.add(element);
          }
        }
        if (candidates.size === 0) return [];

        // A message is often wrapped by several matching nodes; keep the outermost one.
        const outermost = Array.from(candidates).filter(element => {
          let parent = element.parentElement;
          while (parent) {
            if (candidates.has(parent)) return false;
            parent = parent.parentElement;
          }
          return true;
        });

        return outermost
          .map(element => {
            const content = element.querySelector(contentSelector) || element;
            return { element, text: collectText(content) || collectText(element) };
          })
          .filter(candidate => candidate.text.length > 1 && candidate.text.length <= 12000)
          .sort((first, second) =>
            first.element.compareDocumentPosition(second.element) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1
          );
      }

      function observeContent(root) {
        if (!root || observedRoot === root) return;
        if (contentObserver) contentObserver.disconnect();
        observedRoot = root;
        contentObserver = new MutationObserver(scheduleUpdate);
        contentObserver.observe(root, { childList: true, subtree: true, characterData: true });
      }

      function reportLatestMessage() {
        const messages = findMessages();
        if (messages.length === 0) return;

        const latest = messages[messages.length - 1];
        observeContent(latest.element.parentElement);

        const text = latest.text.slice(0, 2000);
        if (!text || text === lastSentText) return;
        lastSentText = text;
        handler.postMessage(text);
      }

      function scheduleUpdate() {
        if (debounceTimer) clearTimeout(debounceTimer);
        debounceTimer = setTimeout(reportLatestMessage, 400);
      }

      // Structure changes are rare, so they are watched document-wide. Text changes are
      // watched only inside the message list, which keeps typing from rescanning the page.
      const structureObserver = new MutationObserver(scheduleUpdate);
      structureObserver.observe(document.body, { childList: true, subtree: true });
      scheduleUpdate();
    })();
    """#

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
        let controls: MuseWebViewControls
        let onDismantle: () -> Void
        let onLatestMessageChanged: (String) -> Void
        private var progressObservation: NSKeyValueObservation?

        init(
            controls: MuseWebViewControls,
            onDismantle: @escaping () -> Void,
            onLatestMessageChanged: @escaping (String) -> Void
        ) {
            self.controls = controls
            self.onDismantle = onDismantle
            self.onLatestMessageChanged = onLatestMessageChanged
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == "latestMessage",
                  let text = message.body as? String else {
                return
            }
            onLatestMessageChanged(text)
        }

        func observeProgress(of webView: WKWebView) {
            progressObservation = webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] webView, _ in
                self?.controls.recordProgress(webView.estimatedProgress)
            }
        }

        func stopObservingProgress() {
            progressObservation = nil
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
                webView.load(URLRequest(url: MuseWebView.homeURL))
            }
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

struct MuseAccountView: View {
    let profile: MuseProfile
    let onLatestMessageChanged: (String) -> Void
    var onSessionViewClosed: () -> Void = {}

    @StateObject private var controls = MuseWebViewControls()

    var body: some View {
        ZStack(alignment: .top) {
            MuseWebView(
                profileID: profile.id,
                controls: controls,
                onDismantle: onSessionViewClosed,
                onLatestMessageChanged: onLatestMessageChanged
            )

            if controls.loadError == nil, controls.progress > 0, controls.progress < 1 {
                ProgressView(value: controls.progress)
                    .progressViewStyle(.linear)
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
            }

            if let message = controls.loadError {
                if controls.hasLoadedContent {
                    failureBanner(message)
                } else {
                    failurePanel(message)
                }
            }
        }
        .background(.black)
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    controls.goBack()
                } label: {
                    glassToolbarIcon("chevron.left")
                }
                .disabled(!controls.canGoBack)
                .accessibilityLabel("网页后退")

                Button {
                    controls.goForward()
                } label: {
                    glassToolbarIcon("chevron.right")
                }
                .disabled(!controls.canGoForward)
                .accessibilityLabel("网页前进")

                Button {
                    controls.reload()
                } label: {
                    glassToolbarIcon("arrow.clockwise")
                }
                .accessibilityLabel("刷新页面")
            }
        }
    }

    private func glassToolbarIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .frame(width: 34, height: 30)
            .modifier(GlassToolbarButtonModifier())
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
