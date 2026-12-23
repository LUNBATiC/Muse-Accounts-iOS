import Foundation
import WebKit

/// 一条群聊发言的状态：正在等回复、已经说完，或者上次退出时还没等完。
enum RoomTurnStatus: String, Equatable {
    case sending
    case done
    case unconfirmed
}

/// 从外部（MCP 服务）往一条保存的群聊发消息后的结果。
enum RoomExternalSendOutcome {
    case sent(threadID: UUID, topic: String, memberCount: Int)
    case busy
    case failed(String)
}

/// 群聊里外部 AI 想点击或输入网页时，先在记录页底部等用户确认。
struct RoomWebConfirmation: Identifiable, Equatable {
    let id = UUID()
    let memberName: String
    let title: String
    let detail: String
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
    static func members(in text: String, from members: [RoomMemberRef]) -> [RoomMemberRef] {
        guard !text.isEmpty else { return [] }
        let candidates = members
            .filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.name.count > $1.name.count }
        guard !candidates.isEmpty else { return [] }
        var found: [RoomMemberRef] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard let at = text[index...].firstIndex(of: "@") else { break }
            let after = text.index(after: at)
            if let match = candidates.first(where: { text[after...].hasPrefix($0.name) }) {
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
    /// 外部 AI 想点击或输入网页时，等用户在这里点「允许」或「拒绝」。
    @Published private(set) var pendingWebConfirmation: RoomWebConfirmation?
    private var webConfirmationQueue: [WebConfirmationRequest] = []

    private struct WebConfirmationRequest {
        let confirmation: RoomWebConfirmation
        let continuation: CheckedContinuation<Bool, Never>
    }
    /// 当前绑定的群聊线程；还没有开始时是 nil。
    @Published private(set) var activeThreadID: UUID?
    /// 这一局用的协作方式。
    @Published private(set) var mode: RoomMode = .rounds
    /// 这条线程里出现过的成员，重新打开时用来恢复选中的账号。
    @Published private(set) var threadMemberIDs: Set<UUID> = []
    /// 这一条群聊共享的上下文：跨成员开关、续聊结论、成员角色、被整理掉的发言。
    @Published private(set) var sharedContext = RoomSharedContext()

    /// 输入框里可以 @ 点名的成员：这一局的账号、外部 AI 和渠道。
    var mentionableMembers: [RoomMemberRef] { members }

    private var task: Task<Void, Never>?
    /// 并行那一轮同时跑的几个成员。
    private var parallelTasks: [Task<Void, Never>] = []
    private var oldestLoadedSeq: Int?
    /// 发起这一局用的成员（账号、外部 AI、渠道），点名继续和重试时要用。
    private var members: [RoomMemberRef] = []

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
    /// 这一轮附的图片和文件，只在第一轮送给每个成员。
    private var attachments: [RoomAttachment] = []
    /// 第一轮随题目一并发给成员的附件正文（PDF、docx、xlsx 里提取到的文字）。
    private var attachmentPromptSection = ""

    /// 每个成员每条消息最多等这么久，免得一个页面卡住把整场拖死。
    private let replyTimeout: TimeInterval = 180
    /// 两个人说话之间留一点间隔，页面才不会被连着打两次。
    private let pauseRange: ClosedRange<Double> = 2.0...5.0

    /// 开一局。`resume` 为真时接着当前绑定的线程往下说，不再新建一条记录。
    ///
    /// 成员可以是网址账号、走协议直连的账号、外部 AI，或者「渠道」。
    func start(
        participants: [MuseProfile],
        aiMembers: [RoomExternalAI] = [],
        includeChannel: Bool = false,
        topic: String,
        mode: RoomMode = .rounds,
        maxRounds: Int,
        dispatcher: MuseProfile? = nil,
        maxAssignments: Int = 6,
        maxHops: Int = 3,
        context: RoomSharedContext? = nil,
        attachments: [RoomAttachment] = [],
        resume: Bool = false
    ) {
        let refs = Self.memberRefs(
            accounts: participants,
            aiMembers: aiMembers,
            includeChannel: includeChannel
        )
        guard refs.count >= 2 else {
            statusLine = "至少选两位成员"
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
        resolveAllWebConfirmations()
        WebOperator.shared.stop()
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
        threadMemberIDs.formUnion(refs.map(\.id))
        if let context {
            sharedContext = context
        }
        persistContext()
        self.mode = mode
        self.members = refs
        loadSavedThreads()
        phase = .running
        statusLine = "正在准备页面…"

        let rounds = max(1, min(maxRounds, 20))
        self.dispatcher = dispatcher.flatMap { candidate in
            participants.contains(where: { $0.id == candidate.id }) ? candidate : nil
        }
        self.maxAssignments = max(1, min(maxAssignments, 12))
        self.maxHops = max(1, min(maxHops, 12))
        self.attachments = Array(attachments.prefix(RoomMediaLimits.maxAttachments))
        let extractionBlocks = self.attachments.compactMap { attachment -> String? in
            guard case .extracted(let text) = AttachmentTextExtractor.extract(
                data: attachment.data,
                filename: attachment.filename,
                mimeType: attachment.mimeType
            ) else { return nil }
            return AttachmentTextExtractor.block(filename: attachment.filename, text: text)
        }
        attachmentPromptSection = AttachmentTextExtractor.prompt("", blocks: extractionBlocks)
        // 共享的图片和文件在本机留一份，之后还能翻出来看。
        if !self.attachments.isEmpty {
            RoomMediaStore.shared.save(self.attachments, threadID: activeThreadID)
        }
        MusePagePool.shared.pin(Set(participants.map(\.id)))

        task = Task { [weak self] in
            guard let self else { return }
            await self.runPipeline(
                members: refs,
                topic: trimmedTopic,
                rounds: rounds,
                baseRound: baseRound
            )
        }
    }

    /// 把三种成员排成一条列表；渠道排在最后。
    static func memberRefs(
        accounts: [MuseProfile],
        aiMembers: [RoomExternalAI],
        includeChannel: Bool
    ) -> [RoomMemberRef] {
        var refs = accounts.map(RoomMemberRef.account)
        refs.append(contentsOf: aiMembers.map(RoomMemberRef.ai))
        if includeChannel {
            refs.append(.channel)
        }
        return refs
    }

    func stop() {
        stopTask()
        MusePagePool.shared.pin([])
        WebOperator.shared.stop()
        resolveAllWebConfirmations()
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

    // MARK: - 网页操作确认

    /// 网页操作卡片上点了「允许」或「拒绝」；几位成员同时问就按顺序一条条确认。
    func respondToWebOperation(approved: Bool) {
        guard !webConfirmationQueue.isEmpty else { return }
        let request = webConfirmationQueue.removeFirst()
        pendingWebConfirmation = webConfirmationQueue.first?.confirmation
        request.continuation.resume(returning: approved)
    }

    private func resolveAllWebConfirmations() {
        guard !webConfirmationQueue.isEmpty else { return }
        let pending = webConfirmationQueue
        webConfirmationQueue.removeAll()
        pendingWebConfirmation = nil
        for request in pending {
            request.continuation.resume(returning: false)
        }
    }

    /// 外部 AI 想点击或输入网页：先在记录页底部等用户点「允许」或「拒绝」。
    private func askWebConfirmation(memberName: String, tool: BrainTool, detail: String) async -> Bool {
        if Task.isCancelled || WebOperator.shared.isStopped { return false }
        statusLine = "等用户确认网页操作：\(tool.title)"
        let confirmation = RoomWebConfirmation(
            memberName: memberName,
            title: tool.title,
            detail: detail.isEmpty ? "（没有参数）" : detail
        )
        return await withCheckedContinuation { continuation in
            webConfirmationQueue.append(
                WebConfirmationRequest(confirmation: confirmation, continuation: continuation)
            )
            if pendingWebConfirmation == nil {
                pendingWebConfirmation = confirmation
            }
        }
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
    func send(_ text: String, participants: [MuseProfile], aiMembers: [RoomExternalAI] = []) {
        guard phase != .running else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let allMembers = members.isEmpty
            ? Self.memberRefs(
                accounts: participants,
                aiMembers: roomAIMembers(fallback: aiMembers),
                includeChannel: threadMemberIDs.contains(RoomMemberRef.channelID)
            )
            : roomAIMembersMerged(into: members, extra: aiMembers)
        guard !allMembers.isEmpty else {
            statusLine = "还没有可用的成员"
            return
        }
        self.members = allMembers
        let threadPool = allMembers.filter {
            threadMemberIDs.isEmpty || threadMemberIDs.contains($0.id)
        }
        let named = RoomMention.members(in: trimmed, from: allMembers)
        let targets = named.isEmpty
            ? (threadPool.isEmpty ? allMembers : threadPool)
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
            threadMemberIDs = Set(allMembers.map(\.id))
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
        MusePagePool.shared.pin(Set(targets.compactMap { $0.account?.id }))

        task = Task { [weak self] in
            guard let self else { return }
            if useParallel {
                await self.runConcurrently(
                    prompts.map { (member: $0.0, prompt: $0.1, round: roundNumber) }
                )
            } else {
                for entry in prompts {
                    guard !Task.isCancelled else { return }
                    await self.speak(member: entry.0, prompt: entry.1, round: roundNumber)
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

    /// 从外部（MCP 服务）往一条保存的群聊发一条主持人消息，请这条群聊自己的成员继续回答。
    /// 不新建群聊、不改账号资料或清除已保存的内容；正在回答时返回 busy。
    func sendToSavedThread(
        _ text: String,
        threadID: UUID,
        profiles: [MuseProfile]
    ) -> RoomExternalSendOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failed("消息不能为空。") }
        guard let topic = ChatHistoryDatabase.shared.roomThreadTopic(id: threadID) else {
            return .failed("这条群聊已经不存在了。")
        }
        guard phase != .running else { return .busy }
        openThread(threadID)
        guard activeThreadID == threadID else {
            return .failed("没能打开这条群聊。")
        }
        // 只按这条群聊自己的成员继续，不复用上一场留下的成员列表。
        members = []
        let knownIDs = threadMemberIDs
        let threadProfiles = profiles.filter { knownIDs.contains($0.id) }
        let threadAIMembers = knownIDs.compactMap { RoomAIStore.shared.member(id: $0) }
        let includesChannel = knownIDs.contains(RoomMemberRef.channelID)
        guard !threadProfiles.isEmpty || !threadAIMembers.isEmpty || includesChannel else {
            return .failed("这条群聊没有可用的成员。")
        }
        lastTopic = topic
        send(trimmed, participants: threadProfiles, aiMembers: threadAIMembers)
        guard phase == .running else {
            return .failed(statusLine.isEmpty ? "没能把消息发到这条群聊。" : statusLine)
        }
        let memberCount = threadProfiles.count + threadAIMembers.count + (includesChannel ? 1 : 0)
        return .sent(threadID: threadID, topic: topic, memberCount: memberCount)
    }

    /// 线程里已有的成员，补上这次界面上新勾的外部 AI。
    private func roomAIMembersMerged(
        into current: [RoomMemberRef],
        extra: [RoomExternalAI]
    ) -> [RoomMemberRef] {
        var refs = current
        for ai in extra where !refs.contains(where: { $0.id == ai.id }) {
            refs.append(.ai(ai))
        }
        return refs
    }

    /// 还没有成员时，把界面上能用的外部 AI 找出来。
    private func roomAIMembers(fallback: [RoomExternalAI]) -> [RoomExternalAI] {
        guard !threadMemberIDs.isEmpty else { return fallback }
        let store = RoomAIStore.shared
        return threadMemberIDs.compactMap { store.member(id: $0) }
    }

    /// 重试一条没发出去、或者上次被中断的发言：用它在记录里原来的位置重来一次。
    func retry(_ turnID: UUID, participants: [MuseProfile], aiMembers: [RoomExternalAI] = []) {
        guard phase != .running,
              let threadID = activeThreadID,
              let index = turns.firstIndex(where: { $0.id == turnID }) else {
            return
        }
        let pool = members.isEmpty
            ? Self.memberRefs(
                accounts: participants,
                aiMembers: aiMembers,
                includeChannel: threadMemberIDs.contains(RoomMemberRef.channelID)
            )
            : members
        let turn = turns[index]
        guard let member = pool.first(where: { $0.id == turn.profileID }) else {
            statusLine = "这个成员现在不在了，没法重试"
            return
        }
        self.members = pool
        let context = Array(turns.prefix(index))
        var pending = turn
        pending.text = ""
        pending.status = .sending
        turns[index] = pending
        ChatHistoryDatabase.shared.upsertRoomTurns([pending], threadID: threadID)

        stopTask()
        phase = .running
        statusLine = "正在重试「\(turn.name)」…"
        if let account = member.account {
            MusePagePool.shared.pin([account.id])
        }
        let promptText = continuationPrompt(
            topic: lastTopic,
            round: turn.round,
            speaker: member,
            context: context
        )
        task = Task { [weak self] in
            guard let self else { return }
            await self.speak(
                member: member,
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
        members: [RoomMemberRef],
        topic: String,
        rounds: Int,
        baseRound: Int
    ) async {
        // 要网页的成员先把页面各自加载好，后面每一轮都复用同一个页面，聊天记录才连得上。
        for member in members {
            guard !Task.isCancelled else { return }
            guard let profile = member.account else { continue }
            statusLine = "正在打开「\(profile.name)」…"
            let page = MusePagePool.shared.page(for: profile)
            await waitUntilLoaded(page, timeout: 25)
        }
        guard !Task.isCancelled else { return }

        switch mode {
        case .rounds:
            await runRounds(
                members: members,
                topic: topic,
                rounds: rounds,
                baseRound: baseRound
            )
        case .parallel:
            await runParallelRounds(
                members: members,
                topic: topic,
                rounds: rounds,
                baseRound: baseRound
            )
        case .review:
            await runReview(members: members, topic: topic, baseRound: baseRound)
        case .relay:
            await runRelay(members: members, topic: topic, baseRound: baseRound)
        case .dispatch:
            if let dispatcher {
                await runDispatch(
                    members: members,
                    topic: topic,
                    dispatcher: dispatcher,
                    baseRound: baseRound
                )
            } else {
                await runRounds(
                    members: members,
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
        members: [RoomMemberRef],
        topic: String,
        rounds: Int,
        baseRound: Int
    ) async {
        for round in 1...rounds {
            let roundNumber = baseRound + round
            for member in members {
                guard !Task.isCancelled else { return }
                statusLine = "第 \(roundNumber) 轮 · 等「\(member.name)」开口…"
                await speak(
                    member: member,
                    prompt: prompt(topic: topic, round: roundNumber, speaker: member),
                    round: roundNumber
                )
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(Double.random(in: pauseRange)))
            }
        }
    }

    /// 并行讨论：同一轮的成员同时回答，提示都按这一轮开始前的记录来写。
    private func runParallelRounds(
        members: [RoomMemberRef],
        topic: String,
        rounds: Int,
        baseRound: Int
    ) async {
        for round in 1...rounds {
            let roundNumber = baseRound + round
            guard !Task.isCancelled else { return }
            statusLine = "第 \(roundNumber) 轮 · \(members.count) 位同时回答…"
            let jobs = members.map { member in
                (
                    member: member,
                    prompt: prompt(
                        topic: topic,
                        round: roundNumber,
                        speaker: member,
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
        members: [RoomMemberRef],
        topic: String,
        baseRound: Int
    ) async {
        let draftRound = baseRound + 1
        statusLine = "第 \(draftRound) 轮 · 各自写初稿…"
        await runConcurrently(members.map { member in
            (
                member: member,
                prompt: draftPrompt(topic: topic, round: draftRound, speaker: member),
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
        await runConcurrently(members.map { member in
            (
                member: member,
                prompt: reviewPrompt(
                    topic: topic,
                    round: reviewRound,
                    drafts: drafts,
                    speaker: member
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
        await runConcurrently(members.map { member in
            (
                member: member,
                prompt: revisionPrompt(
                    topic: topic,
                    round: revisionRound,
                    drafts: drafts,
                    reviews: reviews,
                    speaker: member
                ),
                round: revisionRound
            )
        })
    }

    /// A2A 接力：说完的人用 @成员 把话交给下一位，最多走 maxHops + 1 跳。
    private func runRelay(
        members: [RoomMemberRef],
        topic: String,
        baseRound: Int
    ) async {
        guard !members.isEmpty else { return }
        let named = RoomMention.members(in: topic, from: members)
        var speaker = named.first ?? members[0]
        let limit = maxHops + 1

        for hop in 1...limit {
            guard !Task.isCancelled else { return }
            let roundNumber = baseRound + hop
            statusLine = "第 \(hop)/\(limit) 跳 · 等「\(speaker.name)」…"
            let reply = await speak(
                member: speaker,
                prompt: relayPrompt(
                    topic: topic,
                    round: roundNumber,
                    speaker: speaker,
                    members: members
                ),
                round: roundNumber
            )
            guard !Task.isCancelled else { return }
            guard let reply else { break }
            guard let next = RoomMention.members(in: reply, from: members)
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

    /// 让几位成员同时说话：各自走自己的通道，互不等待。
    private func runConcurrently(
        _ jobs: [(member: RoomMemberRef, prompt: String, round: Int)]
    ) async {
        guard !jobs.isEmpty else { return }
        var started: [Task<Void, Never>] = []
        for job in jobs {
            guard !Task.isCancelled else { break }
            let child = Task { @MainActor in
                _ = await self.speak(
                    member: job.member,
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
        members: [RoomMemberRef],
        topic: String,
        dispatcher: MuseProfile,
        baseRound: Int
    ) async {
        statusLine = "「\(dispatcher.name)」正在分派任务…"
        let roster = members
            .filter { $0.id != dispatcher.id }
            .map { "\($0.name)" }
            .joined(separator: "、")
        let planPrompt = """
        \(roleGuidance(for: dispatcher.id))【派活】议题：\(topic)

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
                member: .account(dispatcher),
                text: "（没能把任务发出去：这个页面找不到输入框）",
                round: baseRound
            )
            return
        }
        let planTurnID = appendTurn(
            member: .account(dispatcher),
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

        let assignments = parseAssignments(plan, members: members, dispatcher: dispatcher)
        guard !assignments.isEmpty else {
            appendTurn(
                member: .account(dispatcher),
                text: "（没有从分派结果里认出任务，改成普通轮流发言）",
                round: baseRound
            )
            for member in members where member.id != dispatcher.id {
                guard !Task.isCancelled else { return }
                await speak(
                    member: member,
                    prompt: prompt(
                        topic: topic,
                        round: baseRound + 1,
                        speaker: member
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
            \(roleGuidance(for: assignment.member.id))【派活】议题：\(topic)

            指挥官「\(dispatcher.name)」把这条任务交给你：
            \(assignment.task)

            请直接完成它，给出可以用的结果，不要只复述任务。
            """
            if let reply = await speak(
                member: assignment.member,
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
        \(roleGuidance(for: dispatcher.id))【派活】议题：\(topic)

        成员交回来的结果：
        \(summaries.joined(separator: "\n\n"))

        请汇总成一份结论：哪些做完了、关键结论是什么、还有什么没解决。不要重复每个成员的原话。
        """
        _ = await speak(
            member: .account(dispatcher),
            prompt: summaryPrompt,
            round: baseRound + assignments.count + 1
        )
    }

    /// 从指挥官的回复里认出「任务／交给」的配对，认不出的成员按顺序补位。
    private func parseAssignments(
        _ plan: String,
        members: [RoomMemberRef],
        dispatcher: MuseProfile
    ) -> [(task: String, member: RoomMemberRef)] {
        let candidates = members.filter { $0.id != dispatcher.id }
        guard !candidates.isEmpty else { return [] }
        var result: [(task: String, member: RoomMemberRef)] = []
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
    /// 账号可以先试直连协议（用不上就回到网页会话）；外部 AI 走它自己的兼容接口；
    /// 渠道每次都挑额度剩得最多的可用账号，失败就冷却换下一个。
    ///
    /// 给了 `replacing` 时，这次的说法写回记录里原来那条（重试用），不再新加一条。
    @discardableResult
    private func speak(
        member: RoomMemberRef,
        prompt: String,
        round: Int,
        replacing existingTurnID: UUID? = nil
    ) async -> String? {
        switch member {
        case .channel:
            return await speakViaChannel(prompt: prompt, round: round, replacing: existingTurnID)
        case .ai(let ai):
            return await speakExternalAI(
                ai,
                prompt: prompt,
                round: round,
                replacing: existingTurnID
            )
        case .account(let profile):
            if shouldUseDirect(member) {
                switch await speakDirect(
                    profile,
                    prompt: prompt,
                    round: round,
                    replacing: existingTurnID
                ) {
                case .replied(let text):
                    return text
                case .stopped:
                    return nil
                case .fallback:
                    guard !Task.isCancelled else { return nil }
                }
            }
            return await speakOnPage(
                profile,
                prompt: prompt,
                round: round,
                replacing: existingTurnID
            )
        }
    }

    /// 直连那一次的结果：说了、该回到网页会话、或者被停掉。
    private enum DirectAttempt {
        case replied(String)
        case fallback
        case stopped
    }

    /// 这位账号成员要不要先走协议直连。
    private func shouldUseDirect(_ member: RoomMemberRef) -> Bool {
        guard let profile = member.account,
              RoomProtocolSpeaker.supportsProtocol(profile),
              sharedContext.usesDirect(member.id) else {
            return false
        }
        return true
    }

    /// 走协议直连；协议用不上时交给调用方回到网页会话。
    private func speakDirect(
        _ profile: MuseProfile,
        prompt: String,
        round: Int,
        replacing existingTurnID: UUID?
    ) async -> DirectAttempt {
        statusLine = "等「\(profile.name)」直连回答…"
        let member = RoomMemberRef.account(profile)
        let pendingID: UUID
        if let existingTurnID, turns.contains(where: { $0.id == existingTurnID }) {
            pendingID = existingTurnID
            updateTurn(existingTurnID, text: "", status: .sending)
        } else {
            pendingID = appendTurn(member: member, text: "", round: round, status: .sending)
        }
        let outcome = await RoomProtocolSpeaker.speak(
            profile: profile,
            prompt: promptWithAttachmentText(prompt, round: round),
            attachments: roundAttachments(round).map(\.uploadAttachment)
        )
        switch outcome {
        case .success(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                discardTurn(pendingID)
                return .fallback
            }
            guard !isRepeat(trimmed, from: member) else {
                updateTurn(pendingID, text: "（直接回复和上一条重复，已跳过）", status: .done)
                return .replied(trimmed)
            }
            updateTurn(pendingID, text: trimmed, status: .done)
            return .replied(trimmed)
        case .stopped:
            return .stopped
        case .needsAuth(let reason), .unavailable(let reason), .failed(let reason):
            // 协议这条路不通：把刚占的位子收回，改用网页会话，其他成员不受影响。
            discardTurn(pendingID)
            statusLine = "「\(profile.name)」直连用不上（\(reason)），改用网页会话"
            return .fallback
        case .awaitingApproval:
            discardTurn(pendingID)
            statusLine = "「\(profile.name)」的直连停在审批上，改用网页会话"
            return .fallback
        }
    }

    /// 收掉一条还没真正发出去的占位发言。
    private func discardTurn(_ id: UUID) {
        turns.removeAll { $0.id == id }
        if let threadID = activeThreadID {
            ChatHistoryDatabase.shared.deleteRoomTurn(id: id, threadID: threadID)
        }
    }

    /// 外部 AI：调用它自己的 OpenAI 兼容接口；失败只在记录里标出来。
    private func speakExternalAI(
        _ ai: RoomExternalAI,
        prompt: String,
        round: Int,
        replacing existingTurnID: UUID?
    ) async -> String? {
        statusLine = "等「\(ai.name)」回答…"
        let member = RoomMemberRef.ai(ai)
        let pendingID: UUID
        if let existingTurnID, turns.contains(where: { $0.id == existingTurnID }) {
            pendingID = existingTurnID
            updateTurn(existingTurnID, text: "", status: .sending)
        } else {
            pendingID = appendTurn(member: member, text: "", round: round, status: .sending)
        }
        guard let key = RoomAIStore.shared.apiKey(for: ai.id) else {
            updateTurn(pendingID, text: "（还没有填写这条外部 AI 的密钥）", status: .done)
            return nil
        }
        let images = roundAttachments(round).filter(\.isImage)
        let files = roundAttachments(round).filter { !$0.isImage }
        let basePrompt = promptWithAttachmentText(prompt, round: round)
        let replyPrompt = files.isEmpty
            ? basePrompt
            : basePrompt + "\n\n（这条消息还附了 \(files.count) 个文件："
                + files.map(\.filename).joined(separator: "、")
                + "。接口读不到文件内容，需要的话请对方贴文字。）"
        do {
            let reply = try await RoomAIClient.reply(
                member: ai,
                prompt: replyPrompt,
                images: ai.supportsVision ? images : [],
                key: key,
                tools: WebToolCatalog.tools(),
                askConfirmation: { [weak self] tool, detail in
                    guard let self else { return false }
                    return await self.askWebConfirmation(
                        memberName: ai.name,
                        tool: tool,
                        detail: detail
                    )
                },
                onStatus: { [weak self] line in
                    guard let self, !Task.isCancelled else { return }
                    self.statusLine = line
                }
            )
            guard !Task.isCancelled else {
                updateTurn(pendingID, text: "（已停止）", status: .done)
                return nil
            }
            updateTurn(pendingID, text: reply, status: .done)
            return reply
        } catch {
            guard !Task.isCancelled else {
                updateTurn(pendingID, text: "（已停止）", status: .done)
                return nil
            }
            updateTurn(pendingID, text: "（外部 AI 没有回答：\(error.localizedDescription)）", status: .done)
            return nil
        }
    }

    /// 渠道：按剩余额度挑一个可用账号，失败就冷却换下一个。
    private func speakViaChannel(
        prompt: String,
        round: Int,
        replacing existingTurnID: UUID?
    ) async -> String? {
        let pool = members.compactMap(\.account)
        var candidates = RoomChannelRouter.candidates(from: pool)
        guard !candidates.isEmpty else {
            let text = pool.isEmpty
                ? "（渠道没有可用账号）"
                : "（渠道里的账号都在冷却或需要重新登录）"
            if let existingTurnID {
                updateTurn(existingTurnID, text: text, status: .done)
            } else {
                appendTurn(member: .channel, text: text, round: round)
            }
            return nil
        }
        var pendingID: UUID?
        let effectivePrompt = promptWithAttachmentText(prompt, round: round)
        while !candidates.isEmpty {
            guard !Task.isCancelled else { return nil }
            let account = candidates.removeFirst()
            let member = RoomMemberRef.account(account)
            if let remaining = RoomChannelRouter.remainingPercent(account) {
                statusLine = "渠道选用「\(account.name)」（额度还剩 \(remaining)%）"
            } else {
                statusLine = "渠道选用「\(account.name)」"
            }
            if let existingTurnID, turns.contains(where: { $0.id == existingTurnID }) {
                pendingID = existingTurnID
                updateTurn(existingTurnID, text: "", status: .sending)
            } else {
                pendingID = appendTurn(member: member, text: "", round: round, status: .sending)
            }
            var reply: String?
            var stopped = false
            if sharedContext.usesDirect(account.id) {
                let outcome = await RoomProtocolSpeaker.speak(
                    profile: account,
                    prompt: effectivePrompt,
                    attachments: roundAttachments(round).map(\.uploadAttachment)
                )
                switch outcome {
                case .success(let text):
                    reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
                case .stopped:
                    stopped = Task.isCancelled
                case .needsAuth, .unavailable, .failed, .awaitingApproval:
                    reply = nil
                }
                if stopped { return nil }
                if reply == nil || reply?.isEmpty == true, !Task.isCancelled {
                    // 协议不通，回到这个账号的网页会话再试一次。
                    statusLine = "「\(account.name)」直连用不上，回到网页会话"
                    reply = await speakOnPage(
                        account,
                        prompt: effectivePrompt,
                        round: round,
                        replacing: pendingID,
                        silent: true
                    )
                }
            } else {
                reply = await speakOnPage(
                    account,
                    prompt: effectivePrompt,
                    round: round,
                    replacing: pendingID,
                    silent: true
                )
            }
            if let reply, !reply.isEmpty, !isRepeat(reply, from: member) {
                if let pendingID {
                    updateTurn(pendingID, text: reply, status: .done)
                }
                return reply
            }
            // 网页那条路已经在记录里写了具体原因时，就不要再换账号重来。
            if let pendingID,
               turns.first(where: { $0.id == pendingID })?.text.isEmpty == false {
                return nil
            }
            // 这个账号没答上来：收掉占位、冷却它，换下一个。
            if let pendingID {
                discardTurn(pendingID)
            }
            pendingID = nil
            RoomChannelRouter.coolDown(account.id)
            statusLine = "「\(account.name)」没答上来，换下一个账号"
        }
        let text = "（渠道里的账号都没答上来，先冷却一会儿）"
        if let existingTurnID {
            updateTurn(existingTurnID, text: text, status: .done)
        } else {
            appendTurn(member: .channel, text: text, round: round)
        }
        return nil
    }

    /// 在成员自己的网页会话里说一次。
    @discardableResult
    private func speakOnPage(
        _ profile: MuseProfile,
        prompt: String,
        round: Int,
        replacing existingTurnID: UUID?,
        silent: Bool = false
    ) async -> String? {
        let member = RoomMemberRef.account(profile)
        statusLine = "等「\(profile.name)」开口…"
        let page = MusePagePool.shared.page(for: profile)
        let basePrompt = promptWithAttachmentText(prompt, round: round)
        var text = basePrompt
        let roundFiles = roundAttachments(round)
        if !roundFiles.isEmpty {
            // 文件和图先放进页面，等它们上传完再打字，免得被当成好几条消息。
            var attachedCount = 0
            for file in roundFiles {
                if await MusePageSender.attach(file, in: page) {
                    attachedCount += 1
                    try? await Task.sleep(for: .milliseconds(900))
                }
                guard !Task.isCancelled else { return nil }
            }
            if attachedCount > 0 {
                try? await Task.sleep(for: .milliseconds(1500))
                let summary = roundFiles.prefix(6).map(\.filename).joined(separator: "、")
                text = "（这条消息附了 \(attachedCount) 个文件：\(summary)，请一起看）\n\n" + basePrompt
            } else {
                appendTurn(
                    member: member,
                    text: "（这个页面上没有文件输入框，这次只发了文字）",
                    round: round
                )
            }
        }
        let sent = await MusePageSender.send(text, in: page)
        guard !Task.isCancelled else { return nil }
        guard sent.didSend else {
            if silent { return nil }
            let notice = sent.status == "no-input" ? "（没能找到这个页面的输入框）" : "（消息没能发出去）"
            if let existingTurnID {
                updateTurn(existingTurnID, text: notice, status: .done)
            } else {
                appendTurn(member: member, text: notice, round: round)
            }
            return nil
        }
        let pendingID: UUID
        if let existingTurnID, turns.contains(where: { $0.id == existingTurnID }) {
            pendingID = existingTurnID
            updateTurn(existingTurnID, text: "", status: .sending)
        } else if silent, let last = turns.last, last.profileID == member.id, last.status == .sending {
            pendingID = last.id
        } else {
            pendingID = appendTurn(member: member, text: "", round: round, status: .sending)
        }
        let reply = await MusePageSender.waitForReply(in: page, baseline: sent.baseline, timeout: replyTimeout)
        guard !Task.isCancelled else { return nil }
        guard let reply, !reply.isEmpty else {
            updateTurn(pendingID, text: "（等不到回复）", status: .done)
            return nil
        }
        guard !isRepeat(reply, from: member) else {
            updateTurn(pendingID, text: "（这条回复和上一条重复，已跳过）", status: .done)
            return nil
        }
        updateTurn(pendingID, text: reply, status: .done)
        return reply
    }

    // MARK: - 提示词

    /// 第一轮把 PDF、docx、xlsx 附件里提取到的正文接在发给成员的话后面；
    /// 没有可提取的正文时原样返回。
    private func promptWithAttachmentText(_ prompt: String, round: Int) -> String {
        guard round <= 1, !attachmentPromptSection.isEmpty else { return prompt }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? attachmentPromptSection : trimmed + "\n\n" + attachmentPromptSection
    }

    /// 这一轮要送的附件：只在第一轮送一次，后面不再重复上传。
    private func roundAttachments(_ round: Int) -> [RoomAttachment] {
        guard round <= 1 else { return [] }
        return attachments
    }

    /// 这位成员的角色说明：技能／手写角色，加上绑定的 Cue 角色。
    ///
    /// 只拼进发给它的提示里，不写回账号，也不改账号里选中的 Agent。
    private func roleGuidance(for speakerID: UUID) -> String {
        guard let role = sharedContext.role(for: speakerID) else { return "" }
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
    private func contextBlock(_ context: [RoomTurn], for speaker: UUID? = nil) -> String {
        var visible = context.filter { !sharedContext.isHidden($0.id) }
        if !sharedContext.sharesContext, let speaker {
            visible = visible.filter { $0.profileID == speaker }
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
        speaker: RoomMemberRef,
        context: [RoomTurn],
        parallel: Bool = false,
        note: String? = nil
    ) -> String {
        let role = roleGuidance(for: speaker.id)
        let conclusions = sharedContext.conclusions.trimmingCharacters(in: .whitespacesAndNewlines)
        let carried = conclusions.isEmpty ? "" : "之前的结论（续聊时沿用）：\n\(conclusions)\n\n"
        if context.isEmpty {
            let extra = note.map { "\n\($0)" } ?? ""
            return """
            \(role)【多 AI 群聊】议题：\(topic)

            \(carried)请你先就这个议题给出自己的看法，尽量具体，可以直接给结论。\(extra)
            """
        }
        let block = contextBlock(context, for: speaker.id)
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

    private func prompt(topic: String, round: Int, speaker: RoomMemberRef, parallel: Bool = false) -> String {
        continuationPrompt(
            topic: topic,
            round: round,
            speaker: speaker,
            context: turns,
            parallel: parallel
        )
    }

    /// 评审流第一段：各自写初稿，故意不参考别人这一轮的说法。
    private func draftPrompt(topic: String, round: Int, speaker: RoomMemberRef) -> String {
        let role = roleGuidance(for: speaker.id)
        let block = contextBlock(turns, for: speaker.id)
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
        speaker: RoomMemberRef
    ) -> String {
        let role = roleGuidance(for: speaker.id)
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
        speaker: RoomMemberRef
    ) -> String {
        let role = roleGuidance(for: speaker.id)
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
        speaker: RoomMemberRef,
        members: [RoomMemberRef]
    ) -> String {
        let roster = members.map { $0.name }.joined(separator: "、")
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
    private func hostPrompt(topic: String, message: String, speaker: RoomMemberRef? = nil) -> String {
        let role = speaker.map { roleGuidance(for: $0.id) } ?? ""
        let block = contextBlock(turns, for: speaker?.id)
        let context = block.isEmpty ? "" : "\(block)\n\n"
        return """
        \(role)【多 AI 群聊】议题：\(topic)

        \(context)主持人说：\(message)

        请针对这条内容回答。不要重复之前已经说过的结论。
        """
    }

    /// 同一个人连续两次说同样的话没有意义，直接跳过。
    private func isRepeat(_ text: String, from member: RoomMemberRef) -> Bool {
        turns.contains { $0.profileID == member.id && $0.text == text }
    }

    @discardableResult
    private func appendTurn(
        member: RoomMemberRef,
        text: String,
        round: Int,
        status: RoomTurnStatus = .done
    ) -> UUID {
        let turn = RoomTurn(
            profileID: member.id,
            name: member.name,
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
