import Combine
import CryptoKit
import Foundation
import SQLite3

extension Notification.Name {
    /// 某个账号在本机从「没有直连对话记录」变成「有」或反过来时发出，
    /// 让账号列表刷新，不必为每条流式消息的存储都把整页重算一遍。
    static let directChatPresenceChanged = Notification.Name(
        "muse-accounts:ios:direct-chat-presence-changed"
    )
}

/// 直连会话读到的一页本地记录：消息按时间从旧到新，可以再往前翻。
struct DirectHistoryPage {
    let messages: [DirectChatMessage]
    let oldestSeq: Int?
    let hasOlder: Bool
}

/// 翻页时要用的位置：最早一条的 seq 和还有没有更早的。
struct DirectHistoryState {
    let oldestSeq: Int?
    let hasOlder: Bool
}

/// 一个保存过的群聊话题，用来在设置页里回到上次的记录。
struct RoomThreadSummary: Identifiable, Equatable {
    let id: UUID
    let topic: String
    let updatedAt: Date
    let turnCount: Int

    var displayTitle: String {
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名群聊" : trimmed
    }
}

/// 群聊读到的一页本地记录。
struct RoomHistoryPage {
    let turns: [RoomTurn]
    let oldestSeq: Int?
    let hasOlder: Bool
}

/// 直连对话与群聊的本地聊天记录：只存在这台手机上的 SQLite（WAL），
/// 不写进账号资料，也不上传。
@MainActor
final class ChatHistoryDatabase: ObservableObject {
    static let shared = ChatHistoryDatabase()
    /// 打开会话/启动时保留的最近消息条数。
    static let hotWindow = 60
    /// 往回翻一页的条数。
    static let pageSize = 40

    private let db: OpaquePointer?

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private init() {
        var handle: OpaquePointer?
        if let url = Self.resolveDatabaseURL() {
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
            if sqlite3_open_v2(url.path, &handle, flags, nil) != SQLITE_OK {
                if let handle { sqlite3_close(handle) }
                handle = nil
            }
        }
        self.db = handle
        guard db != nil else { return }
        sqlite3_busy_timeout(db, 2000)
        execute("PRAGMA journal_mode=WAL")
        execute("PRAGMA synchronous=NORMAL")
        createSchema()
        markInterruptedSends()
    }

