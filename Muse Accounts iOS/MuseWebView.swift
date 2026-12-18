import SwiftUI
import UIKit
import WebKit

/// Owns one account page's navigation and loading state, so the surrounding
/// controls, progress bar and error handling can all be native SwiftUI.
final class MuseWebViewControls: ObservableObject {
    @Published private(set) var progress: Double = 0
    @Published private(set) var loadError: String?
    @Published private(set) var hasLoadedContent = false

    private weak var webView: WKWebView?

    /// Failures that arrive while the page is being torn down or reloaded on purpose
    /// are the OS cancelling a load, not something the user should see.
    fileprivate var isSuppressingFailures = false

    func attach(_ webView: WKWebView) {
        self.webView = webView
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
    }

    func recordFailure(_ message: String) {
        guard !isSuppressingFailures else { return }
        progress = 0
        loadError = message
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
    let onLatestMessageChanged: (String) -> Void
    var onSessionViewClosed: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @StateObject private var controls = MuseWebViewControls()
    @State private var isSplashVisible = true

    var body: some View {
        ZStack(alignment: .top) {
            // Fills the status bar and Dynamic Island area with the page's own colour,
            // so the only thing that moves down is Muse's interface.
            Color(red: 0.055, green: 0.055, blue: 0.06)
                .ignoresSafeArea()

            MuseWebView(
                profileID: profile.id,
                controls: controls,
                onDismantle: onSessionViewClosed,
                onLatestMessageChanged: onLatestMessageChanged,
                onBack: { dismiss() }
            )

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

            if let message = controls.loadError {
                if controls.hasLoadedContent {
                    failureBanner(message)
                        .zIndex(2)
                } else {
                    failurePanel(message)
                        .zIndex(3)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: controls.hasLoadedContent) { _, hasLoaded in
            guard hasLoaded else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                isSplashVisible = false
            }
        }
        .task {
            // A page that reports success before the splash was ever laid out would
            // otherwise leave it on screen, so give it a short, fixed minimum life.
            try? await Task.sleep(for: .milliseconds(320))
            guard controls.hasLoadedContent else { return }
            withAnimation(.easeOut(duration: 0.28)) {
                isSplashVisible = false
            }
        }
        .onAppear {
            Haptics.accountOpened()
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
