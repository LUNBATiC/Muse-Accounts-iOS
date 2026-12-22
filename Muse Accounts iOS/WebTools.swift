import Foundation
import UIKit
import WebKit

/// 一次网页操作会话：数着用了几步，也能被急停。
///
/// 只操作 App 里的账号页面（`MusePagePool` 里的 WKWebView），不碰账号密码、
/// Cookie 或登录数据，也不打开外部浏览器。
@MainActor
final class WebOperator: ObservableObject {
    static let shared = WebOperator()
    static let stepLimitKey = "muse-accounts:ios:web-step-limit:v1"
    static let stepOptions = [4, 8, 12, 20]
    static let defaultStepLimit = 8

    @Published private(set) var stepsUsed = 0
    @Published private(set) var stopRequested = false
    /// 当前正在做的那一步（读页面、点击、输入…），给界面显示用。
    @Published private(set) var activeStep: String?

    /// 每次问话／每位外部 AI 成员一个步数会话，并行时互不重置。
    private var counters: [UUID: Int] = [:]
    private var currentSession: UUID?

    private init() {}

    var isStopped: Bool { stopRequested }

    var stepLimit: Int {
        let stored = UserDefaults.standard.integer(forKey: Self.stepLimitKey)
        return Self.stepOptions.contains(stored) ? stored : Self.defaultStepLimit
    }

    func setStepLimit(_ value: Int) {
        let resolved = Self.stepOptions.min(by: { abs($0 - value) < abs($1 - value) })
            ?? Self.defaultStepLimit
        UserDefaults.standard.set(resolved, forKey: Self.stepLimitKey)
        objectWillChange.send()
    }

    /// 每轮开始前清掉上一次的步数和急停，返回这一轮的步数会话。
    @discardableResult
    func beginSession() -> UUID {
        if counters.count > 32 { counters.removeAll() }
        stopRequested = false
        activeStep = nil
        let id = UUID()
        counters[id] = 0
        currentSession = id
        stepsUsed = 0
        return id
    }

    /// 急停：不再开始新的网页操作，正在等待或加载的也尽快收手。
    func stop() {
        stopRequested = true
        activeStep = nil
    }

    /// 一次网页操作开始前占一步；可以继续时返回 nil，否则返回写回给模型的说明。
    func consumeStep(session: UUID?) -> String? {
        if stopRequested { return "网页操作已急停" }
        let limit = stepLimit
        guard let key = session ?? currentSession else {
            guard stepsUsed < limit else {
                return "已达到网页操作步数上限（\(limit) 步），本轮不再操作网页"
            }
            stepsUsed += 1
            return nil
        }
        let used = counters[key] ?? 0
        guard used < limit else {
            return "已达到网页操作步数上限（\(limit) 步），本轮不再操作网页"
        }
        counters[key] = used + 1
        if key == currentSession { stepsUsed = used + 1 }
        return nil
    }

    // MARK: 执行

