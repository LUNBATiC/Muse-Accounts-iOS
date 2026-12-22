import Foundation
import UserNotifications

/// 新消息的本地提醒。
///
/// 没有推送服务器，所以只在 App 还活着的时候有效：切到别的账号、切到后台或者锁屏，
/// 账号页面抓到新消息就发一条系统通知。App 被系统彻底关掉后不会有提醒。
@MainActor
final class LocalNotices: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LocalNotices()

    static let storageKey = "muse-accounts:ios:local-notices:v1"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: storageKey) }
        set { UserDefaults.standard.set(newValue, forKey: storageKey) }
    }

    /// 正在屏幕上看着的账号，它自己的新消息不该再弹提醒。
    var activeProfileID: UUID?

    private var lastNoticeAt: [UUID: Date] = [:]
    /// 同一个账号一分钟内只提醒一次，免得聊天页连续出字时一直响。
    private let minimumInterval: TimeInterval = 90
    /// 刚启动、刚回前台时页面会重新加载，读到的旧消息不该提醒。
    private var settledAt = Date()

    func install() {
        UNUserNotificationCenter.current().delegate = self
        settledAt = Date()
    }

    /// 回到前台时重新计时，页面重新加载读到的内容不算新消息。
    func markActive() {
        settledAt = Date()
    }

    /// 请求一次通知权限；已经决定过就直接返回当前结果。
    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        default:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    /// 一个账号的页面或后台刷新读到了新的消息预览；
    /// 后台刷新时不在屏幕上，不受刚回前台和正在查看的账号限制。
    func notify(
        profileID: UUID,
        name: String,
        preview: String?,
        fromBackground: Bool = false
    ) {
        guard Self.isEnabled else { return }
        if !fromBackground {
            guard profileID != activeProfileID else { return }
            guard Date().timeIntervalSince(settledAt) > 45 else { return }
        }
        if let last = lastNoticeAt[profileID], Date().timeIntervalSince(last) < minimumInterval {
            return
        }
        lastNoticeAt[profileID] = Date()

        let content = UNMutableNotificationContent()
        content.title = "\(name) 有新消息"
        let reveals = UserDefaults.standard.bool(forKey: "muse-accounts:ios:show-message-previews:v1")
        let text = reveals ? (preview ?? "") : ""
        content.body = text.isEmpty ? "打开 App 查看这条消息。" : String(text.prefix(180))
        content.sound = .default
        content.threadIdentifier = profileID.uuidString
        let request = UNNotificationRequest(
            identifier: "muse-account-\(profileID.uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// App 在前台时也把提醒显示出来，否则只有退到后台才看得见。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
