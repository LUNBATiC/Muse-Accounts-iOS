import Foundation
import NaturalLanguage
import SwiftUI
import Translation
import UIKit

extension View {
    /// App 里的翻译面板：先用系统自带的端侧翻译，系统翻译用不了时（比如模拟器）
    /// 改用在线翻译，免得只弹出系统那句「Translation is unavailable」。
    func appTranslationPresentation(
        isPresented: Binding<Bool>,
        text: String
    ) -> some View {
        sheet(isPresented: isPresented) {
            AppTranslationSheet(text: text)
        }
    }
}

/// 一次翻译的结果：译文，以及是系统自带的翻译还是在线翻译。
private struct AppTranslationOutcome {
    let text: String
    let fromSystem: Bool
    let truncated: Bool
}

private enum AppTranslationState {
    case loading
    case done(AppTranslationOutcome)
    case failed
}

/// App 里的翻译面板：只显示译文和原文，不改网页、消息原文或账号数据。
private struct AppTranslationSheet: View {
    let text: String

    @Environment(\.dismiss) private var dismiss
    @State private var state: AppTranslationState = .loading
    @State private var attempt = 0
    @State private var copyNotice: String?
    @State private var copyNoticeTask: Task<Void, Never>?
    @State private var isShowingShareSheet = false

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch state {
                    case .loading:
                        loadingCard
                    case .done(let outcome):
                        translatedCard(outcome)
                        originalCard
                    case .failed:
                        failedCard
                        originalCard
                    }
                }
                .padding(16)
            }
            .overlay(alignment: .bottom) {
                if let copyNotice {
                    Text(copyNotice)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .transition(.opacity)
                }
            }
            .navigationTitle("翻译")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if case .done = state {
                        Button {
                            copyTranslation()
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .accessibilityLabel("复制译文")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $isShowingShareSheet) {
                ActivityShareSheet(items: [trimmedText])
            }
            .task(id: attempt) {
                await runTranslation()
            }
            .onDisappear {
                copyNoticeTask?.cancel()
            }
        }
    }

    private var loadingCard: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("正在翻译…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private func translatedCard(_ outcome: AppTranslationOutcome) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("译文")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(outcome.fromSystem ? "系统翻译" : "在线翻译")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(outcome.text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if outcome.truncated {
                Text("文字较长，只翻译了前面约 \(AppTranslationChunking.maxCharacters) 个字。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private var originalCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("原文")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(trimmedText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var failedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("翻译服务暂时用不了", systemImage: "exclamationmark.triangle")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.orange)
            Text("系统翻译和在线翻译这会儿都没连上，请稍后再试，或者把文字交给系统分享面板里的翻译。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                Haptics.buttonTap()
                attempt += 1
            } label: {
                Label("重试", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button {
                Haptics.buttonTap()
                isShowingShareSheet = true
            } label: {
                Label("通过分享面板翻译", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding(14)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    /// 翻译当前文字：先试系统翻译，系统翻译用不了再走在线翻译。
    private func runTranslation() async {
        let source = trimmedText
        guard !source.isEmpty else {
            state = .failed
            return
        }
        state = .loading
        let outcome = await AppTranslationEngine.translate(source)
        guard !Task.isCancelled else { return }
        if let outcome,
           !outcome.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state = .done(outcome)
        } else {
            state = .failed
        }
    }

    private func copyTranslation() {
        guard case .done(let outcome) = state else { return }
        let text = outcome.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        UIPasteboard.general.string = text
        Haptics.buttonTap()
        showNotice("已复制译文")
    }

    private func showNotice(_ message: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            copyNotice = message
        }
        copyNoticeTask?.cancel()
        copyNoticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if copyNotice == message {
                    copyNotice = nil
                }
            }
        }
    }
}

/// 把文字翻成该翻到的语言：系统自带的端侧翻译装好了就先用它，
/// 模拟器里系统翻译用不了，再用在线翻译。
private enum AppTranslationEngine {
    static func translate(_ text: String) async -> AppTranslationOutcome? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let target = AppTranslationTarget.language(for: trimmed)
        if let system = await systemTranslation(trimmed, to: target), !system.isEmpty {
            return AppTranslationOutcome(text: system, fromSystem: true, truncated: false)
        }
        if Task.isCancelled { return nil }
        let truncated = trimmed.count > AppTranslationChunking.maxCharacters
        if let online = try? await BingWebTranslation.translate(
            trimmed,
            to: AppTranslationTarget.bingCode(for: target)
        ),
           !online.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AppTranslationOutcome(text: online, fromSystem: false, truncated: truncated)
        }
        if Task.isCancelled { return nil }
        if let online = try? await GoogleWebTranslation.translate(
            trimmed,
            to: AppTranslationTarget.googleCode(for: target)
        ),
           !online.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AppTranslationOutcome(text: online, fromSystem: false, truncated: truncated)
        }
        return nil
    }

    /// 系统自带的端侧翻译：语言包装好了才用，没装好（比如模拟器）就交给在线翻译。
    private static func systemTranslation(
        _ text: String,
        to target: Locale.Language
    ) async -> String? {
        guard #available(iOS 26.0, *) else { return nil }
        guard let detected = NLLanguageRecognizer.dominantLanguage(for: text) else { return nil }
        let source = Locale.Language(identifier: detected.rawValue)
        let availability = LanguageAvailability()
        guard await availability.status(from: source, to: target) == .installed else { return nil }
        let session = TranslationSession(installedSource: source, target: target)
        do {
            try await session.prepareTranslation()
            let response = try await session.translate(text)
            return response.targetText
        } catch {
            return nil
        }
    }
}

