import Foundation

/// 小豆扫码登录的一次二维码；二维码文字只在内存里，不写进账号资料。
struct DoubaoQRCode: Equatable {
    let qrID: String
    let content: String
    let expiresAt: Date?

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= Date()
    }
}

/// 小豆的一个最近会话。
struct DoubaoRecentConversation: Equatable, Identifiable {
    let conversationID: String
    let title: String
    let updatedAt: Date?
    let preview: String?

    var id: String { conversationID }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名会话" : trimmed
    }
}

/// 小豆会话里的一条消息。
struct DoubaoConversationMessage: Equatable, Identifiable {
    let id: String
    let role: String
    let content: String
    let createdAt: Date
}

/// 小豆的一个额度窗口，例如每 5 小时或每日。
struct DoubaoQuotaWindow: Equatable, Identifiable {
    let windowID: String
    let label: String
    let usedPercent: Double
    let resetsAt: Date?
    let limitText: String?

    var id: String { windowID }

    var clampedUsedPercent: Double {
        min(max(usedPercent, 0), 100)
    }

    /// 窗口已经用尽。
    var isExhausted: Bool {
        clampedUsedPercent >= 99.5
    }

    /// 重置时间已经过去，窗口已经到期。
    var hasExpired: Bool {
        guard let resetsAt else { return false }
        return resetsAt <= Date()
    }
}

/// 一次读到的小豆额度：可能有一个或多个额度窗口。
struct DoubaoQuotaInfo: Equatable {
    let windows: [DoubaoQuotaWindow]
}
