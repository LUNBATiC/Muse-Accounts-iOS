import Foundation
import WebKit

/// 一条群聊发言。
struct RoomTurn: Identifiable, Equatable {
    let id = UUID()
    let profileID: UUID
    let name: String
    let text: String
    let round: Int
    let at: Date
}

/// 在成员账号自己的页面里打字、按发送，并等回复说完。
///
/// 各站输入框写法不同，这里按适配器给的顺序找：先找可见、可编辑的输入框，
/// 用原生 setter 或 execCommand 写入（React 之类的受控输入框只有这样才能感知到），
/// 再点页面上自己的发送按钮；没有按钮就退回回车键。
enum MusePageSender {
    struct Outcome {
        let status: String
        let baseline: String?
        var didSend: Bool { status == "ok" }
    }

    static func send(_ text: String, in page: MusePage) async -> Outcome {
        let adapter = SiteAdapter.forAddress(page.siteAddress)
        let script = #"""
        const text = arguments.text;
        const inputSelectors = arguments.inputSelectors;
        const sendSelectors = arguments.sendSelectors;
        const assistantSelectors = arguments.assistantSelectors;
        const messageSelectors = arguments.messageSelectors;

        function visible(el) {
          const r = el.getBoundingClientRect();
          const s = window.getComputedStyle(el);
          return r.width > 0 && r.height > 0 && s.display !== 'none' && s.visibility !== 'hidden';
        }
        function textOf(el) {
          if (!el) return "";
          return (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
        }
        function newest(selectors) {
          for (let i = 0; i < selectors.length; i++) {
            let nodes;
            try { nodes = Array.from(document.querySelectorAll(selectors[i])); } catch (_) { continue; }
            const usable = nodes.filter(n => n instanceof HTMLElement && visible(n))
              .filter(n => { const t = textOf(n); return t.length > 1 && t.length <= 12000; });
            if (!usable.length) continue;
            const leaves = usable.filter(n => !n.querySelector(selectors[i]));
            const latest = leaves[leaves.length - 1] || usable[usable.length - 1];
            const t = textOf(latest);
            if (t) return t.slice(0, 2000);
          }
          return "";
        }
        function latestReply() {
          return newest(assistantSelectors) || newest(messageSelectors);
        }

        const baseline = latestReply();

        let input = null;
        for (let i = 0; i < inputSelectors.length && !input; i++) {
          let nodes;
          try { nodes = Array.from(document.querySelectorAll(inputSelectors[i])); } catch (_) { continue; }
          for (const el of nodes) {
            if (!visible(el) || el.disabled || el.readOnly) continue;
            input = el;
            break;
          }
        }
        if (!input) return JSON.stringify({ status: "no-input", baseline: baseline });

        input.focus();
        input.click();
        if (input.tagName === "TEXTAREA" || input.tagName === "INPUT") {
          const proto = input.tagName === "TEXTAREA"
            ? window.HTMLTextAreaElement.prototype
            : window.HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, "value").set;
          setter.call(input, text);
          input.dispatchEvent(new Event("input", { bubbles: true }));
          input.dispatchEvent(new Event("change", { bubbles: true }));
        } else {
          try {
            document.execCommand("insertText", false, text);
          } catch (_) {}
          const written = (input.innerText || input.textContent || "").trim();
          if (written.indexOf(text.slice(0, Math.min(12, text.length))) < 0) {
            input.textContent = text;
            try {
              input.dispatchEvent(new InputEvent("input", {
                bubbles: true, cancelable: true, data: text, inputType: "insertText"
              }));
            } catch (_) {
              input.dispatchEvent(new Event("input", { bubbles: true }));
            }
          }
        }

        await new Promise(r => setTimeout(r, 320));

        for (let i = 0; i < sendSelectors.length; i++) {
          let nodes;
          try { nodes = Array.from(document.querySelectorAll(sendSelectors[i])); } catch (_) { continue; }
          for (const button of nodes) {
            if (!visible(button) || button.disabled) continue;
            button.click();
            return JSON.stringify({ status: "ok", baseline: baseline });
          }
        }

        const enter = { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true };
        input.dispatchEvent(new KeyboardEvent("keydown", enter));
        input.dispatchEvent(new KeyboardEvent("keypress", enter));
        input.dispatchEvent(new KeyboardEvent("keyup", enter));
        return JSON.stringify({ status: "ok", baseline: baseline });
        """#

        let raw = try? await page.webView.callAsyncJavaScript(
            script,
            arguments: [
                "text": text,
                "inputSelectors": adapter.inputSelectors,
                "sendSelectors": adapter.sendSelectors,
                "assistantSelectors": adapter.assistantSelectors,
                "messageSelectors": adapter.messageSelectors
            ],
            contentWorld: .page
        )
        guard let json = raw as? String,
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = object["status"] as? String else {
            return Outcome(status: "unknown", baseline: nil)
        }
        return Outcome(status: status, baseline: object["baseline"] as? String)
    }

    /// 等这一轮回复说完：回复文字和发送前不一样，并且连续 2.5 秒没有变化。
    static func waitForReply(in page: MusePage, baseline: String?, timeout: TimeInterval) async -> String? {
        let adapter = SiteAdapter.forAddress(page.siteAddress)
        let script = #"""
        const assistantSelectors = arguments.assistantSelectors;
        const messageSelectors = arguments.messageSelectors;
        const baseline = arguments.baseline || "";
        const deadline = Date.now() + arguments.timeoutMs;

        function visible(el) {
          const r = el.getBoundingClientRect();
          const s = window.getComputedStyle(el);
          return r.width > 0 && r.height > 0 && s.display !== 'none' && s.visibility !== 'hidden';
        }
        function textOf(el) {
          if (!el) return "";
          return (el.innerText || el.textContent || "").replace(/\s+/g, " ").trim();
        }
        function newest(selectors) {
          for (let i = 0; i < selectors.length; i++) {
            let nodes;
            try { nodes = Array.from(document.querySelectorAll(selectors[i])); } catch (_) { continue; }
            const usable = nodes.filter(n => n instanceof HTMLElement && visible(n))
              .filter(n => { const t = textOf(n); return t.length > 1 && t.length <= 12000; });
            if (!usable.length) continue;
            const leaves = usable.filter(n => !n.querySelector(selectors[i]));
            const latest = leaves[leaves.length - 1] || usable[usable.length - 1];
            const t = textOf(latest);
            if (t) return t;
          }
          return "";
        }
        function latestReply() {
          return newest(assistantSelectors) || newest(messageSelectors);
        }

        let last = "";
        let stableFor = 0;
        while (Date.now() < deadline) {
          await new Promise(r => setTimeout(r, 800));
          const now = latestReply();
          if (!now || now === baseline) { last = now; stableFor = 0; continue; }
          if (now === last) {
            stableFor += 800;
            if (stableFor >= 2500) return now.slice(0, 4000);
          } else {
            last = now;
            stableFor = 0;
          }
        }
        return last && last !== baseline ? last.slice(0, 4000) : "";
        """#
        let raw = try? await page.webView.callAsyncJavaScript(
            script,
            arguments: [
                "assistantSelectors": adapter.assistantSelectors,
                "messageSelectors": adapter.messageSelectors,
                "baseline": baseline ?? "",
                "timeoutMs": Int(timeout * 1000)
            ],
            contentWorld: .page
        )
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return text
    }
}

/// 多 AI 群聊：几个账号各说一轮，后一轮能看到前面的发言。
@MainActor
final class MuseRoomRunner: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        case finished
        case stopped
    }

    @Published private(set) var turns: [RoomTurn] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var statusLine = ""

    private var task: Task<Void, Never>?

    /// 每个成员每条消息最多等这么久，免得一个页面卡住把整场拖死。
    private let replyTimeout: TimeInterval = 180
    /// 两个人说话之间留一点间隔，页面才不会被连着打两次。
    private let pauseRange: ClosedRange<Double> = 2.0...5.0

    func start(participants: [MuseProfile], topic: String, maxRounds: Int) {
        guard participants.count >= 2 else {
            statusLine = "至少选两个账号"
            return
        }
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTopic.isEmpty else {
            statusLine = "先写下这次要讨论的题目"
            return
        }
        stopTask()
        turns = []
        phase = .running
        statusLine = "正在准备页面…"

        let rounds = max(1, min(maxRounds, 20))
        MusePagePool.shared.pin(Set(participants.map(\.id)))

        task = Task { [weak self] in
            guard let self else { return }
            await self.run(participants: participants, topic: trimmedTopic, rounds: rounds)
        }
    }

    func stop() {
        stopTask()
        MusePagePool.shared.pin([])
        if phase == .running {
            phase = .stopped
            statusLine = "已停止"
        }
    }

    private func stopTask() {
        task?.cancel()
        task = nil
    }

    private func run(participants: [MuseProfile], topic: String, rounds: Int) async {
        // 每个成员的页面先各自加载好，后面每一轮都复用同一个页面，聊天记录才连得上。
        for participant in participants {
            guard !Task.isCancelled else { return }
            statusLine = "正在打开「\(participant.name)」…"
            let page = MusePagePool.shared.page(for: participant)
            await waitUntilLoaded(page, timeout: 25)
        }

        for round in 1...rounds {
            for participant in participants {
                guard !Task.isCancelled else { return }
                let name = participant.name
                statusLine = "第 \(round)/\(rounds) 轮 · 等「\(name)」开口…"

                let page = MusePagePool.shared.page(for: participant)
                let prompt = self.prompt(topic: topic, round: round, speaker: participant)
                let sent = await MusePageSender.send(prompt, in: page)
                guard !Task.isCancelled else { return }
                guard sent.didSend else {
                    appendTurn(
                        participant: participant,
                        text: sent.status == "no-input"
                            ? "（没能找到这个页面的输入框，先在别的账号里打开它一次，或者这个网站还不支持）"
                            : "（消息没能发出去）",
                        round: round
                    )
                    continue
                }
                let reply = await MusePageSender.waitForReply(
                    in: page,
                    baseline: sent.baseline,
                    timeout: replyTimeout
                )
                guard !Task.isCancelled else { return }
                if let reply, !reply.isEmpty, !isRepeat(reply, from: participant) {
                    appendTurn(participant: participant, text: reply, round: round)
                } else {
                    appendTurn(
                        participant: participant,
                        text: reply == nil ? "（等不到回复，页面可能还在忙或需要手动确认）" : "（这条回复和上一条重复，已跳过）",
                        round: round
                    )
                }
                statusLine = "第 \(round)/\(rounds) 轮 · 「\(name)」说完"
                if Task.isCancelled { return }
                let pause = Double.random(in: pauseRange)
                try? await Task.sleep(for: .seconds(pause))
            }
        }
        guard !Task.isCancelled else { return }
        MusePagePool.shared.pin([])
        phase = .finished
        statusLine = "已结束，共 \(turns.count) 条发言"
    }

    /// 给一位成员的发言提示：题目、已有的发言、以及这一轮该做什么。
    private func prompt(topic: String, round: Int, speaker: MuseProfile) -> String {
        let others = turns
            .filter { $0.profileID != speaker.id }
            .suffix(6)
            .map { "\($0.name)：\($0.text.prefix(500))" }
            .joined(separator: "\n")
        if others.isEmpty {
            return """
            【多 AI 群聊】议题：\(topic)

            请你先就这个议题给出自己的看法，尽量具体，可以直接给结论。
            """
        }
        return """
        【多 AI 群聊】议题：\(topic)

        目前为止其他人的发言：
        \(others)

        请你继续这场讨论（第 \(round) 轮）：补充新的角度、指出上面说错的地方，或者给出更具体的做法。
        不要重复已经说过的内容，不要复述上面的发言。
        """
    }

    /// 同一个人连续两次说同样的话没有意义，直接跳过。
    private func isRepeat(_ text: String, from participant: MuseProfile) -> Bool {
        turns.contains { $0.profileID == participant.id && $0.text == text }
    }

    private func appendTurn(participant: MuseProfile, text: String, round: Int) {
        turns.append(
            RoomTurn(profileID: participant.id, name: participant.name, text: text, round: round, at: Date())
        )
    }

    private func waitUntilLoaded(_ page: MusePage, timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if page.controls.hasLoadedContent { return }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }
}
