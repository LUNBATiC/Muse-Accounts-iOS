import Foundation
import WebKit

/// 一条群聊发言的状态：正在等回复、已经说完，或者上次退出时还没等完。
enum RoomTurnStatus: String, Equatable {
    case sending
    case done
    case unconfirmed
}

/// 一条群聊发言。
struct RoomTurn: Identifiable, Equatable {
    let id: UUID
    let profileID: UUID
    let name: String
    var text: String
    let round: Int
    let at: Date
    var status: RoomTurnStatus

    init(
        id: UUID = UUID(),
        profileID: UUID,
        name: String,
        text: String,
        round: Int,
        at: Date,
        status: RoomTurnStatus = .done
    ) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.text = text
        self.round = round
        self.at = at
        self.status = status
    }
}

/// 群聊里可以附的一张图，成员收到同一个文件后再回答。
struct RoomAttachment: Equatable {
    let data: Data
    let filename: String
    let mimeType: String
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
        const { text, inputSelectors, sendSelectors, assistantSelectors, messageSelectors } = args;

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
                "args": [
                    "text": text,
                    "inputSelectors": adapter.inputSelectors,
                    "sendSelectors": adapter.sendSelectors,
                    "assistantSelectors": adapter.assistantSelectors,
                    "messageSelectors": adapter.messageSelectors
                ]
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

    /// 把一张图塞进页面的文件输入框：构造 File 和 DataTransfer，再触发 change，
    /// 多数聊天的上传组件都是这样收到图的。页面没有文件输入框时返回 false。
    static func attach(_ file: RoomAttachment, in page: MusePage) async -> Bool {
        let script = #"""
        const { base64, name, type } = args;

        const inputs = Array.from(document.querySelectorAll("input[type='file']"));
        if (!inputs.length) return false;
        const input = inputs[inputs.length - 1];

        const binary = atob(base64);
        const bytes = new Uint8Array(binary.length);
        for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
        const file = new File([bytes], name, { type: type });

        try {
          const transfer = new DataTransfer();
          transfer.items.add(file);
          input.files = transfer.files;
        } catch (_) {
          return false;
        }
        input.dispatchEvent(new Event("input", { bubbles: true }));
        input.dispatchEvent(new Event("change", { bubbles: true }));
        return true;
        """#
        let raw = try? await page.webView.callAsyncJavaScript(
            script,
            arguments: [
                "args": [
                    "base64": file.data.base64EncodedString(),
                    "name": file.filename,
                    "type": file.mimeType
                ]
            ],
            contentWorld: .page
        )
        return (raw as? Bool) ?? false
    }

    /// 等这一轮回复说完：回复文字和发送前不一样，并且连续 2.5 秒没有变化。
    static func waitForReply(in page: MusePage, baseline: String?, timeout: TimeInterval) async -> String? {
        let adapter = SiteAdapter.forAddress(page.siteAddress)
        let script = #"""
        const { assistantSelectors, messageSelectors, baseline, timeoutMs } = args;
        const deadline = Date.now() + timeoutMs;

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

        var last = "";
        var stableFor = 0;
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
                "args": [
                    "assistantSelectors": adapter.assistantSelectors,
                    "messageSelectors": adapter.messageSelectors,
                    "baseline": baseline ?? "",
                    "timeoutMs": Int(timeout * 1000)
                ]
            ],
            contentWorld: .page
        )
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return text
    }
}

/// 群聊里给某位成员加的角色提示，让同一个模型在不同的位置说不同的话。
struct RoomSkill: Identifiable, Equatable {
    let id: String
    let name: String
    /// 追加在这位成员发言提示最前面的那段话。
    let guidance: String

    static let library: [RoomSkill] = [
        RoomSkill(
            id: "critic",
            name: "批判者",
            guidance: "你的角色是批判者：先指出前面说法里最薄弱的地方，再给出你的判断。不要客套。"
        ),
        RoomSkill(
            id: "builder",
            name: "补充者",
            guidance: "你的角色是补充者：只补充别人还没提到的角度和细节，不要重复已经说过的结论。"
        ),
        RoomSkill(
            id: "summarizer",
            name: "总结者",
            guidance: "你的角色是总结者：把到目前为止的发言压缩成几条结论，并指出还缺什么。"
        ),
        RoomSkill(
            id: "questioner",
            name: "提问者",
            guidance: "你的角色是提问者：只提出关键问题，逼大家把没想清楚的地方说清楚。"
        ),
        RoomSkill(
            id: "practical",
            name: "执行者",
            guidance: "你的角色是执行者：直接给出可执行的步骤或代码，不写空话。"
        )
    ]