    func readPage(account: String, maxChars: Int = 4000) async -> String {
        let target = targetPage(account)
        guard let page = target.page else { return target.notice ?? "没有可操作的账号页面。" }
        activeStep = "读取页面"
        defer { if activeStep == "读取页面" { activeStep = nil } }
        await waitUntilLoaded(page.webView, timeout: 6)
        let limit = max(500, min(maxChars, 6000))
        guard let raw = await call(
            Self.readScript,
            args: ["maxChars": limit, "maxElements": 80],
            in: page
        ), let object = Self.jsonObject(raw) else {
            return "没能读到「\(profileName(page))」页面的内容。"
        }
        let title = (object["title"] as? String) ?? ""
        let url = (object["url"] as? String) ?? page.webView.url?.absoluteString ?? ""
        let text = (object["text"] as? String) ?? ""
        let scrollY = (object["scrollY"] as? Int) ?? 0
        let pageHeight = (object["pageHeight"] as? Int) ?? 0
        let elements = (object["elements"] as? [[String: Any]]) ?? []

        var lines: [String] = []
        lines.append("账号：\(profileName(page))")
        lines.append("页面：\(title.isEmpty ? "（没有标题）" : title)（\(url)）")
        lines.append("滚动位置：\(scrollY) / \(pageHeight)")
        lines.append("")
        lines.append("可见文字：")
        lines.append(text.isEmpty ? "（页面上没有可见文字）" : String(text.prefix(limit)))
        lines.append("")
        if elements.isEmpty {
            lines.append("可点或可输入的元素：没有找到。")
        } else {
            lines.append("可点或可输入的元素（点击、输入时用 ref）：")
            for element in elements {
                let ref = (element["ref"] as? String) ?? ""
                let kind = (element["kind"] as? String) ?? "元素"
                let label = (element["label"] as? String) ?? ""
                let focused = (element["focused"] as? Bool) == true ? "，当前焦点" : ""
                lines.append("[\(ref)] \(kind)「\(label)」\(focused)")
            }
        }
        return Self.clipped(lines.joined(separator: "\n"))
    }

    func click(account: String, ref: String, target: String) async -> String {
        let wantedRef = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantedText = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wantedRef.isEmpty || !wantedText.isEmpty else {
            return "请提供 ref（先读一次页面拿到的编号）或 target（要点击的按钮或链接文字）。"
        }
        let targetPage = self.targetPage(account)
        guard let page = targetPage.page else { return targetPage.notice ?? "没有可操作的账号页面。" }
        activeStep = "点击「\(wantedText.isEmpty ? wantedRef : wantedText)」"
        defer { activeStep = nil }
        await waitUntilLoaded(page.webView, timeout: 6)
        guard let raw = await call(
            Self.clickScript,
            args: ["ref": wantedRef, "target": wantedText],
            in: page
        ), let object = Self.jsonObject(raw) else {
            return "没能点击「\(profileName(page))」页面上的元素。"
        }
        let message = (object["message"] as? String) ?? ""
        guard (object["ok"] as? Bool) == true else { return message }
        // 点击后给页面一点时间开始跳转或更新。
        try? await Task.sleep(for: .milliseconds(350))
        if page.webView.isLoading {
            await waitUntilLoaded(page.webView, timeout: 8)
        }
        let title = page.webView.title ?? ""
        let url = page.webView.url?.absoluteString ?? ""
        return message + "（\(title.isEmpty ? "页面" : title) · \(url)）"
    }

    func typeText(account: String, ref: String, field: String, text: String) async -> String {
        guard !text.isEmpty else { return "请提供要输入的文字。" }
        let targetPage = self.targetPage(account)
        guard let page = targetPage.page else { return targetPage.notice ?? "没有可操作的账号页面。" }
        activeStep = "输入文字"
        defer { activeStep = nil }
        await waitUntilLoaded(page.webView, timeout: 6)
        guard let raw = await call(
            Self.typeScript,
            args: [
                "ref": ref.trimmingCharacters(in: .whitespacesAndNewlines),
                "field": field.trimmingCharacters(in: .whitespacesAndNewlines),
                "text": text
            ],
            in: page
        ), let object = Self.jsonObject(raw) else {
            return "没能在「\(profileName(page))」页面上输入。"
        }
        let message = (object["message"] as? String) ?? ""
        guard (object["ok"] as? Bool) == true else { return message }
        return message + "（没有按回车或提交，需要的话再点击发送按钮）"
    }