    private static func resolveDatabaseURL() -> URL? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        let folder = base.appendingPathComponent("MuseAccounts", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true
            )
        } catch {
            return nil
        }
        return folder.appendingPathComponent("chat-history.sqlite3")
    }

    /// 把任意一段文字稳定地换成一个 UUID，远端历史重读时 id 不变，就能覆盖同一条。
    nonisolated static func stableID(_ seed: String) -> UUID {
        let digest = SHA256.hash(data: Data(seed.utf8))
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, byte) in digest.enumerated() where index < 16 {
            bytes[index] = byte
        }
        return bytes.withUnsafeBufferPointer { buffer in
            NSUUID(uuidBytes: buffer.baseAddress) as UUID
        }
    }

    private func createSchema() {
        execute("""
        CREATE TABLE IF NOT EXISTS direct_messages (
            id TEXT PRIMARY KEY,
            profile_id TEXT NOT NULL,
            thread_key TEXT NOT NULL,
            role TEXT NOT NULL,
            text TEXT NOT NULL,
            status TEXT NOT NULL,
            error_message TEXT,
            payload TEXT NOT NULL DEFAULT '{}',
            seq INTEGER NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        )
        """)
        execute("""
        CREATE INDEX IF NOT EXISTS direct_messages_scope_seq
        ON direct_messages(profile_id, thread_key, seq)
        """)
        execute("""
        CREATE TABLE IF NOT EXISTS room_threads (
            id TEXT PRIMARY KEY,
            topic TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        )
        """)
        execute("""
        CREATE TABLE IF NOT EXISTS room_messages (
            id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL,
            profile_id TEXT NOT NULL,
            name TEXT NOT NULL,
            text TEXT NOT NULL,
            round INTEGER NOT NULL,
            status TEXT NOT NULL DEFAULT 'done',
            seq INTEGER NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        )
        """)
        execute("""
        CREATE INDEX IF NOT EXISTS room_messages_thread_seq
        ON room_messages(thread_id, seq)
        """)
        execute("""
        CREATE INDEX IF NOT EXISTS room_threads_updated
        ON room_threads(updated_at)
        """)
    }

    /// 上次没说完就退出的消息：标成「未确认」，下次打开时能看到并决定要不要重试。
    private func markInterruptedSends() {
        let now = Date().timeIntervalSince1970
        prepare("""
        UPDATE direct_messages
        SET status = 'unconfirmed', updated_at = ?
        WHERE status IN ('sending', 'streaming', 'waitingApproval')
        """) { statement in
            bindDouble(statement, 1, now)
            step(statement)
        }
        prepare("""
        UPDATE room_messages
        SET status = 'unconfirmed', updated_at = ?
        WHERE status = 'sending'
        """) { statement in
            bindDouble(statement, 1, now)
            step(statement)
        }
    }

    // MARK: - 直连对话

    func recentDirectMessages(
        profileID: UUID,
        threadKey: String,
        limit: Int = ChatHistoryDatabase.hotWindow
    ) -> DirectHistoryPage {
        fetchDirectMessages(
            profileID: profileID,
            threadKey: threadKey,
            beforeSeq: nil,
            limit: limit
        )
    }

    func olderDirectMessages(
        profileID: UUID,
        threadKey: String,
        beforeSeq: Int,
        limit: Int = ChatHistoryDatabase.pageSize
    ) -> DirectHistoryPage {
        fetchDirectMessages(
            profileID: profileID,
            threadKey: threadKey,
            beforeSeq: beforeSeq,
            limit: limit
        )
    }

    private func fetchDirectMessages(
        profileID: UUID,
        threadKey: String,
        beforeSeq: Int?,
        limit: Int
    ) -> DirectHistoryPage {
        guard db != nil else {
            return DirectHistoryPage(messages: [], oldestSeq: nil, hasOlder: false)
        }
        let size = max(1, limit)
        var rows: [(message: DirectChatMessage, seq: Int)] = []
        let sql: String
        if beforeSeq == nil {
            sql = """
            SELECT id, role, text, status, error_message, payload, seq
            FROM direct_messages
            WHERE profile_id = ? AND thread_key = ?
            ORDER BY seq DESC
            LIMIT ?
            """
        } else {
            sql = """
            SELECT id, role, text, status, error_message, payload, seq
            FROM direct_messages
            WHERE profile_id = ? AND thread_key = ? AND seq < ?
            ORDER BY seq DESC
            LIMIT ?
            """
        }
        prepare(sql) { statement in
            bindText(statement, 1, profileID.uuidString)
            bindText(statement, 2, threadKey)
            if let beforeSeq {
                bindInt(statement, 3, beforeSeq)
                bindInt(statement, 4, size + 1)
            } else {
                bindInt(statement, 3, size + 1)
            }
            while step(statement) {
                let seq = Int(sqlite3_column_int64(statement, 6))
                if let message = directMessage(from: statement) {
                    rows.append((message: message, seq: seq))
                }
            }
        }
        let keptCount = min(size, rows.count)
        let kept = rows.prefix(keptCount)
        return DirectHistoryPage(
            messages: kept.reversed().map(\.message),
            oldestSeq: kept.last?.seq,
            hasOlder: rows.count > size
        )
    }

    /// 已载入的最早一条的 seq，以及它前面还有没有更早的。
    func directHistoryState(
        profileID: UUID,
        threadKey: String,
        firstMessageID: UUID?
    ) -> DirectHistoryState {
        guard db != nil, let firstMessageID else {
            return DirectHistoryState(oldestSeq: nil, hasOlder: false)
        }
        var oldestSeq: Int?
        prepare("""
        SELECT seq FROM direct_messages
        WHERE id = ? AND profile_id = ? AND thread_key = ?
        LIMIT 1
        """) { statement in
            bindText(statement, 1, firstMessageID.uuidString)
            bindText(statement, 2, profileID.uuidString)
            bindText(statement, 3, threadKey)
            if step(statement) {
                oldestSeq = Int(sqlite3_column_int64(statement, 0))
            }
        }
        guard let oldestSeq else {
            return DirectHistoryState(oldestSeq: nil, hasOlder: false)
        }
        var hasOlder = false
        prepare("""
        SELECT 1 FROM direct_messages
        WHERE profile_id = ? AND thread_key = ? AND seq < ?
        LIMIT 1
        """) { statement in
            bindText(statement, 1, profileID.uuidString)
            bindText(statement, 2, threadKey)
            bindInt(statement, 3, oldestSeq)
            if step(statement) { hasOlder = true }
        }
        return DirectHistoryState(oldestSeq: oldestSeq, hasOlder: hasOlder)
    }

    /// 这个账号这一条会话在本机保存的消息条数，清空前用来提示会删掉多少条。
    func directMessageCount(profileID: UUID, threadKey: String) -> Int {
        guard db != nil else { return 0 }
        var count = 0
        prepare("""
        SELECT COUNT(*) FROM direct_messages
        WHERE profile_id = ? AND thread_key = ?
        """) { statement in
            bindText(statement, 1, profileID.uuidString)
            bindText(statement, 2, threadKey)
            if step(statement) {
                count = Int(sqlite3_column_int64(statement, 0))
            }
        }
        return count
    }

    /// 本机一共保存了多少条直连对话消息，给设置页显示用。
    var totalDirectMessageCount: Int {
        guard db != nil else { return 0 }
        var count = 0
        prepare("SELECT COUNT(*) FROM direct_messages") { statement in
            if step(statement) {
                count = Int(sqlite3_column_int64(statement, 0))
            }
        }
        return count
    }

    /// 本机有多少个账号保存了直连对话消息，给设置页显示用。
    var directMessageAccountCount: Int {
        guard db != nil else { return 0 }
        var count = 0
        prepare("SELECT COUNT(DISTINCT profile_id) FROM direct_messages") { statement in
            if step(statement) {
                count = Int(sqlite3_column_int64(statement, 0))
            }
        }
        return count
    }

    /// 这个账号在本机保存的全部直连对话消息，按会话分组、每条会话里按先后顺序排好，
    /// 只读不改，供设置页导出用。
    func allDirectMessages(profileID: UUID) -> [DirectChatMessage] {
        guard db != nil else { return [] }
        var messages: [DirectChatMessage] = []
        prepare("""
        SELECT id, role, text, status, error_message, payload, seq
        FROM direct_messages
        WHERE profile_id = ?
        ORDER BY thread_key ASC, seq ASC
        """) { statement in
            bindText(statement, 1, profileID.uuidString)
            while step(statement) {
                if let message = directMessage(from: statement) {
                    messages.append(message)
                }
            }
        }
        return messages
    }

    /// 只删掉这个账号这一条会话在本机保存的消息，返回删掉的条数；
    /// 其他账号、其他会话和已经保存的附件文件都不动。
    @discardableResult
    func clearDirectMessages(profileID: UUID, threadKey: String) -> Int {
        guard db != nil else { return 0 }
        prepare("""
        DELETE FROM direct_messages
        WHERE profile_id = ? AND thread_key = ?
        """) { statement in
            bindText(statement, 1, profileID.uuidString)
            bindText(statement, 2, threadKey)
            step(statement)
        }
        let removed = Int(sqlite3_changes(db))
        if removed > 0 {
            objectWillChange.send()
            notifyDirectPresenceChanged()
        }
        return removed
    }

    /// 这个账号有没有在本机保存过任何直连对话消息。
    func hasDirectMessages(profileID: UUID) -> Bool {
        guard db != nil else { return false }
        var found = false
        prepare("""
        SELECT 1 FROM direct_messages
        WHERE profile_id = ?
        LIMIT 1
        """) { statement in
            bindText(statement, 1, profileID.uuidString)
            if step(statement) { found = true }
        }
        return found
    }

    /// 这些账号里有多少个在本机保存了直连对话消息。
    func accountsWithDirectMessagesCount(in profileIDs: Set<UUID>) -> Int {
        guard db != nil, !profileIDs.isEmpty else { return 0 }
        return profileIDs.filter { hasDirectMessages(profileID: $0) }.count
    }

    /// 只删掉这个账号所有会话在本机保存的直连对话消息，返回删掉的条数；
    /// 其他账号、已保存的附件文件和账号资料都不动。
    @discardableResult
    func clearDirectMessages(profileID: UUID) -> Int {
        guard db != nil else { return 0 }
        prepare("""
        DELETE FROM direct_messages
        WHERE profile_id = ?
        """) { statement in
            bindText(statement, 1, profileID.uuidString)
            step(statement)
        }
        let removed = Int(sqlite3_changes(db))
        if removed > 0 {
            objectWillChange.send()
            notifyDirectPresenceChanged()
        }
        return removed
    }

    /// 只删掉本机全部账号保存的直连对话消息，返回删掉的条数；
    /// 其他资料、已保存的附件文件和已有设置都不动。
    @discardableResult
    func clearAllDirectMessages() -> Int {
        guard db != nil else { return 0 }
        prepare("DELETE FROM direct_messages") { statement in
            step(statement)
        }
        let removed = Int(sqlite3_changes(db))
        if removed > 0 {
            objectWillChange.send()
            notifyDirectPresenceChanged()
        }
        return removed
    }

    /// 只删掉这个账号这一段对话里比保留条数更早的多余消息，保留最近的 limit 条；
    /// 其他账号、其他对话和已经保存的附件文件都不动。
    @discardableResult
    func trimDirectMessages(profileID: UUID, threadKey: String, keeping limit: Int) -> Int {
        let deleted = trimDirectMessages(
            profileIDText: profileID.uuidString,
            threadKey: threadKey,
            keeping: limit
        )
        if deleted > 0 {
            objectWillChange.send()
        }
        return deleted
    }

    /// 只删掉每个账号每条对话里比保留条数更早的多余消息，各自保留最近的 limit 条。
    @discardableResult
    func trimDirectMessages(keeping limit: Int) -> Int {
        guard db != nil, limit > 0 else { return 0 }
        var scopes: [(profileID: String, threadKey: String)] = []
        prepare("""
        SELECT DISTINCT profile_id, thread_key FROM direct_messages
        """) { statement in
            while step(statement) {
                if let profileID = columnText(statement, 0),
                   let threadKey = columnText(statement, 1) {
                    scopes.append((profileID: profileID, threadKey: threadKey))
                }
            }
        }
        var deleted = 0
        for scope in scopes {
            deleted += trimDirectMessages(
                profileIDText: scope.profileID,
                threadKey: scope.threadKey,
                keeping: limit
            )
        }
        if deleted > 0 {
            objectWillChange.send()
        }
        return deleted
    }

    @discardableResult
    private func trimDirectMessages(
        profileIDText: String,
        threadKey: String,
        keeping limit: Int
    ) -> Int {
        guard db != nil, limit > 0 else { return 0 }
        var deleted = 0
        prepare("""
        DELETE FROM direct_messages
        WHERE profile_id = ? AND thread_key = ?
          AND id NOT IN (
              SELECT id FROM direct_messages
              WHERE profile_id = ? AND thread_key = ?
              ORDER BY seq DESC
              LIMIT ?
          )
        """) { statement in
            bindText(statement, 1, profileIDText)
            bindText(statement, 2, threadKey)
            bindText(statement, 3, profileIDText)
            bindText(statement, 4, threadKey)
            bindInt(statement, 5, limit)
            step(statement)
            deleted = Int(sqlite3_changes(db))
        }
        return deleted
    }

    /// 只写变了的那几条：内容和状态都没变时 SQLite 不会真的更新这一行。
    func upsertDirectMessages(
        _ messages: [DirectChatMessage],
        profileID: UUID,
        threadKey: String
    ) {
        guard db != nil, !messages.isEmpty else { return }
        let hadDirectMessages = hasDirectMessages(profileID: profileID)
        let sql = """
        INSERT INTO direct_messages
            (id, profile_id, thread_key, role, text, status, error_message,
             payload, seq, created_at, updated_at)
        VALUES
            (?, ?, ?, ?, ?, ?, ?, ?,
             (SELECT COALESCE(MAX(seq), 0) + 1 FROM direct_messages
              WHERE profile_id = ? AND thread_key = ?),
             ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            role = excluded.role,
            text = excluded.text,
            status = excluded.status,
            error_message = excluded.error_message,
            payload = excluded.payload,
            updated_at = excluded.updated_at
        WHERE direct_messages.role IS NOT excluded.role
           OR direct_messages.text IS NOT excluded.text
           OR direct_messages.status IS NOT excluded.status
           OR direct_messages.error_message IS NOT excluded.error_message
           OR direct_messages.payload IS NOT excluded.payload
        """
        let now = Date().timeIntervalSince1970
        var changed = 0
        inTransaction {
            for message in messages {
                let payload = directPayloadJSON(
                    approvals: message.approvals,
                    media: message.media,
                    quote: message.quote
                )
                prepare(sql) { statement in
                    bindText(statement, 1, message.id.uuidString)
                    bindText(statement, 2, profileID.uuidString)
                    bindText(statement, 3, threadKey)
                    bindText(statement, 4, message.role == .user ? "user" : "assistant")
                    bindText(statement, 5, message.text)
                    bindText(statement, 6, directStatusRaw(message.status))
                    bindText(statement, 7, message.errorMessage)
                    bindText(statement, 8, payload)
                    bindText(statement, 9, profileID.uuidString)
                    bindText(statement, 10, threadKey)
                    bindDouble(statement, 11, now)
                    bindDouble(statement, 12, now)
                    step(statement)
                    changed += Int(sqlite3_changes(db))
                }
            }
        }
        // 存完新消息后只按保留条数清掉更早的多余记录；最近消息、附件文件、资料和会话都不动。
        if let limit = DirectHistoryRetention.current.limit {
            changed += trimDirectMessages(
                profileIDText: profileID.uuidString,
                threadKey: threadKey,
                keeping: limit
            )
        }
        if changed > 0 {
            objectWillChange.send()
            if !hadDirectMessages {
                notifyDirectPresenceChanged()
            }
        }
    }

    /// 账号列表只关心「有没有直连对话记录」，流式消息的增改不必让整个列表重算。
    private func notifyDirectPresenceChanged() {
        NotificationCenter.default.post(name: .directChatPresenceChanged, object: nil)
    }

    private func directMessage(from statement: OpaquePointer) -> DirectChatMessage? {
        guard let idText = columnText(statement, 0),
              let id = UUID(uuidString: idText) else {
            return nil
        }
        let role: DirectChatRole = columnText(statement, 1) == "user" ? .user : .assistant
        let text = columnText(statement, 2) ?? ""
        let status = directStatus(from: columnText(statement, 3))
        let errorMessage = columnText(statement, 4)
        let payloadText = columnText(statement, 5) ?? "{}"
        var approvals: [DirectChatApproval] = []
        var media: [MuseChatMediaItem] = []
        var quote: DirectChatQuote?
        if let data = payloadText.data(using: .utf8),
           let payload = try? JSONDecoder().decode(DirectPayload.self, from: data) {
            approvals = payload.approvals.map(\.model)
            media = payload.media.map(\.model)
            quote = payload.quote?.model
        }
        if status == .unconfirmed {
            // 上次卡在等待批准时中断的，重新打开后已经没法再点这张卡片了。
            approvals = approvals.map { approval in
                var updated = approval
                switch updated.state {
                case .waiting, .submitting:
                    updated.state = .cancelled
                default:
                    break
                }
                return updated
            }
        }
        return DirectChatMessage(
            id: id,
            role: role,
            text: text,
            status: status,
            errorMessage: errorMessage,
            approvals: approvals,
            media: media,
            quote: quote
        )
    }

    private func directStatusRaw(_ status: DirectChatStatus) -> String {
        switch status {
        case .sending:
            return "sending"
        case .streaming:
            return "streaming"
        case .waitingApproval:
            return "waitingApproval"
        case .done:
            return "done"
        case .stopped:
            return "stopped"
        case .failed:
            return "failed"
        case .unconfirmed:
            return "unconfirmed"
        }
    }

    private func directStatus(from raw: String?) -> DirectChatStatus {
        switch raw {
        case "sending":
            return .sending
        case "streaming":
            return .streaming
        case "waitingApproval":
            return .waitingApproval
        case "stopped":
            return .stopped
        case "failed":
            return .failed
        case "unconfirmed":
            return .unconfirmed
        default:
            return .done
        }
    }

    private func directPayloadJSON(
        approvals: [DirectChatApproval],
        media: [MuseChatMediaItem],
        quote: DirectChatQuote?
    ) -> String {
        let payload = DirectPayload(
            approvals: approvals.map { StoredApproval($0) },
            media: media.map { StoredMedia($0) },
            quote: quote.map { StoredQuote($0) }
        )
        guard let data = try? JSONEncoder().encode(payload),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    // MARK: - 群聊

    func createRoomThread(id: UUID, topic: String) {
        guard db != nil else { return }
        let now = Date().timeIntervalSince1970
        prepare("""
        INSERT INTO room_threads (id, topic, created_at, updated_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            topic = excluded.topic,
            updated_at = excluded.updated_at
        WHERE room_threads.topic IS NOT excluded.topic
        """) { statement in
            bindText(statement, 1, id.uuidString)
            bindText(statement, 2, topic)
            bindDouble(statement, 3, now)
            bindDouble(statement, 4, now)
            step(statement)
        }
    }

    func roomThreadTopic(id: UUID) -> String? {
        guard db != nil else { return nil }
        var topic: String?
        prepare("SELECT topic FROM room_threads WHERE id = ? LIMIT 1") { statement in
            bindText(statement, 1, id.uuidString)
            if step(statement) {
                topic = columnText(statement, 0) ?? ""
            }
        }
        return topic
    }

    /// 这条群聊的全部发言，按时间从旧到新；导出 Markdown 时用。
    func allRoomTurns(threadID: UUID) -> [RoomTurn]? {
        guard db != nil else { return nil }
        var rows: [(turn: RoomTurn, seq: Int)] = []
        prepare("""
        SELECT id, profile_id, name, text, round, status, seq, created_at
        FROM room_messages
        WHERE thread_id = ?
        ORDER BY seq ASC
        """) { statement in
            bindText(statement, 1, threadID.uuidString)
            while step(statement) {
                if let row = roomTurn(from: statement) {
                    rows.append(row)
                }
            }
        }
        return rows.map(\.turn)
    }

    /// 这条群聊里出现过的成员，用来在重新打开时恢复选中的账号。
    func roomThreadProfileIDs(threadID: UUID) -> [UUID] {
        guard db != nil else { return [] }
        var result: [UUID] = []
        prepare("""
        SELECT DISTINCT profile_id FROM room_messages
        WHERE thread_id = ?
        """) { statement in
            bindText(statement, 1, threadID.uuidString)
            while step(statement) {
                guard let text = columnText(statement, 0),
                      let id = UUID(uuidString: text) else { continue }
                result.append(id)
            }
        }
        return result
    }

    /// 保存过的群聊话题：按最近更新排，至少有一条发言才列出来。
    func roomThreadSummaries(limit: Int = 20) -> [RoomThreadSummary] {
        guard db != nil else { return [] }
        var result: [RoomThreadSummary] = []
        prepare("""
        SELECT t.id, t.topic, t.updated_at, COUNT(m.id)
        FROM room_threads t
        LEFT JOIN room_messages m ON m.thread_id = t.id
        GROUP BY t.id
        HAVING COUNT(m.id) > 0
        ORDER BY t.updated_at DESC
        LIMIT ?
        """) { statement in
            bindInt(statement, 1, max(1, limit))
            while step(statement) {
                guard let idText = columnText(statement, 0),
                      let id = UUID(uuidString: idText) else { continue }
                let topic = columnText(statement, 1) ?? ""
                let updatedAt = Date(
                    timeIntervalSince1970: sqlite3_column_double(statement, 2)
                )
                let count = Int(sqlite3_column_int64(statement, 3))
                result.append(
                    RoomThreadSummary(
                        id: id,
                        topic: topic,
                        updatedAt: updatedAt,
                        turnCount: count
                    )
                )
            }
        }
        return result
    }

    func recentRoomTurns(
        threadID: UUID,
        limit: Int = ChatHistoryDatabase.hotWindow
    ) -> RoomHistoryPage {
        fetchRoomTurns(threadID: threadID, beforeSeq: nil, limit: limit)
    }

    func olderRoomTurns(
        threadID: UUID,
        beforeSeq: Int,
        limit: Int = ChatHistoryDatabase.pageSize
    ) -> RoomHistoryPage {
        fetchRoomTurns(threadID: threadID, beforeSeq: beforeSeq, limit: limit)
    }

    private func fetchRoomTurns(
        threadID: UUID,
        beforeSeq: Int?,
        limit: Int
    ) -> RoomHistoryPage {
        guard db != nil else {
            return RoomHistoryPage(turns: [], oldestSeq: nil, hasOlder: false)
        }
        let size = max(1, limit)
        var rows: [(turn: RoomTurn, seq: Int)] = []
        let sql: String
        if beforeSeq == nil {
            sql = """
            SELECT id, profile_id, name, text, round, status, seq, created_at
            FROM room_messages
            WHERE thread_id = ?
            ORDER BY seq DESC
            LIMIT ?
            """
        } else {
            sql = """
            SELECT id, profile_id, name, text, round, status, seq, created_at
            FROM room_messages
            WHERE thread_id = ? AND seq < ?
            ORDER BY seq DESC
            LIMIT ?
            """
        }
        prepare(sql) { statement in
            bindText(statement, 1, threadID.uuidString)
            if let beforeSeq {
                bindInt(statement, 2, beforeSeq)
                bindInt(statement, 3, size + 1)
            } else {
                bindInt(statement, 2, size + 1)
            }
            while step(statement) {
                if let row = roomTurn(from: statement) {
                    rows.append(row)
                }
            }
        }
        let keptCount = min(size, rows.count)
        let kept = rows.prefix(keptCount)
        return RoomHistoryPage(
            turns: kept.reversed().map(\.turn),
            oldestSeq: kept.last?.seq,
            hasOlder: rows.count > size
        )
    }

    func roomHistoryState(
        threadID: UUID,
        firstTurnID: UUID?
    ) -> DirectHistoryState {
        guard db != nil, let firstTurnID else {
            return DirectHistoryState(oldestSeq: nil, hasOlder: false)
        }
        var oldestSeq: Int?
        prepare("""
        SELECT seq FROM room_messages
        WHERE id = ? AND thread_id = ?
        LIMIT 1
        """) { statement in
            bindText(statement, 1, firstTurnID.uuidString)
            bindText(statement, 2, threadID.uuidString)
            if step(statement) {
                oldestSeq = Int(sqlite3_column_int64(statement, 0))
            }
        }
        guard let oldestSeq else {
            return DirectHistoryState(oldestSeq: nil, hasOlder: false)
        }
        var hasOlder = false
        prepare("""
        SELECT 1 FROM room_messages
        WHERE thread_id = ? AND seq < ?
        LIMIT 1
        """) { statement in
            bindText(statement, 1, threadID.uuidString)
            bindInt(statement, 2, oldestSeq)
            if step(statement) { hasOlder = true }
        }
        return DirectHistoryState(oldestSeq: oldestSeq, hasOlder: hasOlder)
    }

    func upsertRoomTurns(_ turns: [RoomTurn], threadID: UUID) {
        guard db != nil, !turns.isEmpty else { return }
        let sql = """
        INSERT INTO room_messages
            (id, thread_id, profile_id, name, text, round, status,
             seq, created_at, updated_at)
        VALUES
            (?, ?, ?, ?, ?, ?, ?,
             (SELECT COALESCE(MAX(seq), 0) + 1 FROM room_messages
              WHERE thread_id = ?),
             ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            text = excluded.text,
            round = excluded.round,
            status = excluded.status,
            updated_at = excluded.updated_at
        WHERE room_messages.name IS NOT excluded.name
           OR room_messages.text IS NOT excluded.text
           OR room_messages.round IS NOT excluded.round
           OR room_messages.status IS NOT excluded.status
        """
        let now = Date().timeIntervalSince1970
        inTransaction {
            for turn in turns {
                prepare(sql) { statement in
                    bindText(statement, 1, turn.id.uuidString)
                    bindText(statement, 2, threadID.uuidString)
                    bindText(statement, 3, turn.profileID.uuidString)
                    bindText(statement, 4, turn.name)
                    bindText(statement, 5, turn.text)
                    bindInt(statement, 6, turn.round)
                    bindText(statement, 7, turn.status.rawValue)
                    bindText(statement, 8, threadID.uuidString)
                    bindDouble(statement, 9, turn.at.timeIntervalSince1970)
                    bindDouble(statement, 10, now)
                    step(statement)
                }
            }
            prepare("UPDATE room_threads SET updated_at = ? WHERE id = ?") { statement in
                bindDouble(statement, 1, now)
                bindText(statement, 2, threadID.uuidString)
                step(statement)
            }
        }
    }

    /// 收掉一条还没真正发出去的占位发言（协议用不上、改走网页时）。
    func deleteRoomTurn(id: UUID, threadID: UUID) {
        guard db != nil else { return }
        prepare("DELETE FROM room_messages WHERE id = ? AND thread_id = ?") { statement in
            bindText(statement, 1, id.uuidString)
            bindText(statement, 2, threadID.uuidString)
            step(statement)
        }
    }

    private func roomTurn(from statement: OpaquePointer) -> (turn: RoomTurn, seq: Int)? {
        guard let idText = columnText(statement, 0),
              let id = UUID(uuidString: idText),
              let profileText = columnText(statement, 1),
              let profileID = UUID(uuidString: profileText) else {
            return nil
        }
        let name = columnText(statement, 2) ?? ""
        let text = columnText(statement, 3) ?? ""
        let round = Int(sqlite3_column_int64(statement, 4))
        let status = RoomTurnStatus(rawValue: columnText(statement, 5) ?? "") ?? .done
        let seq = Int(sqlite3_column_int64(statement, 6))
        let at = Date(timeIntervalSince1970: sqlite3_column_double(statement, 7))
        let turn = RoomTurn(
            id: id,
            profileID: profileID,
            name: name,
            text: text,
            round: round,
            at: at,
            status: status
        )
        return (turn: turn, seq: seq)
    }

    // MARK: - SQLite 小工具

    private func execute(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func inTransaction(_ body: () -> Void) {
        guard db != nil else { return }
        execute("BEGIN IMMEDIATE")
        body()
        execute("COMMIT")
    }

    private func prepare(_ sql: String, _ body: (OpaquePointer) -> Void) {
        guard let db else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            return
        }
        defer { sqlite3_finalize(statement) }
        body(statement)
    }

    @discardableResult
    private func step(_ statement: OpaquePointer) -> Bool {
        sqlite3_step(statement) == SQLITE_ROW
    }

    private func bindText(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func bindInt(_ statement: OpaquePointer, _ index: Int32, _ value: Int) {
        sqlite3_bind_int64(statement, index, Int64(value))
    }

    private func bindDouble(_ statement: OpaquePointer, _ index: Int32, _ value: Double) {
        sqlite3_bind_double(statement, index, value)
    }

    private func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index) else {
            return nil
        }
        return String(cString: pointer)
    }
}