    static func skill(with id: String?) -> RoomSkill? {
        guard let id else { return nil }
        return library.first { $0.id == id }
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
    @Published private(set) var savedThreads: [RoomThreadSummary] = []
    @Published private(set) var hasOlderTurns = false
    @Published private(set) var isLoadingOlderTurns = false

    private var task: Task<Void, Never>?
    /// 当前这一场对话在 SQLite 里的群聊 ID；还没有开始时是 nil。
    private var loadedThreadID: UUID?
    private var oldestLoadedSeq: Int?

    /// 整场讨论的 Markdown，可以整段存进笔记本。
    var transcriptMarkdown: String {
        guard !turns.isEmpty else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var parts: [String] = []
        if !lastTopic.isEmpty {
            parts.append("# \(lastTopic)")
            parts.append("")
        }
        parts.append("_\(formatter.string(from: Date())) · \(turns.count) 条发言_")
        parts.append("")
        for turn in turns {
            parts.append("## \(turn.name)（第 \(turn.round) 轮）")
            parts.append("")
            parts.append(turn.text)
            parts.append("")
        }
        return parts.joined(separator: "\n")
    }

    /// 本次的题目，存笔记时当标题。
    private(set) var lastTopic = ""

    /// 指挥官派活：由一位成员拆任务，再分给别人做。
    private var dispatcher: MuseProfile?
    private var maxAssignments = 6
    /// 每位成员的角色，没有就是普通发言。
    private var skills: [UUID: RoomSkill] = [:]
    /// 这一局附的图，只在第一轮送给每个成员。
    private var attachment: RoomAttachment?

    /// 每个成员每条消息最多等这么久，免得一个页面卡住把整场拖死。
    private let replyTimeout: TimeInterval = 180
    /// 两个人说话之间留一点间隔，页面才不会被连着打两次。
    private let pauseRange: ClosedRange<Double> = 2.0...5.0

    func start(
        participants: [MuseProfile],
        topic: String,
        maxRounds: Int,
        dispatcher: MuseProfile? = nil,
        maxAssignments: Int = 6,
        skills: [UUID: RoomSkill] = [:],
        attachment: RoomAttachment? = nil
    ) {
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
        markSendingTurnsUnconfirmed()
        let threadID = UUID()
        turns = []
        lastTopic = trimmedTopic
        loadedThreadID = threadID
        oldestLoadedSeq = nil
        hasOlderTurns = false
        isLoadingOlderTurns = false
        ChatHistoryDatabase.shared.createRoomThread(id: threadID, topic: trimmedTopic)
        loadSavedThreads()
        phase = .running
        statusLine = "正在准备页面…"

        let rounds = max(1, min(maxRounds, 20))
        self.dispatcher = dispatcher.flatMap { candidate in
            participants.contains(where: { $0.id == candidate.id }) ? candidate : nil
        }
        self.maxAssignments = max(1, min(maxAssignments, 12))
        self.skills = skills
        self.attachment = attachment
        MusePagePool.shared.pin(Set(participants.map(\.id)))

        task = Task { [weak self] in
            guard let self else { return }
            await self.run(participants: participants, topic: trimmedTopic, rounds: rounds)
        }
    }

    func stop() {
        stopTask()
        MusePagePool.shared.pin([])
        markSendingTurnsUnconfirmed()
        if phase == .running {
            phase = .stopped
            statusLine = "已停止"
        }
        loadSavedThreads()
    }

    private func stopTask() {
        task?.cancel()
        task = nil
    }

    // MARK: - 本地群聊记录（SQLite）

    /// 读出保存过的群聊话题，设置页用来回到上次的发言。
    func loadSavedThreads() {
        savedThreads = ChatHistoryDatabase.shared.roomThreadSummaries()
    }

    /// 打开上次保存的一个群聊话题：先读最近一页，更早的再往回翻。
    func openThread(_ id: UUID) {
        guard phase != .running else { return }
        guard let topic = ChatHistoryDatabase.shared.roomThreadTopic(id: id) else {
            loadSavedThreads()
            return
        }
        stopTask()
        let page = ChatHistoryDatabase.shared.recentRoomTurns(threadID: id)
        loadedThreadID = id
        lastTopic = topic
        turns = page.turns
        oldestLoadedSeq = page.oldestSeq
        hasOlderTurns = page.hasOlder
        isLoadingOlderTurns = false
        statusLine = "已打开上次的群聊"
        phase = .finished
    }

    /// 再往前读一页更早的发言，插到列表最上面。
    func loadOlderTurns() {
        guard !isLoadingOlderTurns,
              hasOlderTurns,
              let threadID = loadedThreadID,
              let oldest = oldestLoadedSeq else {
            return
        }
        isLoadingOlderTurns = true
        let page = ChatHistoryDatabase.shared.olderRoomTurns(
            threadID: threadID,
            beforeSeq: oldest
        )
        isLoadingOlderTurns = false
        guard loadedThreadID == threadID else { return }
        if !page.turns.isEmpty {
            turns.insert(contentsOf: page.turns, at: 0)
        }
        if let nextOldest = page.oldestSeq {
            oldestLoadedSeq = nextOldest
        }
        hasOlderTurns = page.hasOlder
    }

    /// 回到设置页重新开一局；已经保存的群聊还留在「上次的群聊」里。
    func returnToSetup() {
        guard phase != .running else { return }
        stopTask()
        turns = []
        loadedThreadID = nil
        oldestLoadedSeq = nil
        hasOlderTurns = false
        isLoadingOlderTurns = false
        statusLine = ""
        phase = .idle
        loadSavedThreads()
    }

    /// 明确停止时把还在等回复的那几条标成「未确认」，下次打开能看到。
    private func markSendingTurnsUnconfirmed() {
        guard let threadID = loadedThreadID else { return }
        var changed: [RoomTurn] = []
        for index in turns.indices where turns[index].status == .sending {
            turns[index].status = .unconfirmed
            changed.append(turns[index])
        }
        guard !changed.isEmpty else { return }
        ChatHistoryDatabase.shared.upsertRoomTurns(changed, threadID: threadID)
    }

    private func persistTurn(_ turn: RoomTurn) {
        guard let threadID = loadedThreadID else { return }
        ChatHistoryDatabase.shared.upsertRoomTurns([turn], threadID: threadID)
    }

    private func run(participants: [MuseProfile], topic: String, rounds: Int) async {
        // 每个成员的页面先各自加载好，后面每一轮都复用同一个页面，聊天记录才连得上。
        for participant in participants {
            guard !Task.isCancelled else { return }
            statusLine = "正在打开「\(participant.name)」…"
            let page = MusePagePool.shared.page(for: participant)
            await waitUntilLoaded(page, timeout: 25)
        }

        if let dispatcher {
            await runDispatch(participants: participants, topic: topic, dispatcher: dispatcher)
            guard !Task.isCancelled else { return }
            MusePagePool.shared.pin([])
            phase = .finished
            statusLine = "已结束，共 \(turns.count) 条发言"
            loadSavedThreads()
            return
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
                let pendingID = appendTurn(
                    participant: participant,
                    text: "",
                    round: round,
                    status: .sending
                )
                let reply = await MusePageSender.waitForReply(
                    in: page,
                    baseline: sent.baseline,
                    timeout: replyTimeout
                )
                guard !Task.isCancelled else { return }
                if let reply, !reply.isEmpty, !isRepeat(reply, from: participant) {
                    updateTurn(pendingID, text: reply, status: .done)
                } else {
                    updateTurn(
                        pendingID,
                        text: reply == nil
                            ? "（等不到回复，页面可能还在忙或需要手动确认）"
                            : "（这条回复和上一条重复，已跳过）",
                        status: .done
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
        loadSavedThreads()
    }

    /// 指挥官派活：先让指挥官把题目拆成任务交出去，再把每个任务发给对应成员，
    /// 最后请指挥官汇总。指挥官只负责分派，分派结果在记录里标成「派活」。
    private func runDispatch(participants: [MuseProfile], topic: String, dispatcher: MuseProfile) async {
        statusLine = "「\(dispatcher.name)」正在分派任务…"
        let roster = participants
            .filter { $0.id != dispatcher.id }
            .map { "\($0.name)" }
            .joined(separator: "、")
        let planPrompt = """
        【派活】议题：\(topic)

        你可以把工作交给这些成员：\(roster)。
        请把任务拆成最多 \(maxAssignments) 条，每条一行，严格按这个格式写：
        任务：<一句话任务>
        交给：<成员名字，必须是上面名单里的一个>

        不要再写别的内容。
        """
        let page = MusePagePool.shared.page(for: dispatcher)
        let sent = await MusePageSender.send(planPrompt, in: page)
        guard !Task.isCancelled else { return }
        guard sent.didSend else {
            appendTurn(participant: dispatcher, text: "（没能把任务发出去：这个页面找不到输入框）", round: 0)
            return
        }
        let planTurnID = appendTurn(participant: dispatcher, text: "", round: 0, status: .sending)
        guard let plan = await MusePageSender.waitForReply(in: page, baseline: sent.baseline, timeout: replyTimeout)
        else {
            guard !Task.isCancelled else { return }
            updateTurn(planTurnID, text: "（等不到分派结果）", status: .done)
            return
        }
        guard !Task.isCancelled else { return }
        updateTurn(planTurnID, text: plan, status: .done)

        let assignments = parseAssignments(plan, participants: participants, dispatcher: dispatcher)
        guard !assignments.isEmpty else {
            appendTurn(participant: dispatcher, text: "（没有从分派结果里认出任务，改成普通轮流发言）", round: 0)
            for participant in participants where participant.id != dispatcher.id {
                guard !Task.isCancelled else { return }
                await speak(participant: participant, prompt: prompt(topic: topic, round: 1, speaker: participant), round: 1)
            }
            return
        }

        var summaries: [String] = []
        for (index, assignment) in assignments.enumerated() {
            guard !Task.isCancelled else { return }
            statusLine = "第 \(index + 1)/\(assignments.count) 个任务：\(assignment.member.name)"
            let taskPrompt = """
            \(skills[assignment.member.id].map { "\($0.guidance)\n\n" } ?? "")【派活】议题：\(topic)

            指挥官「\(dispatcher.name)」把这条任务交给你：
            \(assignment.task)

            请直接完成它，给出可以用的结果，不要只复述任务。
            """
            if let reply = await speak(participant: assignment.member, prompt: taskPrompt, round: index + 1) {
                summaries.append("\(assignment.member.name)：\(reply.prefix(600))")
            }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .seconds(Double.random(in: pauseRange)))
        }

        guard !summaries.isEmpty, !Task.isCancelled else { return }
        statusLine = "「\(dispatcher.name)」正在汇总…"
        let summaryPrompt = """
        【派活】议题：\(topic)

        成员交回来的结果：
        \(summaries.joined(separator: "\n\n"))

        请汇总成一份结论：哪些做完了、关键结论是什么、还有什么没解决。不要重复每个成员的原话。
        """
        _ = await speak(participant: dispatcher, prompt: summaryPrompt, round: assignments.count + 1)
    }

    /// 从指挥官的回复里认出「任务／交给」的配对，认不出的成员按顺序补位。
    private func parseAssignments(
        _ plan: String,
        participants: [MuseProfile],
        dispatcher: MuseProfile
    ) -> [(task: String, member: MuseProfile)] {
        let candidates = participants.filter { $0.id != dispatcher.id }
        guard !candidates.isEmpty else { return [] }
        var result: [(task: String, member: MuseProfile)] = []
        var pendingTask: String?
        for line in plan.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let lowered = text.lowercased()
            if lowered.hasPrefix("任务") {
                let value = text.drop { $0 != "：" && $0 != ":" }
                    .dropFirst()
                    .trimmingCharacters(in: .whitespaces)
                pendingTask = value.isEmpty ? nil : value
            } else if lowered.hasPrefix("交给") || lowered.hasPrefix("成员") {
                let value = text.drop { $0 != "：" && $0 != ":" }
                    .dropFirst()
                    .trimmingCharacters(in: .whitespaces)
                guard let task = pendingTask, !value.isEmpty else { continue }
                guard let member = candidates.first(where: { value.contains($0.name) })
                    ?? candidates.first(where: { $0.name.contains(value) }) else { continue }
                result.append((task: task, member: member))
                pendingTask = nil
            }
        }
        // 一条也没配上时，按顺序把任务分给成员，至少让流程能走下去。
        if result.isEmpty {
            for (index, candidate) in candidates.enumerated() where index < maxAssignments {
                result.append((task: topicFallbackTask(plan, index: index), member: candidate))
            }
        }
        return Array(result.prefix(maxAssignments))
    }

    private func topicFallbackTask(_ plan: String, index: Int) -> String {
        let lines = plan
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("任务") && !$0.hasPrefix("交给") }
        if index < lines.count { return lines[index] }
        return plan.isEmpty ? "就议题给出你的部分" : String(plan.prefix(200))
    }

    /// 让一位成员说一次，成功时返回它的回复。
    @discardableResult
    private func speak(participant: MuseProfile, prompt: String, round: Int) async -> String? {
        statusLine = "等「\(participant.name)」开口…"
        let page = MusePagePool.shared.page(for: participant)
        var text = prompt
        if round <= 1, let attachment {
            // 图先放进页面，等它上传完再打字，免得被当成两条消息。
            let attached = await MusePageSender.attach(attachment, in: page)
            guard !Task.isCancelled else { return nil }
            if attached {
                try? await Task.sleep(for: .milliseconds(1500))
                text = "（这条消息附了一张图，请看图回答）\n\n" + prompt
            } else {
                appendTurn(participant: participant, text: "（这个页面上没有文件输入框，这次只发了文字）", round: round)
            }
        }
        let sent = await MusePageSender.send(text, in: page)
        guard !Task.isCancelled else { return nil }
        guard sent.didSend else {
            appendTurn(
                participant: participant,
                text: sent.status == "no-input" ? "（没能找到这个页面的输入框）" : "（消息没能发出去）",
                round: round
            )
            return nil
        }
        let pendingID = appendTurn(participant: participant, text: "", round: round, status: .sending)
        let reply = await MusePageSender.waitForReply(in: page, baseline: sent.baseline, timeout: replyTimeout)
        guard !Task.isCancelled else { return nil }
        guard let reply, !reply.isEmpty else {
            updateTurn(pendingID, text: "（等不到回复）", status: .done)
            return nil
        }
        guard !isRepeat(reply, from: participant) else {
            updateTurn(pendingID, text: "（这条回复和上一条重复，已跳过）", status: .done)
            return nil
        }
        updateTurn(pendingID, text: reply, status: .done)
        return reply
    }

    /// 给一位成员的发言提示：题目、已有的发言、以及这一轮该做什么。
    ///
    /// 共享上下文分两层：最近几条给完整的说法，更早的只给一句摘要，
    /// 这样长一点的讨论也不会把提示撑爆，同时后来的成员仍然知道前因后果。
    private func prompt(topic: String, round: Int, speaker: MuseProfile) -> String {
        let recentTurns = turns.suffix(4)
        let recent = recentTurns
            .map { "\($0.name)：\($0.text.prefix(500))" }
            .joined(separator: "\n")
        let earlier = turns.dropLast(recentTurns.count)
            .suffix(12)
            .map { "- \($0.name)：\($0.text.replacingOccurrences(of: "\n", with: " ").prefix(200))" }
            .joined(separator: "\n")
        let role = skills[speaker.id].map { "\($0.guidance)\n\n" } ?? ""

        if turns.isEmpty {
            return """
            \(role)【多 AI 群聊】议题：\(topic)

            请你先就这个议题给出自己的看法，尽量具体，可以直接给结论。
            """
        }
        var parts: [String] = []
        if !earlier.isEmpty {
            parts.append("更早的发言摘要：\n\(earlier)")
        }
        if !recent.isEmpty {
            parts.append("最近的发言：\n\(recent)")
        }
        return """
        \(role)【多 AI 群聊】议题：\(topic)

        \(parts.joined(separator: "\n\n"))

        请你继续这场讨论（第 \(round) 轮）：补充新的角度、指出上面说错的地方，或者给出更具体的做法。
        不要重复已经说过的内容，不要复述上面的发言。
        """
    }

    /// 同一个人连续两次说同样的话没有意义，直接跳过。
    private func isRepeat(_ text: String, from participant: MuseProfile) -> Bool {
        turns.contains { $0.profileID == participant.id && $0.text == text }
    }

    @discardableResult
    private func appendTurn(
        participant: MuseProfile,
        text: String,
        round: Int,
        status: RoomTurnStatus = .done
    ) -> UUID {
        let turn = RoomTurn(
            profileID: participant.id,
            name: participant.name,
            text: text,
            round: round,
            at: Date(),
            status: status
        )
        turns.append(turn)
        persistTurn(turn)
        return turn.id
    }

    private func updateTurn(_ id: UUID, text: String? = nil, status: RoomTurnStatus? = nil) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        var updated = turns[index]
        if let text { updated.text = text }
        if let status { updated.status = status }
        guard updated != turns[index] else { return }
        turns[index] = updated
        persistTurn(updated)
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
