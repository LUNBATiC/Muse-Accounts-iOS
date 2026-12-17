import SwiftUI
import UIKit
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
    var onBack: (() -> Void)? = nil

    static let homeURL = URL(string: "https://muse.ai/")!

    func makeCoordinator() -> Coordinator {
        Coordinator(
            controls: controls,
            onDismantle: onDismantle,
            onLatestMessageChanged: onLatestMessageChanged,
            onBack: onBack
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
                source: MuseMessageObserver.script,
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
        let pageBackground = UIColor(red: 0.055, green: 0.055, blue: 0.06, alpha: 1)
        webView.isOpaque = false
        webView.backgroundColor = pageBackground
        webView.underPageBackgroundColor = pageBackground
        webView.scrollView.isOpaque = false
        webView.scrollView.backgroundColor = pageBackground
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

        let edgePan = UIScreenEdgePanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleBackEdgePan(_:))
        )
        edgePan.edges = .left
        webView.addGestureRecognizer(edgePan)
        webView.scrollView.panGestureRecognizer.require(toFail: edgePan)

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

      const chromeSelector = [
        "script", "style", "noscript", "template",
        "button", "input", "textarea", "select", "svg", "nav", "footer", "aside",
        '[role="button"]', '[role="textbox"]', '[role="navigation"]',
        '[role="banner"]', '[role="complementary"]', '[role="menu"]',
        '[aria-hidden="true"]', '[contenteditable="true"]', '[contenteditable=""]',
        '[class*="timestamp" i]', '[class*="avatar" i]', '[class*="toolbar" i]',
        '[class*="action" i]', '[class*="reaction" i]', '[class*="sidebar" i]',
        '[class*="placeholder" i]', '[class*="typing" i]', '[class*="thinking" i]',
        '[class*="disclaimer" i]', '[class*="loading" i]', '[class*="skeleton" i]'
      ].join(",");

      const messageSelector = [
        "[data-message-author-role]",
        "[data-message-id]",
        "[data-message-content]",
        '[data-testid*="conversation-turn" i]',
        '[data-testid*="message" i]',
        '[class*="chat-message" i]',
        '[class*="message-bubble" i]',
        '[class*="message-content" i]',
        '[class*="message-row" i]',
        '[class*="message" i]',
        '[role="article"]'
      ].join(",");

      const wrapperClassPattern = /(list|container|wrapper|layout|panel|input|composer|editor|form|banner|empty|skeleton|loading|scroll|sidebar|toolbar|header|footer|messages\b)/i;

      let lastSentText = "";
      let debounceTimer = null;

      function isVisible(element) {
        if (!element || !element.isConnected) return false;
        if (element.checkVisibility && !element.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) {
          return false;
        }
        const rect = element.getBoundingClientRect();
        if (rect.width <= 0 || rect.height <= 0) return false;
        const style = window.getComputedStyle(element);
        return style.display !== "none" && style.visibility !== "hidden" && style.opacity !== "0";
      }

      // Collects readable text while walking past buttons, labels and other UI chrome.
      function collectText(element, limit = 4000) {
        if (!element) return "";
        const parts = [];
        let total = 0;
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
          if (!value || !value.trim()) continue;
          const trimmed = value.trim();
          parts.push(trimmed);
          total += trimmed.length + 1;
          if (total >= limit) break;
        }
        return parts.join(" ").replace(/\s+/g, " ").trim();
      }

      function mainRoot() {
        let best = null;
        const selectors = [
          "main", '[role="main"]', '[role="log"]',
          '[class*="conversation" i]', '[class*="chat" i]'
        ];
        for (const selector of selectors) {
          for (const element of document.querySelectorAll(selector)) {
            if (!(element instanceof HTMLElement) || !isVisible(element)) continue;
            if (element.closest("nav, aside")) continue;
            const rect = element.getBoundingClientRect();
            const area = rect.width * rect.height;
            if (!best || area > best.area) best = { element, area };
          }
        }
        return best ? best.element : document.body;
      }

      function composerTop(root) {
        const composer = root.querySelector(
          'textarea, input[type="text"], [contenteditable="true"], [contenteditable=""], [role="textbox"]'
        );
        if (!composer || !isVisible(composer)) return Infinity;
        return composer.getBoundingClientRect().top;
      }

      function looksLikeWrapper(element) {
        const className = typeof element.className === "string" ? element.className : "";
        return wrapperClassPattern.test(className);
      }

      function documentOrder(first, second) {
        return first.element.compareDocumentPosition(second.element) & Node.DOCUMENT_POSITION_FOLLOWING
          ? -1
          : 1;
      }

      function isNoise(text) {
        const trimmed = text.trim();
        if (!trimmed || trimmed === "..." || trimmed === "…" || /^[.。·•\s]+$/.test(trimmed)) return true;
        if (/^\d{1,2}:\d{2}(\s?(AM|PM))?$/i.test(trimmed)) return true;
        if (/^\d{1,2}[月\/.-]\d{1,2}[日\/.-]?(\s*\d{1,2}:\d{2})?$/.test(trimmed)) return true;
        if (/^(今天|昨天|前天)\s*\d{1,2}:\d{2}$/.test(trimmed)) return true;
        return false;
      }

      // Messages the site marks up with recognizable message attributes or class names.
      function messageCandidates(root) {
        const matches = new Set();
        for (const selector of messageSelector.split(",")) {
          for (const element of root.querySelectorAll(selector)) {
            if (!(element instanceof HTMLElement) || !isVisible(element)) continue;
            if (element.closest(chromeSelector) || element.closest("nav, aside, header, footer")) continue;
            if (looksLikeWrapper(element)) continue;
            if (element.querySelector("input, textarea, [contenteditable]")) continue;
            matches.add(element);
          }
        }

        // Deepest matches only: a bubble wrapping its own content node is not a separate message.
        const all = Array.from(matches);
        return all
          .filter(element => !all.some(other => other !== element && element.contains(other)))
          .map(element => ({ element, text: collectText(element) }))
          .filter(candidate => candidate.text.length > 1)
          .sort(documentOrder);
      }

      // Last resort for sites whose class names are generated: the lowest visible
      // block of text above the composer, which is the newest message or its last paragraph.
      function fallbackCandidates(root) {
        const limit = composerTop(root);
        const blocks = new Set();
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
          acceptNode(node) {
            if (!node.nodeValue || !node.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
            const parent = node.parentElement;
            if (!parent || parent.closest(chromeSelector) || !isVisible(parent)) {
              return NodeFilter.FILTER_REJECT;
            }
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        while (walker.nextNode()) {
          let block = walker.currentNode.parentElement;
          while (block && block !== root) {
            const display = window.getComputedStyle(block).display;
            if (!display.startsWith("inline") && display !== "contents") break;
            block = block.parentElement;
          }
          if (!block || block === root || block === document.body) continue;
          if (block.closest(chromeSelector)) continue;
          const rect = block.getBoundingClientRect();
          if (rect.height <= 0 || rect.bottom > limit + 2) continue;
          blocks.add(block);
        }

        return Array.from(blocks)
          .map(element => ({ element, text: collectText(element) }))
          .filter(candidate => candidate.text.length > 1)
          .sort(documentOrder);
      }

      function latestMessageCandidate(root) {
        const limit = composerTop(root);
        const combined = messageCandidates(root).concat(fallbackCandidates(root));
        const seenText = new Set();
        const positioned = [];

        for (const candidate of combined) {
          if (isNoise(candidate.text)) continue;
          const rect = candidate.element.getBoundingClientRect();
          if (rect.height <= 0 || rect.bottom > limit + 2) continue;
          if (seenText.has(candidate.text)) continue;
          seenText.add(candidate.text);
          positioned.push({ text: candidate.text, bottom: rect.bottom });
        }

        positioned.sort((first, second) => first.bottom - second.bottom);
        return positioned.length > 0 ? positioned[positioned.length - 1].text : "";
      }

      function reportLatestMessage() {
        const root = mainRoot();
        const latest = latestMessageCandidate(root);
        if (!latest) return;

        const text = latest.slice(0, 2000);
        if (!text || text === lastSentText) return;
        lastSentText = text;
        handler.postMessage(text);
      }

      function scheduleUpdate() {
        if (debounceTimer) clearTimeout(debounceTimer);
        debounceTimer = setTimeout(reportLatestMessage, 300);
      }

      // Structure and streaming text both change messages, so the page is watched
      // in one place and rescans are coalesced.
      const observer = new MutationObserver(scheduleUpdate);
      observer.observe(document.body, { childList: true, subtree: true, characterData: true });
      window.addEventListener("popstate", scheduleUpdate);
      window.setInterval(reportLatestMessage, 2000);
      scheduleUpdate();
    })();
    """#

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
        let controls: MuseWebViewControls
        let onDismantle: () -> Void
        let onLatestMessageChanged: (String) -> Void
        let onBack: (() -> Void)?
        private var progressObservation: NSKeyValueObservation?

        init(
            controls: MuseWebViewControls,
            onDismantle: @escaping () -> Void,
            onLatestMessageChanged: @escaping (String) -> Void,
            onBack: (() -> Void)?
        ) {
            self.controls = controls
            self.onDismantle = onDismantle
            self.onLatestMessageChanged = onLatestMessageChanged
            self.onBack = onBack
        }

        @objc func handleBackEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            let translation = gesture.translation(in: gesture.view)
            if translation.x > 60 {
                onBack?()
            }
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

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controls = MuseWebViewControls()

    /// The window's top safe area is applied as padding instead of a system inset,
    /// so the page background still fills behind the status bar while Muse's own
    /// header stays clear of the Dynamic Island.
    private var topSafeAreaInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?.safeAreaInsets.top ?? 0
    }

    var body: some View {
        ZStack(alignment: .top) {
            MuseWebView(
                profileID: profile.id,
                controls: controls,
                onDismantle: onSessionViewClosed,
                onLatestMessageChanged: onLatestMessageChanged,
                onBack: { dismiss() }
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
        .padding(.top, topSafeAreaInset)
        .background(Color(red: 0.055, green: 0.055, blue: 0.06).ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(.hidden, for: .navigationBar)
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