/// 翻译到的语言：不是中文的文字翻成这台手机的首选语言（取不到时用简体中文）；
/// 本来就是首选语言时，中文翻成英文，其他文字翻成中文——所以系统语言是英文、
/// 页面也是英文时照样会翻成中文。
private enum AppTranslationTarget {
    static var preferredIdentifier: String {
        Locale.preferredLanguages.first ?? "zh-Hans"
    }

    static var preferredCode: String {
        let identifier = preferredIdentifier.lowercased()
        if identifier.hasPrefix("zh") { return "zh" }
        return Locale.Language(identifier: preferredIdentifier).languageCode?.identifier
            ?? "zh"
    }

    static func language(for text: String) -> Locale.Language {
        let sourceCode = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        if let sourceCode, sourceCode == preferredCode {
            if preferredCode == "zh" {
                return Locale.Language(identifier: "en")
            }
            return Locale.Language(identifier: "zh-Hans")
        }
        return Locale.Language(identifier: preferredIdentifier)
    }

    static func bingCode(for language: Locale.Language) -> String {
        let code = language.languageCode?.identifier ?? "zh"
        guard code == "zh" else { return code }
        return isTraditionalChinese(language) ? "zh-Hant" : "zh-Hans"
    }

    static func googleCode(for language: Locale.Language) -> String {
        let code = language.languageCode?.identifier ?? "zh"
        guard code == "zh" else { return code }
        return isTraditionalChinese(language) ? "zh-TW" : "zh-CN"
    }

    private static func isTraditionalChinese(_ language: Locale.Language) -> Bool {
        if let script = language.script?.identifier {
            return script.lowercased() == "hant"
        }
        let identifier = Locale.preferredLanguages.first?.lowercased() ?? ""
        guard identifier.hasPrefix("zh") else { return false }
        return identifier.contains("hant") || identifier.contains("tw")
            || identifier.contains("hk") || identifier.contains("mo")
    }
}

/// 把文字切成在线翻译一次收得下的几段，尽量在换行和句末断开。
private enum AppTranslationChunking {
    /// 在线翻译最多翻前面这么多字，太长的话等太久也容易被限流。
    static let maxCharacters = 4000

    private static let sentenceEndings: [Character] = [
        "。", "！", "？", ".", "!", "?", ";", "；"
    ]

    static func chunks(
        of text: String,
        limit: Int,
        totalLimit: Int = AppTranslationChunking.maxCharacters
    ) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let capped = String(trimmed.prefix(totalLimit))
        var chunks: [String] = []
        var current = ""
        for paragraph in capped.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(paragraph)
            if line.count > limit {
                if !current.isEmpty {
                    chunks.append(current)
                    current = ""
                }
                chunks.append(contentsOf: splitLongLine(line, limit: limit))
                continue
            }
            if !current.isEmpty, current.count + line.count + 1 > limit {
                chunks.append(current)
                current = ""
            }
            if current.isEmpty {
                current = line
            } else {
                current += "\n" + line
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            chunks.append(current)
        }
        return chunks.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// 单行太长时先在句末断开，还是太长再按字数硬切。
    private static func splitLongLine(_ line: String, limit: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        for character in line {
            current.append(character)
            if sentenceEndings.contains(character), current.count >= limit / 2 {
                pieces.append(current)
                current = ""
            } else if current.count >= limit {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            pieces.append(current)
        }
        return pieces
    }
}

private enum AppTranslationError: Error {
    case unavailable
}

/// 短超时地取一次翻译接口的文字，连不上就尽早换下一个翻译服务。
private enum AppTranslationHTTP {
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    static func data(for request: URLRequest, timeout: TimeInterval = 20) async throws -> Data {
        var request = request
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            throw AppTranslationError.unavailable
        }
        return data
    }
}

/// 必应网页翻译：先从翻译页拿到当前会话的 IG 和防滥用参数，再按段送文字翻译。
private enum BingWebTranslation {
    private static let chunkLimit = 900
    private static let maxConcurrent = 3

    private struct Session: Sendable {
        let ig: String
        let key: String
        let token: String
    }