    func scroll(account: String, direction: String, pages: Int, ref: String) async -> String {
        let targetPage = self.targetPage(account)
        guard let page = targetPage.page else { return targetPage.notice ?? "没有可操作的账号页面。" }
        activeStep = "滚动页面"
        defer { activeStep = nil }
        await waitUntilLoaded(page.webView, timeout: 6)
        guard let raw = await call(
            Self.scrollScript,
            args: [
                "direction": direction.trimmingCharacters(in: .whitespacesAndNewlines),
                "pages": pages,
                "ref": ref.trimmingCharacters(in: .whitespacesAndNewlines)
            ],
            in: page
        ), let object = Self.jsonObject(raw) else {
            return "没能在「\(profileName(page))」页面上滚动。"
        }
        let message = (object["message"] as? String) ?? ""
        guard (object["ok"] as? Bool) == true else { return message }
        let y = (object["scrollY"] as? Int) ?? 0
        let height = (object["pageHeight"] as? Int) ?? 0
        return message + "（位置 \(y) / \(height)）"
    }

    func history(account: String, forward: Bool) async -> String {
        let targetPage = self.targetPage(account)
        guard let page = targetPage.page else { return targetPage.notice ?? "没有可操作的账号页面。" }
        let webView = page.webView
        let name = profileName(page)
        activeStep = forward ? "前进一页" : "返回上一页"
        defer { activeStep = nil }
        if forward {
            guard webView.canGoForward else {
                return "「\(name)」的账号页面已经是最前面，不能再前进。"
            }
            webView.goForward()
        } else {
            guard webView.canGoBack else {
                return "「\(name)」的账号页面没有上一页可返回。"
            }
            webView.goBack()
        }
        await waitUntilLoaded(webView, timeout: 10)
        let title = webView.title ?? ""
        let url = webView.url?.absoluteString ?? ""
        return "已\(forward ? "前进" : "返回")到：\(title.isEmpty ? "页面" : title)（\(url)）"
    }

