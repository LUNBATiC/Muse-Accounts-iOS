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

/// 群聊的协作方式。
enum RoomMode: String, CaseIterable, Identifiable, Equatable {
    /// 一位接一位地轮流说。
    case rounds
    /// 所有成员同时回答同一个问题。
    case parallel
    /// 先各自写初稿，再互相评审，最后按意见修订。
    case review
    /// 说完用 @成员 把话交给下一位，可设最多走几跳。
    case relay
    /// 指挥官拆任务、派给成员、最后汇总。
    case dispatch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rounds: return "轮流发言"
        case .parallel: return "并行讨论"
        case .review: return "评审流"
        case .relay: return "A2A 接力"
        case .dispatch: return "指挥官派活"
        }
    }

    var glyph: String {
        switch self {
        case .rounds: return "person.3"
        case .parallel: return "square.stack.3d.up"
        case .review: return "checkmark.seal"
        case .relay: return "arrow.triangle.branch"
        case .dispatch: return "crown"
        }
    }

    var detail: String {
        switch self {
        case .rounds:
            return "一位接一位地发言，后说的人能看到前面的发言。"
        case .parallel:
            return "每一轮所有成员同时回答同一个问题，各自看不到对方这一轮的说法；下一轮它们会看到这一轮的结果。"
        case .review:
            return "每个成员先各自写初稿，再互相评审，最后按评审意见给出修订版。"
        case .relay:
            return "一位成员说完后可以在回复最后写「@成员名」把话交给下一位，走到设定的跳数就停下。"
        case .dispatch:
            return "指挥官先把题目拆成任务交给其他成员，成员做完后由它汇总成结论。"
        }
    }
}

/// 群聊里的 @ 点名：从一段文字里认出被点到的成员，按出现顺序。
enum RoomMention {
    static func members(in text: String, from participants: [MuseProfile]) -> [MuseProfile] {
        guard !text.isEmpty else { return [] }
        let names = participants
            .filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.name.count > $1.name.count }
        guard !names.isEmpty else { return [] }
        var found: [MuseProfile] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard let at = text[index...].firstIndex(of: "@") else { break }
            let after = text.index(after: at)
            if let match = names.first(where: { text[after...].hasPrefix($0.name) }) {
                if !found.contains(where: { $0.id == match.id }) {
                    found.append(match)
                }
                index = text.index(after, offsetBy: match.name.count)
            } else {
                index = after
            }
            if index >= text.endIndex { break }
        }
        return found
    }
}