// MARK: - 存在 payload 里的审批卡片与附件

private struct StoredQuote: Codable, Equatable {
    var role: String
    var text: String

    init(_ quote: DirectChatQuote) {
        self.role = quote.role == .user ? "user" : "assistant"
        self.text = quote.text
    }

    var model: DirectChatQuote? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return DirectChatQuote(
            role: role == "user" ? .user : .assistant,
            text: trimmed
        )
    }
}

private struct DirectPayload: Codable {
    var approvals: [StoredApproval]
    var media: [StoredMedia]
    var quote: StoredQuote?

    init(
        approvals: [StoredApproval] = [],
        media: [StoredMedia] = [],
        quote: StoredQuote? = nil
    ) {
        self.approvals = approvals
        self.media = media
        self.quote = quote
    }

    private enum CodingKeys: String, CodingKey {
        case approvals
        case media
        case quote
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        approvals = try container.decodeIfPresent([StoredApproval].self, forKey: .approvals) ?? []
        media = try container.decodeIfPresent([StoredMedia].self, forKey: .media) ?? []
        quote = try container.decodeIfPresent(StoredQuote.self, forKey: .quote)
    }
}

private struct StoredOption: Codable, Equatable {
    var label: String
    var decision: String
    var destructive: Bool

    init(_ option: MuseApprovalOption) {
        self.label = option.label
        self.decision = option.decision
        self.destructive = option.destructive
    }