    static func translate(_ text: String, to language: String) async throws -> String {
        let chunks = AppTranslationChunking.chunks(of: text, limit: chunkLimit)
        guard !chunks.isEmpty else { return "" }
        var lastError: Error = AppTranslationError.unavailable
        for attempt in 0..<2 {
            if Task.isCancelled { throw CancellationError() }
            do {
                let session = try await fetchSession()
                let results = try await translateAll(chunks, to: language, session: session)
                return results.joined(separator: "\n")
            } catch {
                lastError = error
                if Task.isCancelled { throw CancellationError() }
            }
        }
        throw lastError
    }

    private static func fetchSession() async throws -> Session {
        var request = URLRequest(url: URL(string: "https://www.bing.com/translator")!)
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        let data = try await AppTranslationHTTP.data(for: request)
        let html = String(decoding: data, as: UTF8.self)
        guard let ig = AppTranslationHTML.firstGroup(
            #"IG:"([A-Fa-f0-9]+)""#,
            in: html
        ),
        let abuse = AppTranslationHTML.groups(
            #"params_AbusePreventionHelper\s*=\s*\[(\d+),"([^"]+)""#,
            in: html
        ),
        abuse.count >= 2 else {
            throw AppTranslationError.unavailable
        }
        return Session(ig: ig, key: abuse[0], token: abuse[1])
    }

    private static func translateAll(
        _ chunks: [String],
        to language: String,
        session: Session
    ) async throws -> [String] {
        var results = [String?](repeating: nil, count: chunks.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var next = 0
            while next < min(maxConcurrent, chunks.count) {
                let index = next
                let chunk = chunks[index]
                group.addTask {
                    (index, try await translateChunk(chunk, to: language, session: session))
                }
                next += 1
            }
            while let (index, text) = try await group.next() {
                results[index] = text
                if next < chunks.count {
                    let index = next
                    let chunk = chunks[index]
                    group.addTask {
                        (index, try await translateChunk(chunk, to: language, session: session))
                    }
                    next += 1
                }
            }
        }
        return results.compactMap { $0 }
    }

    private static func translateChunk(
        _ chunk: String,
        to language: String,
        session: Session
    ) async throws -> String {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.bing.com"
        components.path = "/ttranslatev3"
        components.queryItems = [
            URLQueryItem(name: "isVertical", value: "1"),
            URLQueryItem(name: "IG", value: session.ig),
            URLQueryItem(name: "IID", value: "translator.5028"),
            URLQueryItem(name: "key", value: session.key),
            URLQueryItem(name: "token", value: session.token)
        ]
        guard let url = components.url else { throw AppTranslationError.unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let form = [
            "fromLang=auto-detect",
            "text=" + AppTranslationForm.encode(chunk),
            "to=" + AppTranslationForm.encode(language)
        ].joined(separator: "&")
        request.httpBody = Data(form.utf8)
        let data = try await AppTranslationHTTP.data(for: request)
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let translations = items.first?["translations"] as? [[String: Any]],
              let text = translations.first?["text"] as? String else {
            throw AppTranslationError.unavailable
        }
        return text
    }
}

/// 表单里的文字按 x-www-form-urlencoded 编码。
private enum AppTranslationForm {
    private static let allowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=?+")
        return set
    }()

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

/// 谷歌在线翻译：按段把文字交给 translate_a/single，再把每段译文拼回去。
private enum GoogleWebTranslation {
    private static let chunkLimit = 500

    static func translate(_ text: String, to language: String) async throws -> String {
        let chunks = AppTranslationChunking.chunks(of: text, limit: chunkLimit)
        guard !chunks.isEmpty else { return "" }
        var pieces: [String] = []
        for chunk in chunks {
            if Task.isCancelled { throw CancellationError() }
            pieces.append(try await translateChunk(chunk, to: language))
        }
        return pieces.joined(separator: "\n")
    }

    private static func translateChunk(_ chunk: String, to language: String) async throws -> String {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "translate.googleapis.com"
        components.path = "/translate_a/single"
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: language),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "dj", value: "1"),
            URLQueryItem(name: "q", value: chunk)
        ]
        guard let url = components.url else { throw AppTranslationError.unavailable }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await AppTranslationHTTP.data(for: request)
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let sentences = object["sentences"] as? [[String: Any]] {
            let text = sentences.compactMap { $0["trans"] as? String }.joined()
            if !text.isEmpty { return text }
        }
        // 旧格式：[[[译文, 原文, ...], ...], ...]
        if let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
           let segments = array.first as? [Any] {
            let text = segments.compactMap { segment -> String? in
                guard let parts = segment as? [Any],
                      let first = parts.first as? String else { return nil }
                return first
            }.joined()
            if !text.isEmpty { return text }
        }
        throw AppTranslationError.unavailable
    }
}

/// 从翻译页的文字里取括号组：IG、防滥用参数都在页面脚本里。
private enum AppTranslationHTML {
    static func firstGroup(_ pattern: String, in text: String) -> String? {
        groups(pattern, in: text)?.first
    }

    static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var values: [String] = []
        for index in 1..<match.numberOfRanges {
            if let groupRange = Range(match.range(at: index), in: text) {
                values.append(String(text[groupRange]))
            }
        }
        return values.isEmpty ? nil : values
    }
}
