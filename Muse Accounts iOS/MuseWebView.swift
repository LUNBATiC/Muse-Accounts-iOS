import SwiftUI
import WebKit

struct MuseWebView: UIViewRepresentable {
    let profileID: UUID
    let onDismantle: () -> Void
    let onLatestMessageChanged: (String) -> Void
    @Binding var loadProgress: Double
    @Binding var loadError: String?
    @Binding var reloadToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDismantle: onDismantle,
            onLatestMessageChanged: onLatestMessageChanged,
            onProgressChanged: { loadProgress = $0 },
            onErrorChanged: { loadError = $0 },
            reloadToken: reloadToken
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile

        let userContentController = WKUserContentController()
        userContentController.add(context.coordinator, name: "latestMessage")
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
        context.coordinator.observeProgress(of: webView)
        if let request = museRequest() {
            webView.load(request)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lastReloadToken != reloadToken else { return }
        context.coordinator.lastReloadToken = reloadToken

        if webView.url == nil, let request = museRequest() {
            webView.load(request)
        } else {
            webView.reload()
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        coordinator.stopObservingProgress()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "latestMessage")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        DispatchQueue.main.async {
            coordinator.onDismantle()
        }
    }

    private static let latestMessageObserverScript = #"""
    (() => {
      const handler = window.webkit?.messageHandlers?.latestMessage;
      if (!handler) return;

      const selectors = [
        "[data-message-author-role]",
        "[data-message-id]",
        "[data-message-content]",
        '[data-testid*="conversation-turn" i]',
        '[data-testid*="message-content" i]',
        '[class*="chat-message" i]',
        '[class*="message-content" i]',
        '[class*="message" i]'
      ];
      let lastSentText = "";
      let debounceTimer;

      function isVisible(element) {
        const rect = element.getBoundingClientRect();
        const style = window.getComputedStyle(element);
        return rect.width > 0 && rect.height > 0 && style.display !== "none" && style.visibility !== "hidden";
      }

      function textContent(element) {
        if (element.matches("input, textarea, [contenteditable='true'], [role='textbox']")) return "";
        return (element.innerText || element.textContent || "").replace(/\s+/g, " ").trim();
      }

      function findLatestMessage() {
        for (const selector of selectors) {
          const candidates = Array.from(document.querySelectorAll(selector))
            .filter(element => element instanceof HTMLElement && isVisible(element))
            .filter(element => {
              const text = textContent(element);
              return text.length > 1 && text.length <= 12000;
            });
          if (candidates.length === 0) continue;

          const leafCandidates = candidates.filter(element => !element.querySelector(selector));
          const latest = leafCandidates[leafCandidates.length - 1] || candidates[candidates.length - 1];
          const text = textContent(latest);
          if (text) return text.slice(0, 2000);
        }
        return "";
      }

      function reportLatestMessage() {
        const text = findLatestMessage();
        if (!text || text === lastSentText) return;
        lastSentText = text;
        handler.postMessage(text);
      }

      function scheduleUpdate() {
        clearTimeout(debounceTimer);
        debounceTimer = setTimeout(reportLatestMessage, 350);
      }

      const observer = new MutationObserver(scheduleUpdate);
      observer.observe(document.documentElement, { childList: true, subtree: true, characterData: true });
      scheduleUpdate();
    })();
    """#

    private func museRequest() -> URLRequest? {
        guard let url = URL(string: "https://muse.ai/") else { return nil }
        var request = URLRequest(url: url)
        request.networkServiceType = .responsiveData
        return request
    }

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
        let onDismantle: () -> Void
        let onLatestMessageChanged: (String) -> Void
        let onProgressChanged: (Double) -> Void
        let onErrorChanged: (String?) -> Void
        var lastReloadToken: Int
        private var progressObservation: NSKeyValueObservation?

        init(
            onDismantle: @escaping () -> Void,
            onLatestMessageChanged: @escaping (String) -> Void,
            onProgressChanged: @escaping (Double) -> Void,
            onErrorChanged: @escaping (String?) -> Void,
            reloadToken: Int
        ) {
            self.onDismantle = onDismantle
            self.onLatestMessageChanged = onLatestMessageChanged
            self.onProgressChanged = onProgressChanged
            self.onErrorChanged = onErrorChanged
            self.lastReloadToken = reloadToken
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
                self?.onProgressChanged(webView.estimatedProgress)
            }
        }

        func stopObservingProgress() {
            progressObservation = nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onErrorChanged(nil)
            onProgressChanged(max(webView.estimatedProgress, 0.03))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onErrorChanged(nil)
            onProgressChanged(1)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            handleNavigationFailure(error)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            handleNavigationFailure(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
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

        private func handleNavigationFailure(_ error: Error) {
            let nsError = error as NSError
            guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else {
                return
            }
            onProgressChanged(0)
            onErrorChanged(error.localizedDescription)
        }
    }
}

struct MuseAccountView: View {
    let profile: MuseProfile
    let onLatestMessageChanged: (String) -> Void
    var onSessionViewClosed: () -> Void = {}
    @State private var loadProgress = 0.0
    @State private var loadError: String?
    @State private var reloadToken = 0

    var body: some View {
        ZStack(alignment: .top) {
            MuseWebView(
                profileID: profile.id,
                onDismantle: onSessionViewClosed,
                onLatestMessageChanged: onLatestMessageChanged,
                loadProgress: $loadProgress,
                loadError: $loadError,
                reloadToken: $reloadToken
            )

            if loadError == nil, loadProgress > 0, loadProgress < 1 {
                ProgressView(value: loadProgress)
                    .progressViewStyle(.linear)
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
            }

            if loadError != nil {
                VStack(spacing: 10) {
                    Label("网页连接暂时失败", systemImage: "wifi.exclamationmark")
                        .font(.headline)
                    Text("请检查网络后重试。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("重试") {
                        loadError = nil
                        loadProgress = 0
                        reloadToken += 1
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.top, 24)
            }
        }
        .background(.black)
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
