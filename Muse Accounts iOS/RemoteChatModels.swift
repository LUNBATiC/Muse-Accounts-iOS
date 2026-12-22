import Foundation

/// 远程使用群聊的两个渠道：微信（扫码绑定）和 QQ（机器人绑定）。
enum RemoteChatChannel: String, Codable, CaseIterable, Identifiable {
    case wechat
    case qq

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wechat: return "微信"
        case .qq: return "QQ"
        }
    }
}

/// 白名单里的一个联系人：只有在白名单里的联系人在微信或 QQ 发来的消息，才会交给群聊处理。
struct RemoteContact: Identifiable, Codable, Equatable {
    let id: UUID
    let channel: RemoteChatChannel
    let senderID: String
    /// QQ 群消息时记下群 openid；私聊和微信为空。
    let groupID: String?
    var name: String

    init(
        id: UUID = UUID(),
        channel: RemoteChatChannel,
        senderID: String,
        groupID: String? = nil,
        name: String = ""
    ) {
        self.id = id
        self.channel = channel
        self.senderID = senderID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = groupID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.groupID = trimmedGroup.isEmpty ? nil : trimmedGroup
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let tail = senderID.suffix(10)
        return tail.isEmpty ? senderID : String(tail)
    }

    /// 群里只认这个联系人的 ID；填了群 ID 时还要求来自同一个群。
    func allows(channel: RemoteChatChannel, senderID: String, groupID: String?) -> Bool {
        guard self.channel == channel, self.senderID == senderID else { return false }
        guard let expected = self.groupID, !expected.isEmpty else { return true }
        return expected == (groupID ?? "")
    }
}

/// 最近收到、但还不在白名单里的联系人，方便把对方加入白名单。
struct RemoteRecentSender: Identifiable, Codable, Equatable {
    let channel: RemoteChatChannel
    let senderID: String
    let groupID: String?
    var name: String
    var preview: String
    var at: Date

    var id: String {
        "\(channel.rawValue)|\(senderID)|\(groupID ?? "")"
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let tail = senderID.suffix(10)
        return tail.isEmpty ? senderID : String(tail)
    }
}

/// 群聊回复发回微信或 QQ 的方式：只发摘要或发回全部。
enum RemoteReplyMode: String, Codable, CaseIterable, Identifiable {
    case summary
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .summary: return "摘要"
        case .full: return "全部"
        }
    }
}

/// 把长文本按段落、换行和长度上限切成多段，避免一条消息太长。
enum RemoteTextSegmenter {
    static func split(_ text: String, limit: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard limit > 0 else { return [trimmed] }

        var segments: [String] = []
        var current = ""

        func flush() {
            let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { segments.append(piece) }
            current = ""
        }

        for rawLine in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            while line.count > limit {
                flush()
                let cut = line.index(line.startIndex, offsetBy: limit)
                segments.append(String(line[..<cut]))
                line = String(line[cut...])
            }
            if current.isEmpty {
                current = line
            } else {
                let candidate = current + "\n" + line
                if candidate.count <= limit {
                    current = candidate
                } else {
                    flush()
                    current = line
                }
            }
        }
        flush()
        return segments
    }
}

/// 把群聊成员的新回复整理成要发回微信或 QQ 的文字。
enum RemoteReplyFormatter {
    static func format(turns: [RoomTurn], mode: RemoteReplyMode) -> String {
        let replies = turns.filter {
            $0.status == .done
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !replies.isEmpty else {
            return "群聊没有返回新的发言。"
        }
        switch mode {
        case .full:
            return replies.map { turn in
                "\(turn.name)：\(turn.text.trimmingCharacters(in: .whitespacesAndNewlines))"
            }.joined(separator: "\n\n")
        case .summary:
            let lines = replies.map { turn -> String in
                let flattened = turn.text
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: " ")
                let clipped = flattened.count > 120
                    ? String(flattened.prefix(120)) + "…"
                    : flattened
                return "\(turn.name)：\(clipped)"
            }
            var joined = lines.joined(separator: "\n")
            if joined.count > 600 {
                joined = String(joined.prefix(600)) + "…"
            }
            return joined
        }
    }
}

enum RemoteChatError: LocalizedError {
    case badResponse
    case server(String)
    case notBound
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "服务器返回的内容看不懂。"
        case .server(let message):
            return message
        case .notBound:
            return "还没有绑定。"
        case .unauthorized:
            return "登录已过期，需要重新绑定。"
        }
    }
}