    var model: MuseApprovalOption {
        MuseApprovalOption(
            label: label,
            decision: decision,
            destructive: destructive
        )
    }
}

private enum StoredApprovalState: Codable, Equatable {
    case waiting
    case submitting(StoredOption)
    case autoApproved(StoredOption, round: Int)
    case resolved(StoredOption)
    case cancelled
}

private struct StoredApproval: Codable {
    var approvalID: String
    var summary: String
    var displayHint: String?
    var allowAlwaysScope: String?
    var messageRevision: Int?
    var options: [StoredOption]
    var state: StoredApprovalState

    init(_ approval: DirectChatApproval) {
        self.approvalID = approval.approvalID
        self.summary = approval.summary
        self.displayHint = approval.displayHint
        self.allowAlwaysScope = approval.allowAlwaysScope
        self.messageRevision = approval.messageRevision
        self.options = approval.options.map { StoredOption($0) }
        switch approval.state {
        case .waiting:
            self.state = .waiting
        case .submitting(let option):
            self.state = .submitting(StoredOption(option))
        case .autoApproved(let option, let round):
            self.state = .autoApproved(StoredOption(option), round: round)
        case .resolved(let option):
            self.state = .resolved(StoredOption(option))
        case .cancelled:
            self.state = .cancelled
        }
    }

