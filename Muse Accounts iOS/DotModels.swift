import Foundation

/// Dot 的 OAuth 令牌，只保存在这台手机的钥匙串里，不进资料备份。
struct DotTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var tokenType: String
    var scope: String?
    var expiresAt: Date

    init(
        accessToken: String,
        refreshToken: String? = nil,
        tokenType: String = "Bearer",
        scope: String? = nil,
        expiresAt: Date
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.tokenType = tokenType
        self.scope = scope
        self.expiresAt = expiresAt
    }

    /// 快到时间时也算过期，提前换一份新令牌。
    var isExpired: Bool {
        expiresAt.timeIntervalSinceNow <= 60
    }
}

/// 从 Dot 资料接口读到的账号信息；只在直连页面显示，不写回账号资料。
struct DotAccountProfile: Equatable {
    let accountID: String?
    let name: String?
    let email: String?
    let plan: String?

    var displayName: String? {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedName.isEmpty { return trimmedName }
        let trimmedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedEmail.isEmpty ? nil : trimmedEmail
    }
}

/// Dot 的一个房间（一段对话）。
struct DotRoom: Equatable, Identifiable {
    let roomID: String
    let title: String
    let updatedAt: Date?
    let preview: String?

    var id: String { roomID }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名房间" : trimmed
    }
}

/// Dot 房间里的消息。
struct DotRoomMessage: Equatable, Identifiable {
    let id: String
    let role: String
    let content: String
    let createdAt: Date
}

/// Dot 的一个额度窗口，例如每 5 小时或每周。
struct DotQuotaWindow: Equatable, Identifiable {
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

/// 一次读到的 Dot 额度：可能有一个或多个额度窗口。
struct DotQuotaInfo: Equatable {
    let windows: [DotQuotaWindow]
}