/// 多 AI 群聊：几个账号按选定的协作方式围着同一个题目发言，记录存在本机 SQLite 里。
@MainActor
final class MuseRoomRunner: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        case finished
        case stopped
    }

    /// 上次停留的群聊，重启后直接回到它。
    private static let lastThreadKey = "muse.room.lastThreadID"

    @Published private(set) var turns: [RoomTurn] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var statusLine = ""
    @Published private(set) var savedThreads: [RoomThreadSummary] = []
    @Published private(set) var hasOlderTurns = false
    @Published private(set) var isLoadingOlderTurns = false
    /// 当前绑定的群聊线程；还没有开始时是 nil。
    @Published private(set) var activeThreadID: UUID?
    /// 这一局用的协作方式。
    @Published private(set) var mode: RoomMode = .rounds
    /// 这条线程里出现过的成员，重新打开时用来恢复选中的账号。
    @Published private(set) var threadMemberIDs: Set<UUID> = []
    /// 这一条群聊共享的上下文：跨成员开关、续聊结论、成员角色、被整理掉的发言。
    @Published private(set) var sharedContext = RoomSharedContext()

    private var task: Task<Void, Never>?
    /// 并行那一轮同时跑的几个成员。
    private var parallelTasks: [Task<Void, Never>] = []
    private var oldestLoadedSeq: Int?
    /// 发起这一局用的成员，点名继续和重试时要用。
    private var participants: [MuseProfile] = []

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
    /// A2A 接力最多走几跳。
    private var maxHops = 3
    /// 每位成员的角色存在共享上下文里，这里不再单独存一份。
    /// 这一局附的图，只在第一轮送给每个成员。
    private var attachment: RoomAttachment?

    /// 每个成员每条消息最多等这么久，免得一个页面卡住把整场拖死。
    private let replyTimeout: TimeInterval = 180
    /// 两个人说话之间留一点间隔，页面才不会被连着打两次。
    private let pauseRange: ClosedRange<Double> = 2.0...5.0

    /// 开一局。`resume` 为真时接着当前绑定的线程往下说，不再新建一条记录。
    func start(
        participants: [MuseProfile],
        topic: String,
        mode: RoomMode = .rounds,
        maxRounds: Int,
        dispatcher: MuseProfile? = nil,
        maxAssignments: Int = 6,
        maxHops: Int = 3,
        context: RoomSharedContext? = nil,
        attachment: RoomAttachment? = nil,
        resume: Bool = false
    ) {
        guard participants.count >= 2 else {
            statusLine = "至少选两个账号"
            return
        }
        var trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if resume, trimmedTopic.isEmpty {
            trimmedTopic = lastTopic
        }
        guard !trimmedTopic.isEmpty else {
            statusLine = "先写下这次要讨论的题目"
            return
        }
        stopTask()
        markSendingTurnsUnconfirmed()

        let baseRound: Int
        if resume, let threadID = activeThreadID {
            baseRound = turns.map(\.round).max() ?? 0
            ChatHistoryDatabase.shared.createRoomThread(id: threadID, topic: trimmedTopic)
        } else {
            let threadID = UUID()
            turns = []
            oldestLoadedSeq = nil
            hasOlderTurns = false
            isLoadingOlderTurns = false
            baseRound = 0
            activeThreadID = threadID
            ChatHistoryDatabase.shared.createRoomThread(id: threadID, topic: trimmedTopic)
            UserDefaults.standard.set(threadID.uuidString, forKey: Self.lastThreadKey)
        }
        lastTopic = trimmedTopic
        threadMemberIDs.formUnion(participants.map(\.id))
        if let context {
            sharedContext = context
        }
        persistContext()
        self.mode = mode
        self.participants = participants
        loadSavedThreads()
        phase = .running
        statusLine = "正在准备页面…"

        let rounds = max(1, min(maxRounds, 20))
        self.dispatcher = dispatcher.flatMap { candidate in
            participants.contains(where: { $0.id == candidate.id }) ? candidate : nil
        }
        self.maxAssignments = max(1, min(maxAssignments, 12))
        self.maxHops = max(1, min(maxHops, 12))
        self.attachment = attachment
        MusePagePool.shared.pin(Set(participants.map(\.id)))

        task = Task { [weak self] in
            guard let self else { return }
            await self.runPipeline(
                participants: participants,
                topic: trimmedTopic,
                rounds: rounds,
                baseRound: baseRound
            )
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
        for child in parallelTasks { child.cancel() }
        parallelTasks = []
    }

    // MARK: - 本地群聊记录（SQLite）

    /// 读出保存过的群聊话题，设置页用来回到上次的发言。
    func loadSavedThreads() {
        savedThreads = ChatHistoryDatabase.shared.roomThreadSummaries()
    }

    /// 重启后回到上次停留的群聊；没有就留在设置页。
    func restoreLastThread() {
        guard phase == .idle, turns.isEmpty, activeThreadID == nil else { return }
        guard let raw = UserDefaults.standard.string(forKey: Self.lastThreadKey),
              let id = UUID(uuidString: raw),
              ChatHistoryDatabase.shared.roomThreadTopic(id: id) != nil else {
            return
        }
        openThread(id)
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
        activeThreadID = id
        threadMemberIDs = Set(ChatHistoryDatabase.shared.roomThreadProfileIDs(threadID: id))
        sharedContext = RoomContextStorage.load(threadID: id)
        lastTopic = topic
        turns = page.turns
        oldestLoadedSeq = page.oldestSeq
        hasOlderTurns = page.hasOlder
        isLoadingOlderTurns = false
        statusLine = "已打开上次的群聊"
        phase = .finished
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastThreadKey)
    }

    /// 再往前读一页更早的发言，插到列表最上面。
    func loadOlderTurns() {
        guard !isLoadingOlderTurns,
              hasOlderTurns,
              let threadID = activeThreadID,
              let oldest = oldestLoadedSeq else {
            return
        }
        isLoadingOlderTurns = true
        let page = ChatHistoryDatabase.shared.olderRoomTurns(
            threadID: threadID,
            beforeSeq: oldest
        )
        isLoadingOlderTurns = false
        guard activeThreadID == threadID else { return }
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
        activeThreadID = nil
        threadMemberIDs = []
        oldestLoadedSeq = nil
        hasOlderTurns = false
        isLoadingOlderTurns = false
        statusLine = ""
        phase = .idle
        // 新话题不再带上一场被整理掉的发言，结论也一起收起来；角色留着继续用。
        sharedContext.hiddenTurnIDs = []
        sharedContext.conclusions = ""
        persistContext()
        UserDefaults.standard.removeObject(forKey: Self.lastThreadKey)
        loadSavedThreads()
    }

    // MARK: - 共享上下文

    func setSharesContext(_ value: Bool) {
        guard sharedContext.sharesContext != value else { return }
        sharedContext.sharesContext = value
        persistContext()
    }

    func setConclusions(_ text: String) {
        guard sharedContext.conclusions != text else { return }
        sharedContext.conclusions = text
        persistContext()
    }

    /// 某条发言要不要参与之后的提示。
    func setTurnIncluded(_ turnID: UUID, included: Bool) {
        guard sharedContext.isHidden(turnID) == included else { return }
        sharedContext.setHidden(!included, for: turnID)
        persistContext()
    }

    func includeAllTurns() {
        guard !sharedContext.hiddenTurnIDs.isEmpty else { return }
        sharedContext.hiddenTurnIDs = []
        persistContext()
    }

    private func persistContext() {
        if let threadID = activeThreadID {
            RoomContextStorage.save(sharedContext, threadID: threadID)
        }
        RoomContextStorage.saveDraft(sharedContext)
    }

    /// 明确停止时把还在等回复的那几条标成「未确认」，下次打开能看到。
    private func markSendingTurnsUnconfirmed() {
        guard let threadID = activeThreadID else { return }
        var changed: [RoomTurn] = []
        for index in turns.indices where turns[index].status == .sending {
            turns[index].status = .unconfirmed
            changed.append(turns[index])
        }
        guard !changed.isEmpty else { return }
        ChatHistoryDatabase.shared.upsertRoomTurns(changed, threadID: threadID)
    }

    private func persistTurn(_ turn: RoomTurn) {
        guard let threadID = activeThreadID else { return }
        ChatHistoryDatabase.shared.upsertRoomTurns([turn], threadID: threadID)
    }

    /// 主持人点名：@ 到谁就只发给谁，没写 @ 就发给这条线程里的成员。
    func send(_ text: String, participants: [MuseProfile]) {
        guard phase != .running else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !participants.isEmpty else {
            statusLine = "还没有可用的账号"
            return
        }
        self.participants = participants
        let threadPool = participants.filter {
            threadMemberIDs.isEmpty || threadMemberIDs.contains($0.id)
        }
        let named = RoomMention.members(in: trimmed, from: participants)
        let targets = named.isEmpty
            ? (threadPool.isEmpty ? participants : threadPool)
            : named
        guard !targets.isEmpty else {
            statusLine = "点名的人都不在这条群聊里"
            return
        }

        let baseRound: Int
        if let threadID = activeThreadID {
            baseRound = turns.map(\.round).max() ?? 0
            ChatHistoryDatabase.shared.createRoomThread(id: threadID, topic: lastTopic)
        } else {
            let threadID = UUID()
            baseRound = 0
            activeThreadID = threadID
            threadMemberIDs = Set(participants.map(\.id))
            lastTopic = trimmed
            ChatHistoryDatabase.shared.createRoomThread(id: threadID, topic: trimmed)
            UserDefaults.standard.set(threadID.uuidString, forKey: Self.lastThreadKey)
        }

        stopTask()
        markSendingTurnsUnconfirmed()
        let roundNumber = baseRound + 1
        let prompts = targets.map { ($0, hostPrompt(topic: lastTopic, message: trimmed, speaker: $0)) }
        let useParallel = mode == .parallel
        phase = .running
        statusLine = named.isEmpty
            ? "正在请每位成员回答…"
            : "正在请「\(targets.map(\.name).joined(separator: "、"))」回答…"
        MusePagePool.shared.pin(Set(targets.map(\.id)))

        task = Task { [weak self] in
            guard let self else { return }
            if useParallel {
                await self.runConcurrently(
                    prompts.map { (member: $0.0, prompt: $0.1, round: roundNumber) }
                )
            } else {
                for entry in prompts {
                    guard !Task.isCancelled else { return }
                    await self.speak(participant: entry.0, prompt: entry.1, round: roundNumber)
                    guard !Task.isCancelled else { return }
                    try? await Task.sleep(for: .seconds(Double.random(in: self.pauseRange)))
                }
            }
            guard !Task.isCancelled else { return }
            MusePagePool.shared.pin([])
            self.phase = .finished
            self.statusLine = "已结束，共 \(self.turns.count) 条发言"
            self.loadSavedThreads()
        }
    }

    /// 重试一条没发出去、或者上次被中断的发言：用它在记录里原来的位置重来一次。
    func retry(_ turnID: UUID, participants: [MuseProfile]) {
        guard phase != .running,
              let threadID = activeThreadID,
              let index = turns.firstIndex(where: { $0.id == turnID }) else {
            return
        }
        let pool = participants.isEmpty ? self.participants : participants
        let turn = turns[index]
        guard let member = pool.first(where: { $0.id == turn.profileID }) else {
            statusLine = "这个成员现在不在了，没法重试"
            return
        }
        self.participants = pool
        let context = Array(turns.prefix(index))
        var pending = turn
        pending.text = ""
        pending.status = .sending
        turns[index] = pending
        ChatHistoryDatabase.shared.upsertRoomTurns([pending], threadID: threadID)

        stopTask()
        phase = .running
        statusLine = "正在重试「\(turn.name)」…"
        MusePagePool.shared.pin([member.id])
        let promptText = continuationPrompt(
            topic: lastTopic,
            round: turn.round,
            speaker: member,
            context: context
        )
        task = Task { [weak self] in
            guard let self else { return }
            await self.speak(
                participant: member,
                prompt: promptText,
                round: turn.round,
                replacing: turnID
            )
            MusePagePool.shared.pin([])
            guard !Task.isCancelled else { return }
            self.phase = .finished
            self.statusLine = "已结束，共 \(self.turns.count) 条发言"
            self.loadSavedThreads()
        }
    }

    // MARK: - 跑一场群聊

    private func runPipeline(
        participants: [MuseProfile],
        topic: String,
        rounds: Int,
        baseRound: Int
    ) async {
        // 每个成员的页面先各自加载好，后面每一轮都复用同一个页面，聊天记录才连得上。
        for participant in participants {
            guard !Task.isCancelled else { return }
            statusLine = "正在打开「\(participant.name)」…"
            let page = MusePagePool.shared.page(for: participant)
            await waitUntilLoaded(page, timeout: 25)
        }
        guard !Task.isCancelled else { return }

        switch mode {
        case .rounds:
            await runRounds(
                participants: participants,
                topic: topic,
                rounds: rounds,
                baseRound: baseRound
            )
        case .parallel:
            await runParallelRounds(
                participants: participants,
                topic: topic,
                rounds: rounds,
                baseRound: baseRound
            )
        case .review:
            await runReview(participants: participants, topic: topic, baseRound: baseRound)
        case .relay:
            await runRelay(participants: participants, topic: topic, baseRound: baseRound)
        case .dispatch:
            if let dispatcher {
                await runDispatch(
                    participants: participants,
                    topic: topic,
                    dispatcher: dispatcher,
                    baseRound: baseRound
                )
            } else {
                await runRounds(
                    participants: participants,
                    topic: topic,
                    rounds: rounds,
                    baseRound: baseRound
                )
            }
        }

        guard !Task.isCancelled else { return }
        MusePagePool.shared.pin([])
        phase = .finished
        statusLine = "已结束，共 \(turns.count) 条发言"
        loadSavedThreads()
    }

    /// 轮流发言：一位接一位，后说的人能看到前面的记录。
    private func runRounds(
        participants: [MuseProfile],
        topic: String,
        rounds: Int,
        baseRound: Int
    ) async {
        for round in 1...rounds {
            let roundNumber = baseRound + round
            for participant in participants {
                guard !Task.isCancelled else { return }
                statusLine = "第 \(roundNumber) 轮 · 等「\(participant.name)」开口…"
                await speak(
                    participant: participant,
                    prompt: prompt(topic: topic, round: roundNumber, speaker: participant),
                    round: roundNumber
                )
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(Double.random(in: pauseRange)))
            }
        }
    }

    /// 并行讨论：同一轮的成员同时回答，提示都按这一轮开始前的记录来写。
    private func runParallelRounds(
        participants: [MuseProfile],
        topic: String,
        rounds: Int,
        baseRound: Int
    ) async {
        for round in 1...rounds {
            let roundNumber = baseRound + round
            guard !Task.isCancelled else { return }
            statusLine = "第 \(roundNumber) 轮 · \(participants.count) 位同时回答…"
            let jobs = participants.map { participant in
                (
                    member: participant,
                    prompt: prompt(
                        topic: topic,
                        round: roundNumber,
                        speaker: participant,
                        parallel: true
                    ),
                    round: roundNumber
                )
            }
            await runConcurrently(jobs)
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(Double.random(in: pauseRange)))
        }
    }

    /// 评审流：各自写初稿 → 互相评审 → 按意见修订，每一段都同时进行。
    private func runReview(
        participants: [MuseProfile],
        topic: String,
        baseRound: Int
    ) async {
        let draftRound = baseRound + 1
        statusLine = "第 \(draftRound) 轮 · 各自写初稿…"
        await runConcurrently(participants.map { participant in
            (
                member: participant,
                prompt: draftPrompt(topic: topic, round: draftRound, speaker: participant),
                round: draftRound
            )
        })
        guard !Task.isCancelled else { return }

        let drafts = turns.filter {
            $0.round == draftRound && $0.status == .done && !$0.text.isEmpty
        }
        guard !drafts.isEmpty else {
            statusLine = "没有拿到初稿，评审流到此为止"
            return
        }

        let reviewRound = draftRound + 1
        statusLine = "第 \(reviewRound) 轮 · 互相评审…"
        await runConcurrently(participants.map { participant in
            (
                member: participant,
                prompt: reviewPrompt(
                    topic: topic,
                    round: reviewRound,
                    drafts: drafts,
                    speaker: participant
                ),
                round: reviewRound
            )
        })
        guard !Task.isCancelled else { return }

        let reviews = turns.filter {
            $0.round == reviewRound && $0.status == .done && !$0.text.isEmpty
        }
        let revisionRound = reviewRound + 1
        statusLine = "第 \(revisionRound) 轮 · 按评审意见修订…"
        await runConcurrently(participants.map { participant in
            (
                member: participant,
                prompt: revisionPrompt(
                    topic: topic,
                    round: revisionRound,
                    drafts: drafts,
                    reviews: reviews,
                    speaker: participant
                ),
                round: revisionRound
            )
        })
    }

    /// A2A 接力：说完的人用 @成员 把话交给下一位，最多走 maxHops + 1 跳。
    private func runRelay(
        participants: [MuseProfile],
        topic: String,
        baseRound: Int
    ) async {
        guard !participants.isEmpty else { return }
        let named = RoomMention.members(in: topic, from: participants)
        var speaker = named.first ?? participants[0]
        let limit = maxHops + 1

        for hop in 1...limit {
            guard !Task.isCancelled else { return }
            let roundNumber = baseRound + hop
            statusLine = "第 \(hop)/\(limit) 跳 · 等「\(speaker.name)」…"
            let reply = await speak(
                participant: speaker,
                prompt: relayPrompt(
                    topic: topic,
                    round: roundNumber,
                    speaker: speaker,
                    participants: participants
                ),
                round: roundNumber
            )
            guard !Task.isCancelled else { return }
            guard let reply else { break }
            guard let next = RoomMention.members(in: reply, from: participants)
                .first(where: { $0.id != speaker.id }) else {
                statusLine = "接力在「\(speaker.name)」这里结束"
                return
            }
            speaker = next
            try? await Task.sleep(for: .seconds(Double.random(in: pauseRange)))
        }
        guard !Task.isCancelled else { return }
        statusLine = "接力走完 \(limit) 跳"
    }

    /// 让几位成员同时说话：每个成员各自在自己的页面里发，互不等待。
    private func runConcurrently(
        _ jobs: [(member: MuseProfile, prompt: String, round: Int)]
    ) async {
        guard !jobs.isEmpty else { return }
        var started: [Task<Void, Never>] = []
        for job in jobs {
            guard !Task.isCancelled else { break }
            let child = Task { @MainActor in
                _ = await self.speak(
                    participant: job.member,
                    prompt: job.prompt,
                    round: job.round
                )
            }
            started.append(child)
        }
        parallelTasks = started
        for child in started {
            _ = await child.value
        }
        parallelTasks = []
    }

    /// 指挥官派活：先让指挥官把题目拆成任务交出去，再把每个任务发给对应成员，
    /// 最后请指挥官汇总。指挥官只负责分派，分派结果在记录里标成「派活」。
    private func runDispatch(
        participants: [MuseProfile],
        topic: String,
        dispatcher: MuseProfile,
        baseRound: Int
    ) async {
        statusLine = "「\(dispatcher.name)」正在分派任务…"
        let roster = participants
            .filter { $0.id != dispatcher.id }
            .map { "\($0.name)" }
            .joined(separator: "、")
        let planPrompt = """
        \(roleGuidance(for: dispatcher))【派活】议题：\(topic)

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
            appendTurn(
                participant: dispatcher,
                text: "（没能把任务发出去：这个页面找不到输入框）",
                round: baseRound
            )
            return
        }
        let planTurnID = appendTurn(
            participant: dispatcher,
            text: "",
            round: baseRound,
            status: .sending
        )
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
            appendTurn(
                participant: dispatcher,
                text: "（没有从分派结果里认出任务，改成普通轮流发言）",
                round: baseRound
            )
            for participant in participants where participant.id != dispatcher.id {
                guard !Task.isCancelled else { return }
                await speak(
                    participant: participant,
                    prompt: prompt(
                        topic: topic,
                        round: baseRound + 1,
                        speaker: participant
                    ),
                    round: baseRound + 1
                )
            }
            return
        }

        var summaries: [String] = []
        for (index, assignment) in assignments.enumerated() {
            guard !Task.isCancelled else { return }
            statusLine = "第 \(index + 1)/\(assignments.count) 个任务：\(assignment.member.name)"
            let taskPrompt = """
            \(roleGuidance(for: assignment.member))【派活】议题：\(topic)

            指挥官「\(dispatcher.name)」把这条任务交给你：
            \(assignment.task)

            请直接完成它，给出可以用的结果，不要只复述任务。
            """
            if let reply = await speak(
                participant: assignment.member,
                prompt: taskPrompt,
                round: baseRound + index + 1
            ) {
                summaries.append("\(assignment.member.name)：\(reply.prefix(600))")
            }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .seconds(Double.random(in: pauseRange)))
        }

        guard !summaries.isEmpty, !Task.isCancelled else { return }
        statusLine = "「\(dispatcher.name)」正在汇总…"
        let summaryPrompt = """
        \(roleGuidance(for: dispatcher))【派活】议题：\(topic)

        成员交回来的结果：
        \(summaries.joined(separator: "\n\n"))

        请汇总成一份结论：哪些做完了、关键结论是什么、还有什么没解决。不要重复每个成员的原话。
        """
        _ = await speak(
            participant: dispatcher,
            prompt: summaryPrompt,
            round: baseRound + assignments.count + 1
        )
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
    ///
    /// 给了 `replacing` 时，这次的说法写回记录里原来那条（重试用），不再新加一条。
    @discardableResult
    private func speak(
        participant: MuseProfile,
        prompt: String,
        round: Int,
        replacing existingTurnID: UUID? = nil
    ) async -> String? {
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
            let notice = sent.status == "no-input" ? "（没能找到这个页面的输入框）" : "（消息没能发出去）"
            if let existingTurnID {
                updateTurn(existingTurnID, text: notice, status: .done)
            } else {
                appendTurn(participant: participant, text: notice, round: round)
            }
            return nil
        }
        let pendingID: UUID
        if let existingTurnID, turns.contains(where: { $0.id == existingTurnID }) {
            pendingID = existingTurnID
            updateTurn(existingTurnID, text: "", status: .sending)
        } else {
            pendingID = appendTurn(participant: participant, text: "", round: round, status: .sending)
        }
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

    // MARK: - 提示词

    /// 这位成员的角色说明：技能／手写角色，加上绑定的 Cue 角色。
    ///
    /// 只拼进发给它的提示里，不写回账号，也不改账号里选中的 Agent。
    private func roleGuidance(for speaker: MuseProfile) -> String {
        guard let role = sharedContext.role(for: speaker.id) else { return "" }
        var parts: [String] = []
        let title = role.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = role.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            parts.append("你的角色是「\(title)」。")
        }
        if !prompt.isEmpty {
            parts.append(prompt)
        }
        if let agent = role.cueAgentName?.trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty {
            var line = "这条回复以 Cue 的「\(agent)」身份作答。"
            if let agentPrompt = role.cueAgentPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
               !agentPrompt.isEmpty {
                line += "\n\(agentPrompt)"
            }
            parts.append(line)
        }
        guard !parts.isEmpty else { return "" }
        return parts.joined(separator: "\n") + "\n\n"
    }

    /// 把一段发言压成提示里能用的两段：最近的给完整说法，更早的只给一句摘要。
    ///
    /// 被整理掉的发言不进来；关掉跨成员上下文时，只留这位成员自己说过的。
    private func contextBlock(_ context: [RoomTurn], for speaker: MuseProfile? = nil) -> String {
        var visible = context.filter { !sharedContext.isHidden($0.id) }
        if !sharedContext.sharesContext, let speaker {
            visible = visible.filter { $0.profileID == speaker.id }
        }
        let recentTurns = visible.suffix(4)
        let recent = recentTurns
            .map { "\($0.name)：\($0.text.prefix(500))" }
            .joined(separator: "\n")
        let earlier = visible.dropLast(recentTurns.count)
            .suffix(12)
            .map { "- \($0.name)：\($0.text.replacingOccurrences(of: "\n", with: " ").prefix(200))" }
            .joined(separator: "\n")
        var parts: [String] = []
        let conclusions = sharedContext.conclusions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !conclusions.isEmpty {
            parts.append("之前的结论（续聊时沿用）：\n\(conclusions)")
        }
        if !earlier.isEmpty {
            parts.append("更早的发言摘要：\n\(earlier)")
        }
        if !recent.isEmpty {
            parts.append("最近的发言：\n\(recent)")
        }
        return parts.joined(separator: "\n\n")
    }

    /// 给一位成员的发言提示：题目、已有的发言、以及这一轮该做什么。
    ///
    /// 共享上下文分两层：最近几条给完整的说法，更早的只给一句摘要，
    /// 这样长一点的讨论也不会把提示撑爆，同时后来的成员仍然知道前因后果。
    private func continuationPrompt(
        topic: String,
        round: Int,
        speaker: MuseProfile,
        context: [RoomTurn],
        parallel: Bool = false,
        note: String? = nil
    ) -> String {
        let role = roleGuidance(for: speaker)
        let conclusions = sharedContext.conclusions.trimmingCharacters(in: .whitespacesAndNewlines)
        let carried = conclusions.isEmpty ? "" : "之前的结论（续聊时沿用）：\n\(conclusions)\n\n"
        if context.isEmpty {
            let extra = note.map { "\n\($0)" } ?? ""
            return """
            \(role)【多 AI 群聊】议题：\(topic)

            \(carried)请你先就这个议题给出自己的看法，尽量具体，可以直接给结论。\(extra)
            """
        }
        let block = contextBlock(context, for: speaker)
        let instruction: String
        if parallel {
            instruction = """
            请你回答这个问题（第 \(round) 轮）：给出你自己的结论和依据。
            其他成员也在同时回答，你看不到他们这一轮的说法，不要假设他们说了什么。
            """
        } else {
            instruction = """
            请你继续这场讨论（第 \(round) 轮）：补充新的角度、指出上面说错的地方，或者给出更具体的做法。
            不要重复已经说过的内容，不要复述上面的发言。
            """
        }
        let extra = note.map { "\n\($0)" } ?? ""
        return """
        \(role)【多 AI 群聊】议题：\(topic)

        \(block)

        \(instruction)\(extra)
        """
    }

    private func prompt(topic: String, round: Int, speaker: MuseProfile, parallel: Bool = false) -> String {
        continuationPrompt(
            topic: topic,
            round: round,
            speaker: speaker,
            context: turns,
            parallel: parallel
        )
    }

    /// 评审流第一段：各自写初稿，故意不参考别人这一轮的说法。
    private func draftPrompt(topic: String, round: Int, speaker: MuseProfile) -> String {
        let role = roleGuidance(for: speaker)
        let block = contextBlock(turns, for: speaker)
        let context = block.isEmpty ? "" : "\(block)\n\n"
        return """
        \(role)【评审流 · 初稿】议题：\(topic)

        \(context)请先独立写出你的初步方案：给出你的判断和具体做法。
        这一轮其他人也各自在写，所以不要猜测或引用别人的初稿。
        """
    }

    /// 评审流第二段：把各家的初稿摊开，让每位成员评审。
    private func reviewPrompt(
        topic: String,
        round: Int,
        drafts: [RoomTurn],
        speaker: MuseProfile
    ) -> String {
        let role = roleGuidance(for: speaker)
        let body = drafts
            .map { "【\($0.name)的初稿】\n\($0.text.prefix(1200))" }
            .joined(separator: "\n\n")
        return """
        \(role)【评审流 · 评审】议题：\(topic)

        各成员的初稿：
        \(body)

        请你以评审者的身份，逐份指出最薄弱的地方和可以验证的改进建议。
        不要重写全文，也不要只夸；说清楚哪一条会出问题、为什么。第 \(round) 轮。
        """
    }

    /// 评审流第三段：本人按收到的评审意见给出修订版。
    private func revisionPrompt(
        topic: String,
        round: Int,
        drafts: [RoomTurn],
        reviews: [RoomTurn],
        speaker: MuseProfile
    ) -> String {
        let role = roleGuidance(for: speaker)
        let own = drafts.first { $0.profileID == speaker.id }?.text ?? "（这一轮没有取到你的初稿）"
        let others = reviews.filter { $0.profileID != speaker.id }
        let feedback = others.isEmpty
            ? "（没有收到别人的评审意见）"
            : others
                .map { "【\($0.name)的评审】\n\($0.text.prefix(900))" }
                .joined(separator: "\n\n")
        return """
        \(role)【评审流 · 修订】议题：\(topic)

        你的初稿：
        \(own.prefix(1200))

        收到的评审意见：
        \(feedback)

        请给出你的最终版本（第 \(round) 轮）：接受站得住的意见，说明你不采纳某条意见的理由。
        直接写结果，不要复述上面的内容。
        """
    }

    /// A2A 接力：说明群里有哪些人，以及怎么把话交给下一位。
    private func relayPrompt(
        topic: String,
        round: Int,
        speaker: MuseProfile,
        participants: [MuseProfile]
    ) -> String {
        let roster = participants.map { $0.name }.joined(separator: "、")
        let base = continuationPrompt(
            topic: topic,
            round: round,
            speaker: speaker,
            context: turns
        )
        return """
        \(base)

        【A2A 接力】群里的人是：\(roster)。
        如果要把话交给其中一位，就在回复的最后另起一行写「@成员名字」；不写就表示这次接力到你为止。
        """
    }

    /// 主持人点名后发给成员的那段话。
    private func hostPrompt(topic: String, message: String, speaker: MuseProfile? = nil) -> String {
        let role = speaker.map { roleGuidance(for: $0) } ?? ""
        let block = contextBlock(turns, for: speaker)
        let context = block.isEmpty ? "" : "\(block)\n\n"
        return """
        \(role)【多 AI 群聊】议题：\(topic)

        \(context)主持人说：\(message)

        请针对这条内容回答。不要重复之前已经说过的结论。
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
