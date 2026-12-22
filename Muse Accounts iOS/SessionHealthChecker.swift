import SwiftUI
import WebKit

/// One account's sign-in check: whether its saved session still lands on the site rather
/// than on a sign-in page.
struct SessionCheckOutcome: Identifiable, Equatable {
    var id: UUID { profileID }
    let profileID: UUID
    let name: String
    let needsReLogin: Bool
    /// 停在的登录页地址；正常或无法检查时为 nil。
    let loginPageAddress: String?
    let detail: String
}

/// Loads each account's start page in a throwaway web view that shares that account's own
/// storage, and reads where the page ended up. Nothing about the account is changed here;
/// the caller decides whether to mark it as needing a fresh sign-in.
@MainActor
final class SessionHealthChecker: NSObject {
    static let shared = SessionHealthChecker()

    /// How long one account may take before it counts as unknown.
    private let perAccountTimeout: TimeInterval = 20

    private var activeWebView: WKWebView?
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var activeProxyNodeID: UUID?

    /// Same rule the live page uses, so the badge and the check agree.
    static func looksLikeSignIn(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        let host = (url.host ?? "").lowercased()
        if path.contains("login") || path.contains("signin") || path.contains("sign-in") || path.contains("auth") {
            return true
        }
        if host.hasPrefix("login.") || host.hasPrefix("signin.") || host.hasPrefix("auth.") || host.hasPrefix("accounts.") {
            return true
        }
        return false
    }

    func check(_ profile: MuseProfile) async -> SessionCheckOutcome {
        guard #available(iOS 17.0, *), let url = URL(string: profile.siteAddress) else {
            return SessionCheckOutcome(
                profileID: profile.id,
                name: profile.name,
                needsReLogin: profile.needsReLogin,
                loginPageAddress: profile.loginPageAddress,
                detail: "无法检查"
            )
        }

        let resolution = ProfileProxySupport.resolve(for: profile.id)
        if case .unavailable(let message) = resolution {
            return SessionCheckOutcome(
                profileID: profile.id,
                name: profile.name,
                needsReLogin: profile.needsReLogin,
                loginPageAddress: profile.loginPageAddress,
                detail: "代理池不可用：\(message)"
            )
        }

        let configuration = WKWebViewConfiguration()
        let dataStore = WKWebsiteDataStore(forIdentifier: profile.id)
        switch resolution {
        case .direct:
            dataStore.proxyConfigurations = []
            activeProxyNodeID = nil
        case .proxy(let proxy, let nodeID):
            dataStore.proxyConfigurations = [proxy]
            activeProxyNodeID = nodeID
        case .unavailable:
            dataStore.proxyConfigurations = []
            activeProxyNodeID = nil
        }
        configuration.websiteDataStore = dataStore
        // 这个账号设置过的时区、语言与浏览器标识，在检查登录状态打开的页面上同样生效。
        let identity = profile.webIdentity
        if let identityScript = identity.injectionScript {
            let userContentController = WKUserContentController()
            userContentController.addUserScript(
                WKUserScript(
                    source: identityScript,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false
                )
            )
            configuration.userContentController = userContentController
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        if !identity.userAgent.isEmpty {
            webView.customUserAgent = identity.userAgent
        }
        webView.navigationDelegate = self
        activeWebView = webView

        await load(url, in: webView)

        let finalURL = webView.url ?? url
        let needsReLogin = Self.looksLikeSignIn(finalURL)
        webView.stopLoading()
        webView.navigationDelegate = nil
        activeWebView = nil
        finishContinuation = nil
        activeProxyNodeID = nil
        return SessionCheckOutcome(
            profileID: profile.id,
            name: profile.name,
            needsReLogin: needsReLogin,
            loginPageAddress: needsReLogin ? finalURL.absoluteString : nil,
            detail: needsReLogin ? "停在登录页" : "正常"
        )
    }

    /// Loads the page and returns when it settles, on failure, or after the timeout.
    private func load(_ url: URL, in webView: WKWebView) async {
        await withCheckedContinuation { continuation in
            finishContinuation = continuation
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(perAccountTimeout))
                self.finish()
            }
        }
    }

    private func finish() {
        guard let continuation = finishContinuation else { return }
        finishContinuation = nil
        continuation.resume()
    }
}

extension SessionHealthChecker: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ProfileProxySupport.recordSuccess(for: activeProxyNodeID)
        finish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        ProfileProxySupport.recordFailure(for: activeProxyNodeID)
        finish()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        ProfileProxySupport.recordFailure(for: activeProxyNodeID)
        finish()
    }
}

/// Runs the check over every account in turn and offers to mark the ones that need a new
/// sign-in. It never clears a session by itself.
struct SessionCheckView: View {
    @Environment(\.dismiss) private var dismiss

    let profiles: [MuseProfile]
    let onFinish: ([SessionCheckOutcome]) -> Void

    @State private var outcomes: [SessionCheckOutcome] = []
    @State private var currentIndex = 0
    @State private var isRunning = false
    @State private var isDone = false

    private var needingReLogin: [SessionCheckOutcome] {
        outcomes.filter(\.needsReLogin)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if isRunning {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("正在检查 \(currentIndex) / \(profiles.count)")
                                .font(.subheadline.weight(.semibold))
                            ProgressView(value: Double(currentIndex), total: Double(max(profiles.count, 1)))
                        }
                        .padding(.vertical, 4)
                    } else if isDone {
                        Text("检查完成：\(profiles.count - needingReLogin.count) 个正常，\(needingReLogin.count) 个需要重新登录。")
                            .font(.subheadline)
                    } else {
                        Text("会依次打开每个账号的起始页，看看是否停在登录页；不会清除任何会话。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if !outcomes.isEmpty {
                    Section("结果") {
                        ForEach(outcomes) { outcome in
                            HStack(spacing: 8) {
                                Image(systemName: outcome.needsReLogin
                                    ? "person.crop.circle.badge.exclamationmark"
                                    : "checkmark.circle")
                                    .foregroundStyle(outcome.needsReLogin ? .orange : .green)
                                Text(outcome.name)
                                    .lineLimit(1)
                                Spacer()
                                Text(outcome.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("检查登录状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isRunning ? "停止" : "取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onFinish(outcomes)
                        dismiss()
                    }
                    .disabled(isRunning || outcomes.isEmpty)
                }
            }
            .task {
                guard !isRunning, outcomes.isEmpty else { return }
                await run()
            }
        }
    }

    private func run() async {
        isRunning = true
        for (index, profile) in profiles.enumerated() {
            currentIndex = index + 1
            let outcome = await SessionHealthChecker.shared.check(profile)
            outcomes.append(outcome)
        }
        isRunning = false
        isDone = true
        onFinish(outcomes)
    }
}
