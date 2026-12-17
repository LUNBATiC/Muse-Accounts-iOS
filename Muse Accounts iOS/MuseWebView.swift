import SwiftUI
import WebKit

struct MuseWebView: UIViewRepresentable {
    let profileID: UUID
    let onDismantle: () -> Void
    @Binding var loadProgress: Double
    @Binding var loadError: String?
    @Binding var reloadToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDismantle: onDismantle,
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
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        DispatchQueue.main.async {
            coordinator.onDismantle()
        }
    }

    private func museRequest() -> URLRequest? {
        guard let url = URL(string: "https://muse.ai/") else { return nil }
        var request = URLRequest(url: url)
        request.networkServiceType = .responsiveData
        return request
    }

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        let onDismantle: () -> Void
        let onProgressChanged: (Double) -> Void
        let onErrorChanged: (String?) -> Void
        var lastReloadToken: Int
        private var progressObservation: NSKeyValueObservation?

        init(
            onDismantle: @escaping () -> Void,
            onProgressChanged: @escaping (Double) -> Void,
            onErrorChanged: @escaping (String?) -> Void,
            reloadToken: Int
        ) {
            self.onDismantle = onDismantle
            self.onProgressChanged = onProgressChanged
            self.onErrorChanged = onErrorChanged
            self.lastReloadToken = reloadToken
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
    var onSessionViewClosed: () -> Void = {}
    @State private var loadProgress = 0.0
    @State private var loadError: String?
    @State private var reloadToken = 0

    var body: some View {
        ZStack(alignment: .top) {
            MuseWebView(
                profileID: profile.id,
                onDismantle: onSessionViewClosed,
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