    func open(account: String, address: String) async -> String {
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else {
            return "地址需要是完整的 http:// 或 https:// 网址，例如 https://muse.ai/。"
        }
        let targetPage = self.targetPage(account)
        guard let page = targetPage.page else { return targetPage.notice ?? "没有可操作的账号页面。" }
        let name = profileName(page)
        activeStep = "打开地址"
        defer { activeStep = nil }
        page.webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy))
        await waitUntilLoaded(page.webView, timeout: 15)
        let title = page.webView.title ?? ""
        let current = page.webView.url?.absoluteString ?? raw
        return "已在「\(name)」的账号页面打开：\(title.isEmpty ? "页面" : title)（\(current)）"
    }

    func screenshot(account: String) async -> String {
        let targetPage = self.targetPage(account)
        guard let page = targetPage.page else { return targetPage.notice ?? "没有可操作的账号页面。" }
        activeStep = "截图"
        defer { activeStep = nil }
        await waitUntilLoaded(page.webView, timeout: 4)
        guard let image = await snapshot(page.webView), let png = image.pngData() else {
            return "没能截到「\(profileName(page))」的页面。"
        }
        let folder = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MuseAccounts", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let filename = "网页截图-\(formatter.string(from: Date())).png"
            try png.write(to: folder.appendingPathComponent(filename), options: .atomic)
            let width = Int(image.size.width * image.scale)
            let height = Int(image.size.height * image.scale)
            return "已截图并保存到「文件」App 的 MuseAccounts/\(filename)（\(width)×\(height) 像素）。"
        } catch {
            return "截图存不进「文件」：\(error.localizedDescription)"
        }
    }

    // MARK: 找页面

    private func targetPage(_ account: String) -> (page: MusePage?, notice: String?) {
        let query = account.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            guard let page = MusePagePool.shared.latestPage else {
                return (nil, "App 里还没有打开的账号页面，请先打开一个账号，或在参数里写 account。")
            }
            return (page, nil)
        }
        let profiles = ProfileStore.readSavedProfiles()
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let match = profiles.first(where: { $0.name == query })
            ?? profiles.first(where: { $0.id.uuidString.caseInsensitiveCompare(query) == .orderedSame })
            ?? profiles
                .filter { $0.name.range(of: query, options: options) != nil }
                .sorted { $0.name.count < $1.name.count }
                .first
        guard let match else {
            return (nil, "没有找到账号「\(query)」。")
        }
        // 页面池里没有时，按这个账号自己的网站开一页，仍然是 App 里的账号页面。
        return (MusePagePool.shared.page(for: match), nil)
    }

    private func profileName(_ page: MusePage) -> String {
        ProfileStore.readSavedProfiles().first(where: { $0.id == page.profileID })?.name
            ?? "账号"
    }

    private func waitUntilLoaded(_ webView: WKWebView, timeout: TimeInterval) async {
        try? await Task.sleep(for: .milliseconds(180))
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled || stopRequested { return }
            if !webView.isLoading { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    private func snapshot(_ webView: WKWebView) async -> UIImage? {
        await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    private func call(_ script: String, args: [String: Any], in page: MusePage) async -> String? {
        do {
            let raw = try await page.webView.callAsyncJavaScript(
                script,
                arguments: ["args": args],
                contentWorld: .page
            )
            return raw as? String
        } catch {
            return nil
        }
    }

    private static func jsonObject(_ raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func clipped(_ text: String) -> String {
        guard text.count > 6000 else { return text }
        return String(text.prefix(6000)) + "\n…（后面太长，已截断）"
    }

    // MARK: 页面里的脚本

    private static let readScript = #"""
    const { maxChars, maxElements } = args;

    function visible(el) {
      if (!el || !(el instanceof HTMLElement)) return false;
      const r = el.getBoundingClientRect();
      const s = window.getComputedStyle(el);
      return r.width > 1 && r.height > 1 && s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0';
    }
    function cleanText(el) {
      if (!el) return "";
      return (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
    }

    try {
      document.querySelectorAll('[data-maam-web-ref]').forEach(function (node) {
        node.removeAttribute('data-maam-web-ref');
      });
    } catch (_) {}

    let pageText = "";
    try {
      pageText = (document.body && (document.body.innerText || document.body.textContent)) || "";
    } catch (_) {}
    pageText = pageText.replace(/\n{3,}/g, "\n\n").trim().slice(0, maxChars);

    const selector = 'a[href], button, [role="button"], [role="link"], input[type="submit"], input[type="button"], input[type="reset"], summary, select, input:not([type]), input[type="text"], input[type="search"], input[type="email"], input[type="password"], input[type="url"], input[type="tel"], input[type="number"], textarea, [contenteditable="true"], [contenteditable=""], [onclick], [tabindex]:not([tabindex="-1"])';

    const elements = [];
    const seen = new Set();
    let index = 0;
    for (const el of Array.from(document.querySelectorAll(selector))) {
      if (elements.length >= maxElements) break;
      if (seen.has(el)) continue;
      if (!visible(el)) continue;
      if (el.disabled || el.getAttribute('aria-hidden') === 'true') continue;
      seen.add(el);
      const tag = (el.tagName || '').toLowerCase();
      const isField = tag === 'input' || tag === 'textarea' || tag === 'select' || el.isContentEditable;
      const buttonInput = tag === 'input' && ['submit', 'button', 'reset'].indexOf((el.type || '').toLowerCase()) >= 0;
      const writeable = isField && !buttonInput;
      let label = "";
      if (writeable) {
        label = el.getAttribute('placeholder') || el.getAttribute('aria-label') || el.getAttribute('name') || '';
        if (!label && el.labels && el.labels.length) label = cleanText(el.labels[0]);
      } else if (buttonInput) {
        label = el.value || el.getAttribute('aria-label') || el.getAttribute('title') || '';
      } else {
        label = cleanText(el) || el.getAttribute('aria-label') || el.getAttribute('title') || el.getAttribute('alt') || '';
      }
      label = String(label).replace(/\s+/g, ' ').trim().slice(0, 80);
      if (!label) continue;
      index += 1;
      const ref = 'w' + index;
      try { el.setAttribute('data-maam-web-ref', ref); } catch (_) {}
      let kind = '可点元素';
      if (writeable) kind = '输入框';
      else if (tag === 'a') kind = '链接';
      else if (tag === 'button' || buttonInput) kind = '按钮';
      else if (tag === 'select') kind = '下拉框';
      else if (el.getAttribute('role') === 'link') kind = '链接';
      elements.push({
        ref: ref,
        kind: kind,
        label: label,
        focused: document.activeElement === el
      });
    }

    let scroller = (function () {
      const nodes = Array.from(document.querySelectorAll('div, main, section, article, [role="main"], [role="log"], ul, ol')).filter(function (el) {
        if (!(el instanceof HTMLElement)) return false;
        const s = window.getComputedStyle(el);
        if (s.overflowY !== 'auto' && s.overflowY !== 'scroll') return false;
        return el.scrollHeight > el.clientHeight + 8 && el.clientHeight > 120;
      });
      if (nodes.length) {
        nodes.sort(function (a, b) { return b.clientHeight - a.clientHeight; });
        return nodes[0];
      }
      return document.scrollingElement || document.documentElement;
    })();

    return JSON.stringify({
      title: document.title || '',
      url: location.href || '',
      text: pageText,
      elements: elements,
      scrollY: Math.round((scroller && scroller.scrollTop) || window.scrollY || 0),
      pageHeight: Math.round((scroller && scroller.scrollHeight) || (document.documentElement && document.documentElement.scrollHeight) || 0)
    });
    """#

    private static let clickScript = #"""
    const { ref, target } = args;

    function visible(el) {
      if (!el || !(el instanceof HTMLElement)) return false;
      const r = el.getBoundingClientRect();
      const s = window.getComputedStyle(el);
      return r.width > 1 && r.height > 1 && s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0';
    }
    function cleanText(el) {
      if (!el) return "";
      return (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
    }
    function byRef(value) {
      if (!value) return null;
      try {
        const clean = String(value).replace(/[^a-zA-Z0-9_-]/g, '');
        if (!clean) return null;
        return document.querySelector('[data-maam-web-ref="' + clean + '"]');
      } catch (_) { return null; }
    }

    let el = byRef(ref);
    if (!el && target) {
      const wanted = String(target).replace(/\s+/g, ' ').trim().toLowerCase();
      if (wanted) {
        const selector = 'a[href], button, [role="button"], [role="link"], input[type="submit"], input[type="button"], summary, [onclick], [tabindex]:not([tabindex="-1"])';
        const candidates = Array.from(document.querySelectorAll(selector)).filter(function (node) {
          return visible(node) && !node.disabled;
        });
        el = candidates.find(function (node) { return cleanText(node).toLowerCase() === wanted; })
          || candidates.find(function (node) { return cleanText(node).toLowerCase().indexOf(wanted) >= 0; })
          || candidates.find(function (node) {
            const value = (node.getAttribute('aria-label') || node.getAttribute('title') || node.value || '').toLowerCase();
            return value.indexOf(wanted) >= 0;
          })
          || null;
      }
    }

    if (!el) {
      return JSON.stringify({ ok: false, message: '没有找到要点击的元素，先读一次页面拿新的 ref。' });
    }
    const label = (cleanText(el) || el.getAttribute('aria-label') || el.getAttribute('title') || el.value || el.tagName || '').trim().slice(0, 80);
    try { el.scrollIntoView({ block: 'center', inline: 'nearest' }); } catch (_) {}
    try { el.focus({ preventScroll: true }); } catch (_) {}
    try { el.click(); } catch (_) {}
    return JSON.stringify({ ok: true, message: '已点击「' + label + '」' });
    """#

    private static let typeScript = #"""
    const { ref, field, text } = args;

    function visible(el) {
      if (!el || !(el instanceof HTMLElement)) return false;
      const r = el.getBoundingClientRect();
      const s = window.getComputedStyle(el);
      return r.width > 1 && r.height > 1 && s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0';
    }
    function cleanText(el) {
      if (!el) return "";
      return (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
    }
    function byRef(value) {
      if (!value) return null;
      try {
        const clean = String(value).replace(/[^a-zA-Z0-9_-]/g, '');
        if (!clean) return null;
        return document.querySelector('[data-maam-web-ref="' + clean + '"]');
      } catch (_) { return null; }
    }

    const selector = 'input:not([type="hidden"]):not([type="submit"]):not([type="button"]):not([type="reset"]):not([type="checkbox"]):not([type="radio"]):not([type="file"]), textarea, [contenteditable="true"], [contenteditable=""]';
    function candidates() {
      return Array.from(document.querySelectorAll(selector)).filter(function (node) {
        return visible(node) && !node.disabled && !node.readOnly;
      });
    }

    let el = byRef(ref);
    if (!el && field) {
      const wanted = String(field).replace(/\s+/g, ' ').trim().toLowerCase();
      if (wanted) {
        el = candidates().find(function (node) {
          const value = (node.getAttribute('placeholder') || node.getAttribute('aria-label') || node.getAttribute('name') || '').toLowerCase();
          if (value.indexOf(wanted) >= 0) return true;
          if (node.labels && node.labels.length && cleanText(node.labels[0]).toLowerCase().indexOf(wanted) >= 0) return true;
          return false;
        }) || null;
      }
    }
    if (!el) {
      const active = document.activeElement;
      if (active && active !== document.body && (active.isContentEditable || active.tagName === 'INPUT' || active.tagName === 'TEXTAREA')) {
        if (visible(active) && !active.disabled && !active.readOnly) el = active;
      }
    }
    if (!el) el = candidates()[0] || null;
    if (!el) {
      return JSON.stringify({ ok: false, message: '没有找到可以输入的输入框，先读一次页面拿新的 ref。' });
    }
    const label = (el.getAttribute('placeholder') || el.getAttribute('aria-label') || el.getAttribute('name') || el.tagName || '').trim().slice(0, 60);
    try { el.scrollIntoView({ block: 'center', inline: 'nearest' }); } catch (_) {}
    try { el.focus(); } catch (_) {}
    if (el.isContentEditable) {
      try {
        el.textContent = text;
        el.dispatchEvent(new InputEvent('input', { bubbles: true, cancelable: true, inputType: 'insertText', data: text }));
      } catch (_) {
        try { el.dispatchEvent(new Event('input', { bubbles: true })); } catch (_) {}
      }
    } else if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {
      const proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
      const setter = Object.getOwnPropertyDescriptor(proto, 'value').set;
      setter.call(el, text);
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    } else {
      el.value = text;
      el.dispatchEvent(new Event('change', { bubbles: true }));
    }
    return JSON.stringify({ ok: true, message: '已在「' + label + '」输入 ' + String(text).length + ' 个字' });
    """#

    private static let scrollScript = #"""
    const { direction, pages, ref } = args;

    function byRef(value) {
      if (!value) return null;
      try {
        const clean = String(value).replace(/[^a-zA-Z0-9_-]/g, '');
        if (!clean) return null;
        return document.querySelector('[data-maam-web-ref="' + clean + '"]');
      } catch (_) { return null; }
    }

    function scroller() {
      const nodes = Array.from(document.querySelectorAll('div, main, section, article, [role="main"], [role="log"], ul, ol')).filter(function (el) {
        if (!(el instanceof HTMLElement)) return false;
        const s = window.getComputedStyle(el);
        if (s.overflowY !== 'auto' && s.overflowY !== 'scroll') return false;
        return el.scrollHeight > el.clientHeight + 8 && el.clientHeight > 120;
      });
      if (nodes.length) {
        nodes.sort(function (a, b) { return b.clientHeight - a.clientHeight; });
        return nodes[0];
      }
      return document.scrollingElement || document.documentElement;
    }

    function position(el) {
      return {
        scrollY: Math.round((el && el.scrollTop) || 0),
        pageHeight: Math.round((el && el.scrollHeight) || 0)
      };
    }

    const el = byRef(ref);
    if (el) {
      try { el.scrollIntoView({ block: 'center', inline: 'nearest' }); } catch (_) {}
      const pos = position(scroller());
      return JSON.stringify({ ok: true, message: '已滚动到所选元素', scrollY: pos.scrollY, pageHeight: pos.pageHeight });
    }

    const target = scroller();
    const count = Math.max(1, Math.min(10, Math.round(Number(pages) || 1)));
    const viewport = target.clientHeight || window.innerHeight || 320;
    const amount = Math.max(320, Math.round(viewport * 0.8)) * count;
    let label = '向下';
    if (direction === 'up') { target.scrollTop = Math.max(0, (target.scrollTop || 0) - amount); label = '向上'; }
    else if (direction === 'top') { target.scrollTop = 0; label = '回到顶部'; }
    else if (direction === 'bottom') { target.scrollTop = target.scrollHeight; label = '到底部'; }
    else { target.scrollTop = (target.scrollTop || 0) + amount; label = '向下'; }
    const pos = position(target);
    return JSON.stringify({ ok: true, message: '已' + label + '滚动', scrollY: pos.scrollY, pageHeight: pos.pageHeight });
    """#
}

/// 内置大脑和群聊都能用的网页操作工具：读页面、点击、输入、滚动、前进后退、打开地址、截图。
///
/// 只操作 App 里的账号页面；点击和输入标成写入（先确认），其余直接执行。
@MainActor
enum WebToolCatalog {
    static func tools() -> [BrainTool] {
        [
            readTool(),
            clickTool(),
            typeTool(),
            scrollTool(),
            backTool(),
            forwardTool(),
            openTool(),
            screenshotTool()
        ]
    }

    private static func readTool() -> BrainTool {
        BrainTool(
            wireName: "web_read_page",
            title: "读取网页",
            summary: "读当前账号页面在 App 里显示的文字、地址和可点／可输入的元素（带 ref）。用 account 可以指定账号名，不填就用当前显示或最近用过的账号页面。只读。",
            parameters: schema(
                properties: [
                    "account": [
                        "type": "string",
                        "description": "可选：账号名；不填就操作当前显示或最近用过的账号页面"
                    ]
                ],
                required: []
            ),
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                return await WebOperator.shared.readPage(account: text("account", in: args))
            }
        )
    }

    private static func clickTool() -> BrainTool {
        BrainTool(
            wireName: "web_click",
            title: "点击网页元素",
            summary: "在当前账号页面里点一个按钮或链接。用 ref（读取网页时得到的编号，例如 w3）或 target（按钮／链接上的文字）。会改变页面，执行前先请用户确认。",
            parameters: schema(
                properties: [
                    "ref": ["type": "string", "description": "读取网页时得到的元素编号，例如 w3"],
                    "target": ["type": "string", "description": "可选：要点击的按钮或链接上的文字"],
                    "account": ["type": "string", "description": "可选：账号名"]
                ],
                required: []
            ),
            readOnly: false,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                return await WebOperator.shared.click(
                    account: text("account", in: args),
                    ref: text("ref", in: args),
                    target: text("target", in: args)
                )
            }
        )
    }

    private static func typeTool() -> BrainTool {
        BrainTool(
            wireName: "web_type",
            title: "在网页输入文字",
            summary: "在当前账号页面的输入框里填入文字（不会按回车或提交）。可用 ref 或 field（输入框的提示文字／名字）指定输入框；不指定就填到当前焦点或第一个输入框。会改变页面，执行前先请用户确认。",
            parameters: schema(
                properties: [
                    "text": ["type": "string", "description": "要输入的文字"],
                    "ref": ["type": "string", "description": "可选：输入框的 ref，例如 w2"],
                    "field": ["type": "string", "description": "可选：输入框的提示文字、占位文字或名字的一部分"],
                    "account": ["type": "string", "description": "可选：账号名"]
                ],
                required: ["text"]
            ),
            readOnly: false,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                return await WebOperator.shared.typeText(
                    account: text("account", in: args),
                    ref: text("ref", in: args),
                    field: text("field", in: args),
                    text: text("text", in: args, trimming: false)
                )
            }
        )
    }

    private static func scrollTool() -> BrainTool {
        BrainTool(
            wireName: "web_scroll",
            title: "滚动网页",
            summary: "在当前账号页面里向下、向上滚动，或回到顶部／底部；也可以填 ref 滚到某个元素。直接执行。",
            parameters: schema(
                properties: [
                    "direction": [
                        "type": "string",
                        "enum": ["down", "up", "top", "bottom"],
                        "description": "滚动方向，默认 down"
                    ],
                    "pages": [
                        "type": "number",
                        "description": "可选：滚动几屏（1–10），默认 1"
                    ],
                    "ref": ["type": "string", "description": "可选：滚到这个元素，用读取网页里的 ref"],
                    "account": ["type": "string", "description": "可选：账号名"]
                ],
                required: []
            ),
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                let pages = (args["pages"] as? NSNumber)?.intValue ?? 1
                return await WebOperator.shared.scroll(
                    account: text("account", in: args),
                    direction: text("direction", in: args),
                    pages: pages,
                    ref: text("ref", in: args)
                )
            }
        )
    }

    private static func backTool() -> BrainTool {
        BrainTool(
            wireName: "web_back",
            title: "网页返回上一页",
            summary: "让当前账号页面回到上一页。直接执行。",
            parameters: schema(
                properties: [
                    "account": ["type": "string", "description": "可选：账号名"]
                ],
                required: []
            ),
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                return await WebOperator.shared.history(account: text("account", in: args), forward: false)
            }
        )
    }

    private static func forwardTool() -> BrainTool {
        BrainTool(
            wireName: "web_forward",
            title: "网页前进一页",
            summary: "让当前账号页面前进到下一页。直接执行。",
            parameters: schema(
                properties: [
                    "account": ["type": "string", "description": "可选：账号名"]
                ],
                required: []
            ),
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                return await WebOperator.shared.history(account: text("account", in: args), forward: true)
            }
        )
    }

    private static func openTool() -> BrainTool {
        BrainTool(
            wireName: "web_open",
            title: "打开网址",
            summary: "在 App 里这个账号的账号页面打开一个 http/https 地址。直接执行。",
            parameters: schema(
                properties: [
                    "address": ["type": "string", "description": "要打开的完整网址，http:// 或 https:// 开头"],
                    "account": ["type": "string", "description": "可选：账号名"]
                ],
                required: ["address"]
            ),
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                return await WebOperator.shared.open(
                    account: text("account", in: args),
                    address: text("address", in: args)
                )
            }
        )
    }

    private static func screenshotTool() -> BrainTool {
        BrainTool(
            wireName: "web_screenshot",
            title: "网页截图",
            summary: "给当前账号页面截一张图，存到「文件」App 的 MuseAccounts 文件夹里，并返回文件名和大小。直接执行。",
            parameters: schema(
                properties: [
                    "account": ["type": "string", "description": "可选：账号名"]
                ],
                required: []
            ),
            readOnly: true,
            execute: { argumentsJSON in
                let args = arguments(argumentsJSON)
                return await WebOperator.shared.screenshot(account: text("account", in: args))
            }
        )
    }

    private static func schema(properties: [String: Any], required: [String]) -> [String: Any] {
        var schema: [String: Any] = [
            "type": "object",
            "properties": properties
        ]
        if !required.isEmpty { schema["required"] = required }
        return schema
    }

    private static func arguments(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    private static func text(_ key: String, in args: [String: Any], trimming: Bool = true) -> String {
        let value: String
        if let raw = args[key] as? String {
            value = raw
        } else if let number = args[key] as? NSNumber {
            value = number.stringValue
        } else {
            value = ""
        }
        return trimming ? value.trimmingCharacters(in: .whitespacesAndNewlines) : value
    }
}