    var model: DirectChatApproval {
        let modelState: DirectChatApprovalState
        switch state {
        case .waiting:
            modelState = .waiting
        case .submitting(let option):
            modelState = .submitting(option.model)
        case .autoApproved(let option, let round):
            modelState = .autoApproved(option.model, round: round)
        case .resolved(let option):
            modelState = .resolved(option.model)
        case .cancelled:
            modelState = .cancelled
        }
        return DirectChatApproval(
            approvalID: approvalID,
            summary: summary,
            displayHint: displayHint,
            allowAlwaysScope: allowAlwaysScope,
            messageRevision: messageRevision,
            options: options.map(\.model),
            state: modelState
        )
    }
}

private struct StoredMedia: Codable {
    var id: String
    var kind: String
    var filename: String
    var mimeType: String?
    var sizeBytes: Int?
    var localPath: String?
    var remoteURL: String?
    var direction: String
    var state: String
    var stateMessage: String?
    var serverPath: String?

    init(_ media: MuseChatMediaItem) {
        self.id = media.id
        self.kind = media.kind == .image ? "image" : "file"
        self.filename = media.filename
        self.mimeType = media.mimeType
        self.sizeBytes = media.sizeBytes
        self.localPath = media.localURL?.path
        self.remoteURL = media.remoteURL?.absoluteString
        self.direction = media.direction == .outgoing ? "outgoing" : "incoming"
        self.serverPath = media.serverPath
        switch media.state {
        case .ready:
            self.state = "ready"
            self.stateMessage = nil
        case .uploading:
            self.state = "uploading"
            self.stateMessage = nil
        case .uploaded:
            self.state = "uploaded"
            self.stateMessage = nil
        case .failed(let message):
            self.state = "failed"
            self.stateMessage = message
        case .received:
            self.state = "received"
            self.stateMessage = nil
        }
    }

    var model: MuseChatMediaItem {
        let resolvedDirection: MuseChatMediaDirection =
            direction == "outgoing" ? .outgoing : .incoming
        let resolvedState: MuseChatMediaState
        switch state {
        case "ready":
            resolvedState = .ready
        case "uploaded":
            resolvedState = .uploaded
        case "received":
            resolvedState = .received
        case "uploading":
            // 从 SQLite 读出来时上传已经不在跑了，别让进度一直转。
            resolvedState = resolvedDirection == .outgoing
                ? .failed("已中断")
                : .uploading
        case "failed":
            resolvedState = .failed(stateMessage ?? "上传失败")
        default:
            resolvedState = resolvedDirection == .outgoing ? .ready : .received
        }
        return MuseChatMediaItem(
            id: id,
            kind: kind == "image" ? .image : .file,
            filename: filename,
            mimeType: mimeType,
            sizeBytes: sizeBytes,
            localURL: localPath.flatMap { path -> URL? in
                path.isEmpty ? nil : URL(fileURLWithPath: path)
            },
            remoteURL: remoteURL.flatMap { URL(string: $0) },
            direction: resolvedDirection,
            state: resolvedState,
            serverPath: serverPath
        )
    }
}
