import SwiftUI
import WebKit

struct MuseWebView: UIViewRepresentable {
    let profileID: UUID
    let onDismantle: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismantle: onDismantle)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        if #available(iOS 17.0, *) {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profileID)
        } else {
            configuration.websiteDataStore = .nonPersistent()
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        if let url = URL(string: "https://muse.ai/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        DispatchQueue.main.async {
            coordinator.onDismantle()
        }
    }

    final class Coordinator: NSObject, WKUIDelegate {
        let onDismantle: () -> Void

        init(onDismantle: @escaping () -> Void) {
            self.onDismantle = onDismantle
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
    }
}

struct MuseAccountView: View {
    let profile: MuseProfile
    var onSessionViewClosed: () -> Void = {}

    var body: some View {
        MuseWebView(profileID: profile.id, onDismantle: onSessionViewClosed)
            .navigationTitle(profile.name)
            .navigationBarTitleDisplayMode(.inline)
    }
}
