import SwiftUI
import WebKit

struct MuseWebView: UIViewRepresentable {
    let profileID: UUID

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all

        if #available(iOS 17.0, *) {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profileID)
        } else {
            configuration.websiteDataStore = .nonPersistent()
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        if let url = URL(string: "https://muse.ai/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

struct MuseAccountView: View {
    let profile: MuseProfile

    var body: some View {
        MuseWebView(profileID: profile.id)
            .navigationTitle(profile.name)
            .navigationBarTitleDisplayMode(.inline)
    }
}
