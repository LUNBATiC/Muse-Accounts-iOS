import UIKit
import UniformTypeIdentifiers

/// Safari 分享扩展：只把网页的标题和链接写进 App Group 的分享容器，
/// 不读取账号、Cookie 或登录状态。回到 App 后再选择保存到笔记或发给某个群聊。
final class ShareViewController: UIViewController {
    private static let appGroupID = "group.com.organizationName.Muse-Accounts-iOS.shared"
    private static let queueFileName = "shared-pages.json"
    private static let maxPending = 10

    private struct SharedInput {
        let title: String
        let url: String

        var isEmpty: Bool {
            title.isEmpty && url.isEmpty
        }
    }

    private let barTitleLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let sendButton = UIButton(type: .system)
    private let pageTitleLabel = UILabel()
    private let linkLabel = UILabel()
    private let hintLabel = UILabel()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var sharedInput: SharedInput?
    private var isSending = false

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        Task { await loadSharedContent() }
    }

    // MARK: - 界面

    private func buildInterface() {
        view.backgroundColor = .systemBackground

        barTitleLabel.text = "发送到 Muse 账号"
        barTitleLabel.font = .preferredFont(forTextStyle: .headline)
        barTitleLabel.textAlignment = .center
        barTitleLabel.numberOfLines = 1
        barTitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        barTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        cancelButton.titleLabel?.adjustsFontForContentSizeCategory = true
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)

        sendButton.setTitle("发送到 App", for: .normal)
        sendButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        sendButton.titleLabel?.adjustsFontForContentSizeCategory = true
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        sendButton.isEnabled = false

        let topBar = UIStackView(arrangedSubviews: [cancelButton, barTitleLabel, sendButton])
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 8

        let card = UIView()
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 16

        let globe = UIImageView(image: UIImage(systemName: "globe"))
        globe.tintColor = .secondaryLabel
        globe.contentMode = .scaleAspectFit
        globe.translatesAutoresizingMaskIntoConstraints = false
        globe.widthAnchor.constraint(equalToConstant: 22).isActive = true
        globe.heightAnchor.constraint(equalToConstant: 22).isActive = true
        globe.setContentHuggingPriority(.required, for: .horizontal)

        pageTitleLabel.font = .preferredFont(forTextStyle: .title3)
        pageTitleLabel.textColor = .label
        pageTitleLabel.numberOfLines = 3
        pageTitleLabel.text = "正在读取分享的网页…"

        let header = UIStackView(arrangedSubviews: [globe, pageTitleLabel])
        header.axis = .horizontal
        header.alignment = .top
        header.spacing = 8

        linkLabel.font = .preferredFont(forTextStyle: .footnote)
        linkLabel.textColor = .secondaryLabel
        linkLabel.numberOfLines = 3
        linkLabel.isHidden = true

        hintLabel.font = .preferredFont(forTextStyle: .footnote)
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0
        hintLabel.text = "回到 App 后选择保存到笔记或发给某个群聊。"

        let cardStack = UIStackView(arrangedSubviews: [header, linkLabel, hintLabel])
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = 8
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.isHidden = true

        spinner.startAnimating()

        let stack = UIStackView(arrangedSubviews: [topBar, card, spinner, statusLabel])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 16
        stack.setCustomSpacing(12, after: topBar)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])
    }

    // MARK: - 读取分享的内容

    private func loadSharedContent() async {
        var titleCandidates: [String] = []
        var textCandidates: [String] = []
        var urlCandidates: [String] = []

        let inputItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        for item in inputItems {
            if let value = item.attributedTitle?.string {
                Self.appendCandidate(value, to: &titleCandidates)
            }
            if let value = item.attributedContentText?.string {
                Self.appendCandidate(value, to: &textCandidates)
                if Self.normalizedHTTPURL(value) != nil {
                    Self.appendCandidate(value, to: &urlCandidates)
                } else {
                    Self.appendCandidate(value, to: &titleCandidates)
                }
            }
            for attachment in item.attachments ?? [] {
                if attachment.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let raw = await loadItem(from: attachment, typeIdentifier: UTType.url.identifier),
                       let text = Self.stringValue(from: raw) {
                        Self.appendCandidate(text, to: &urlCandidates)
                    }
                }
                if attachment.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let raw = await loadItem(from: attachment, typeIdentifier: UTType.plainText.identifier),
                       let text = Self.stringValue(from: raw) {
                        Self.appendCandidate(text, to: &textCandidates)
                    }
                } else if attachment.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
                    if let raw = await loadItem(from: attachment, typeIdentifier: UTType.text.identifier),
                       let text = Self.stringValue(from: raw) {
                        Self.appendCandidate(text, to: &textCandidates)
                    }
                }
            }
        }

        var link = ""
        for candidate in urlCandidates {
            if let normalized = Self.normalizedHTTPURL(candidate) {
                link = normalized
                break
            }
            if let found = Self.firstHTTPURL(in: candidate) {
                link = found
                break
            }
        }
        if link.isEmpty {
            for candidate in textCandidates {
                if let found = Self.firstHTTPURL(in: candidate) {
                    link = found
                    break
                }
            }
        }

        var title = ""
        if link.isEmpty {
            // 只分享了文字：整段文字当作标题传过去，回到 App 里再按第一行显示。
            if let full = (titleCandidates + textCandidates)
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }) {
                title = String(full.prefix(4000))
            }
        } else {
            for candidate in titleCandidates {
                if let line = Self.firstTitleLine(in: candidate, excluding: link) {
                    title = line
                    break
                }
            }
            if title.isEmpty {
                for candidate in textCandidates {
                    if let line = Self.firstTitleLine(in: candidate, excluding: link) {
                        title = line
                        break
                    }
                }
            }
            if title.isEmpty, let host = URL(string: link)?.host, !host.isEmpty {
                title = host
            }
            if title.isEmpty {
                title = "网页分享"
            }
        }

        let input = SharedInput(title: title, url: link)
        sharedInput = input
        spinner.stopAnimating()

        if input.isEmpty {
            pageTitleLabel.text = "没有可分享的内容"
            linkLabel.isHidden = true
            sendButton.isEnabled = false
            statusLabel.isHidden = false
            statusLabel.text = "Safari 这次没有给出网页链接或文字。"
            return
        }

        pageTitleLabel.text = title
        linkLabel.text = link
        linkLabel.isHidden = link.isEmpty
        hintLabel.text = link.isEmpty
            ? "只分享文字；回到 App 后选择保存到笔记或发给某个群聊。"
            : "回到 App 后选择保存到笔记或发给某个群聊。"
        sendButton.isEnabled = true
    }

    private func loadItem(from provider: NSItemProvider, typeIdentifier: String) async -> NSSecureCoding? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }

    // MARK: - 按钮

    @objc private func cancelTapped() {
        extensionContext?.cancelRequest(
            withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        )
    }

    @objc private func sendTapped() {
        guard !isSending, let input = sharedInput, !input.isEmpty else { return }
        isSending = true
        sendButton.isEnabled = false
        if Self.savePending(input) {
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        } else {
            isSending = false
            sendButton.isEnabled = true
            statusLabel.isHidden = false
            statusLabel.text = "无法保存分享的内容，请再试一次。"
        }
    }

    // MARK: - App Group 分享容器

    private static var queueURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(queueFileName)
    }

    private static func savePending(_ input: SharedInput) -> Bool {
        guard let url = queueURL else { return false }
        var items: [[String: Any]] = []
        if let data = try? Data(contentsOf: url),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            items = array
        }
        items.append([
            "id": UUID().uuidString,
            "title": input.title,
            "url": input.url,
            "sharedAt": Date().timeIntervalSince1970
        ])
        if items.count > maxPending {
            items = Array(items.suffix(maxPending))
        }
        guard let data = try? JSONSerialization.data(withJSONObject: items) else { return false }
        do {
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    // MARK: - 解析链接与标题

    private static func appendCandidate(_ raw: String, to list: inout [String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        list.append(trimmed)
    }

    private static func stringValue(from value: NSSecureCoding?) -> String? {
        guard let value else { return nil }
        if let url = value as? URL { return url.absoluteString }
        if let url = value as? NSURL { return url.absoluteString }
        if let text = value as? String { return text }
        if let text = value as? NSString { return text as String }
        if let attributed = value as? NSAttributedString { return attributed.string }
        if let data = value as? Data { return String(data: data, encoding: .utf8) }
        return nil
    }

    private static func normalizedHTTPURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return String(trimmed.prefix(4000))
        }
        if lower.hasPrefix("www.") {
            return "https://" + String(trimmed.prefix(4000))
        }
        return nil
    }

    private static func firstHTTPURL(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = normalizedHTTPURL(trimmed) { return direct }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: trimmed, options: [], range: range) {
                if let url = match.url, let normalized = normalizedHTTPURL(url.absoluteString) {
                    return normalized
                }
            }
        }
        for token in trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }) {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)）】]\"'>，。；：！？"))
            if let normalized = normalizedHTTPURL(String(cleaned)) {
                return normalized
            }
        }
        return nil
    }

    private static func firstTitleLine(in raw: String, excluding link: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for rawLine in trimmed.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if !link.isEmpty, line == link { continue }
            if normalizedHTTPURL(line) != nil { continue }
            return String(line.prefix(160))
        }
        return nil
    }
}
