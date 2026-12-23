import SwiftUI
import UIKit

/// Layout and type tokens shared by the new navigation, bars and hub, so every
/// screen keeps the same radii, spacing and text sizes. Colours are not changed:
/// everything keeps using the existing accent tint and glass surfaces.
enum AppDesignTokens {
    static let cardCornerRadius: CGFloat = 24
    static let menuCornerRadius: CGFloat = 28
    static let cardSpacing: CGFloat = 12
    static let sectionSpacing: CGFloat = 16
    static let horizontalPadding: CGFloat = 16
    static let menuRowHeight: CGFloat = 52
    static let titleSize: CGFloat = 28
    static let cardTitleSize: CGFloat = 17
    static let bodySize: CGFloat = 15
    static let captionSize: CGFloat = 12
    static let previewSize: CGFloat = 14
    static let timestampSize: CGFloat = 11
}

/// The destinations of the bottom navigation bar. 群聊和笔记本从顶部的更多功能
/// 菜单和「我的」页进入，底部保留账号、信息和自己的入口。
enum AppShellTab: String, CaseIterable, Identifiable {
    case accounts
    case messages
    case me

    static let storageKey = "muse-accounts:ios:shell-tab:v1"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accounts: return "账号"
        case .messages: return "信息"
        case .me: return "我的"
        }
    }

    var icon: String {
        switch self {
        case .accounts: return "person.2.fill"
        case .messages: return "message.fill"
        case .me: return "person.crop.circle.fill"
        }
    }
}

/// The floating glass bottom navigation bar: two entries with icon and title,
/// the chosen one in the accent tint, the other grey. The bar is one single
/// layer of frosted glass, so no entry draws a second plate of its own.
struct AppBottomNavBar: View {
    let selection: AppShellTab
    let tint: Color
    var unreadMessageCount: Int = 0
    let onSelect: (AppShellTab) -> Void

    /// 每次点按都让对应图标弹一下，选中切换时图标、文字与缩放一起弹回。
    @State private var tapCounts: [AppShellTab: Int] = [:]

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(AppShellTab.allCases) { tab in
                    let isSelected = selection == tab
                    Button {
                        Haptics.selectionChanged()
                        tapCounts[tab, default: 0] += 1
                        onSelect(tab)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 20, weight: .semibold))
                                .symbolEffect(
                                    .bounce,
                                    options: .nonRepeating,
                                    value: tapCounts[tab, default: 0]
                                )
                                .overlay(alignment: .topTrailing) {
                                    if tab == .messages, unreadMessageCount > 0 {
                                        Text("\(unreadMessageCount)")
                                            .font(.system(size: 9, weight: .bold))
                                            .monospacedDigit()
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(.red))
                                            .fixedSize()
                                            .offset(x: 10, y: -7)
                                            .accessibilityHidden(true)
                                    }
                                }
                            Text(tab.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? tint : Color.white.opacity(0.60))
                        .scaleEffect(isSelected ? 1.08 : 1.0)
                        .offset(y: isSelected ? -1 : 0)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .animation(.spring(response: 0.36, dampingFraction: 0.60), value: selection)
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityLabel(
                        tab == .messages && unreadMessageCount > 0
                            ? "\(tab.title)，\(unreadMessageCount) 个未读账号"
                            : tab.title
                    )
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background {
                // 磨砂玻璃：底下的内容透过来被模糊，导航条本身不再透明。
                if #available(iOS 26.0, *) {
                    Capsule()
                        .fill(.clear)
                        .glassEffect(.regular, in: Capsule())
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(Color.black.opacity(0.28)))
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .white.opacity(0.08), .black.opacity(0.22)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.40), radius: 20, x: 0, y: 8)
            .frame(maxWidth: 280)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }
}

/// 点按时缩一下、松开弹回的按钮样式，给胶囊入口用，不带任何底板。
struct AppPressableButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.26, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

/// 顶部工具栏的圆形图标按钮：点按同样缩一下再弹回，图标还会弹跳一次。
struct AppAnimatedIconButton: View {
    let icon: String
    let accessibilityLabel: String
    var action: () -> Void

    @State private var tapCount = 0

    var body: some View {
        Button {
            tapCount += 1
            Haptics.buttonTap()
            action()
        } label: {
            Image(systemName: icon)
                .symbolEffect(.bounce, options: .nonRepeating, value: tapCount)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(AppPressableButtonStyle(pressedScale: 0.86))
        .accessibilityLabel(accessibilityLabel)
    }
}

/// The account-list overview strip: totals, accounts needing a fresh sign-in and
/// new messages on the left, the sync dot and last sync time on the right.
struct AppOverviewBar: View {
    let totalCount: Int
    let needsReLoginCount: Int
    let newMessageCount: Int
    let previewCount: Int
    let isSyncOK: Bool
    let syncText: String
    let onTapNeedsLogin: () -> Void
    let onOpenNeedsLogin: () -> Void
    let onCloseNeedsLogin: () -> Void
    /// 刚为需重新登录账号打开的页面是否还在，没有时关闭操作禁用。
    let hasOpenNeedsReLoginPages: Bool
    let onRecheckNeedsLogin: () -> Void
    /// 正在逐个重新检查需重新登录的账号时显示进度。
    let isRecheckingNeedsLogin: Bool
    let recheckProgress: Int
    let recheckTotal: Int
    let onTapMessages: () -> Void
    let onTapSync: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("共 \(totalCount) 个 · 预览 \(previewCount)")
                .font(.system(size: AppDesignTokens.captionSize, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 4) {
                Button(action: onTapNeedsLogin) {
                    overviewChip(
                        title: "需登录 \(needsReLoginCount)",
                        icon: "person.crop.circle.badge.exclamationmark",
                        highlighted: needsReLoginCount > 0,
                        tint: .orange
                    )
                }
                .buttonStyle(.plain)
                .disabled(needsReLoginCount == 0)
                .accessibilityLabel("需重新登录 \(needsReLoginCount) 个账号，点按查看")

                if isRecheckingNeedsLogin {
                    HStack(spacing: 4) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                            .tint(.orange)
                        Text("\(recheckProgress)/\(recheckTotal)")
                            .font(.system(size: AppDesignTokens.timestampSize, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background {
                        Capsule().fill(Color.white.opacity(0.10))
                    }
                    .overlay {
                        Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.5)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("正在重新检查登录状态，已检查 \(recheckProgress) / \(recheckTotal)")
                } else {
                    smallActionButton(
                        icon: "arrow.up.forward.app",
                        isEnabled: needsReLoginCount > 0,
                        accessibilityLabel: needsReLoginCount > 0
                            ? "打开 \(needsReLoginCount) 个需重新登录的账号"
                            : "没有需要重新登录的账号",
                        action: onOpenNeedsLogin
                    )

                    smallActionButton(
                        icon: "xmark.circle",
                        isEnabled: hasOpenNeedsReLoginPages,
                        accessibilityLabel: hasOpenNeedsReLoginPages
                            ? "关闭已打开的需登录页面"
                            : "没有打开的需登录页面",
                        action: onCloseNeedsLogin
                    )

                    smallActionButton(
                        icon: "arrow.clockwise",
                        isEnabled: needsReLoginCount > 0,
                        accessibilityLabel: needsReLoginCount > 0
                            ? "重新检查 \(needsReLoginCount) 个需重新登录的账号"
                            : "没有需要重新登录的账号",
                        action: onRecheckNeedsLogin
                    )
                }
            }

            Button(action: onTapMessages) {
                overviewChip(
                    title: "新消息 \(newMessageCount)",
                    icon: "text.bubble",
                    highlighted: newMessageCount > 0,
                    tint: .green
                )
            }
            .buttonStyle(.plain)
            .disabled(newMessageCount == 0)
            .accessibilityLabel("\(newMessageCount) 条新消息，点按查看")

            Spacer(minLength: 4)

            Button(action: onTapSync) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isSyncOK ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(syncText)
                        .font(.system(size: AppDesignTokens.timestampSize, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("同步状态：\(syncText)")
        }
        .padding(.horizontal, AppDesignTokens.horizontalPadding)
        .padding(.vertical, 8)
    }

    private func overviewChip(
        title: String,
        icon: String,
        highlighted: Bool,
        tint: Color
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(highlighted ? tint : Color.white.opacity(0.68))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            Capsule().fill(Color.white.opacity(highlighted ? 0.14 : 0.08))
        }
        .overlay {
            Capsule().strokeBorder(
                (highlighted ? tint : Color.white.opacity(0.18)).opacity(highlighted ? 0.55 : 1),
                lineWidth: 0.5
            )
        }
    }

    /// 总览条上的小图标按钮：打开、关闭和重新检查需登录账号都用这一种样式。
    private func smallActionButton(
        icon: String,
        isEnabled: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isEnabled ? Color.orange : Color.white.opacity(0.4))
                .frame(width: 26, height: 24)
                .background {
                    Capsule().fill(Color.white.opacity(isEnabled ? 0.14 : 0.06))
                }
                .overlay {
                    Capsule().strokeBorder(
                        (isEnabled ? Color.orange : Color.white.opacity(0.18))
                            .opacity(isEnabled ? 0.55 : 1),
                        lineWidth: 0.5
                    )
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// One pill in the horizontal filter strip.
struct AppFilterChip: Identifiable {
    enum Kind: Hashable {
        case all
        case favorites
        case pinned
        case needsReLogin
        case newMessages
        case more
    }

    let kind: Kind
    let title: String
    var isActive: Bool = false
    var badge: Int? = nil

    var id: Kind { kind }
}

/// The horizontally scrolling filter pills under the overview strip: quick
/// filters plus 更多筛选 and a one-tap clear of every active filter.
struct AppFilterPillBar: View {
    let chips: [AppFilterChip]
    let activeFilterCount: Int
    let onSelect: (AppFilterChip.Kind) -> Void
    let onClearAll: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    Button {
                        Haptics.selectionChanged()
                        onSelect(chip.kind)
                    } label: {
                        HStack(spacing: 5) {
                            if chip.kind == .more {
                                Image(systemName: "line.3.horizontal.decrease")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(chip.title)
                                .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                                .lineLimit(1)
                            if let badge = chip.badge, badge > 0, chip.kind != .more {
                                Text("\(badge)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(chip.isActive ? Color.white.opacity(0.85) : Color.secondary)
                            }
                        }
                        .foregroundStyle(chip.isActive ? Color.white : Color.white.opacity(0.72))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background {
                            Capsule().fill(
                                chip.isActive
                                    ? AnyShapeStyle(Color.accentColor)
                                    : AnyShapeStyle(Color.white.opacity(0.10))
                            )
                        }
                        .overlay {
                            Capsule().strokeBorder(
                                chip.isActive ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.18),
                                lineWidth: 0.5
                            )
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        chip.kind == .more
                            ? (activeFilterCount > 0 ? "更多筛选，已启用 \(activeFilterCount) 项" : "更多筛选")
                            : chip.title
                    )
                    .accessibilityAddTraits(chip.isActive ? .isSelected : [])
                }

                if activeFilterCount > 0 {
                    Button(action: onClearAll) {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                            Text("清除")
                                .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                        }
                        .foregroundStyle(Color.white.opacity(0.78))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background {
                            Capsule().fill(Color.white.opacity(0.08))
                        }
                        .overlay {
                            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除全部筛选")
                }
            }
            .padding(.horizontal, AppDesignTokens.horizontalPadding)
            .padding(.vertical, 6)
        }
    }
}

/// One selectable value in the full filter page.
struct AppFilterOption: Identifiable {
    let value: String
    let title: String
    var count: Int? = nil

    var id: String { value }
}

/// One filter dimension shown as a section of its own in the full filter page.
struct AppFilterSection: Identifiable {
    let title: String
    let options: [AppFilterOption]
    let selection: Binding<String>

    var id: String { title }
}

/// The full filter page opened from 更多筛选: every filter dimension the list
/// already had, each as its own section with its current selection marked.
struct AppFilterSheet: View {
    let sections: [AppFilterSection]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections) { section in
                    Section(section.title) {
                        ForEach(section.options) { option in
                            Button {
                                Haptics.selectionChanged()
                                section.selection.wrappedValue = option.value
                            } label: {
                                HStack(spacing: 10) {
                                    Text(option.title)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if let count = option.count {
                                        Text("\(count)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    if section.selection.wrappedValue == option.value {
                                        Image(systemName: "checkmark")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .frame(minHeight: 36)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.white.opacity(0.05))
                        }
                    }
                    .listRowSeparatorTint(.white.opacity(0.10))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.065, blue: 0.08).ignoresSafeArea())
            .navigationTitle("更多筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// What the 我的 page does when its entries are tapped. Every entry opens the
/// screen it already had, so nothing is lost and no data is changed.
struct ProfileHubActions {
    var openBrain: () -> Void = {}
    var openSessionCheck: () -> Void = {}
    var openMessages: () -> Void = {}
    var openRooms: () -> Void = {}
    var openBroadcast: () -> Void = {}
    var openRemoteChat: () -> Void = {}
    var openNotebook: () -> Void = {}
    var openEncryptedBackup: () -> Void = {}
    var openICloudBackup: () -> Void = {}
    var openSync: () -> Void = {}
    var openWebDAV: () -> Void = {}
    var openGistHTTPSync: () -> Void = {}
    var openLocalTransfer: () -> Void = {}
    var openSyncQRCode: () -> Void = {}
    var openImportBackup: () -> Void = {}
    var importCookies: () -> Void = {}
    var openTintSettings: () -> Void = {}
    var openIconSettings: () -> Void = {}
    var openCustomTintPalette: () -> Void = {}
    var openBackgroundSettings: () -> Void = {}
    var openSettings: () -> Void = {}
    var openAccountLinks: () -> Void = {}
    var openNoteTemplates: () -> Void = {}
    var openMCP: () -> Void = {}
    var openMCPServer: () -> Void = {}
    var openSiteAdapters: () -> Void = {}
    var openCrashLog: () -> Void = {}
    var checkForUpdate: () -> Void = {}
    var sendFeedback: () -> Void = {}
    var clearPreviews: () -> Void = {}
    var clearMessageHistory: () -> Void = {}
    var clearVisitedPages: () -> Void = {}
    var clearSessions: () -> Void = {}
}

/// The 我的 page: every mid- and low-frequency entry gathered in grouped cards,
/// each row showing its current state so nothing has to be opened to check it.
struct ProfileHubView: View {
    let profileCount: Int
    let needsReLoginCount: Int
    let previewCount: Int
    let lastBackupText: String
    let lastSyncText: String
    let syncAccountText: String
    let noteTemplateCount: Int
    let visitedPageCount: Int
    let versionText: String
    @Binding var areMessagePreviewsRevealed: Bool
    @Binding var backgroundIntensity: Double
    @Binding var usesCompactCards: Bool
    @Binding var startsInGrid: Bool
    let actions: ProfileHubActions
    @ObservedObject private var mcpServer = MCPServer.shared
    @ObservedObject private var remoteChat = RemoteChatBridge.shared
    @ObservedObject private var accountLinks = AccountLinkStore.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesignTokens.sectionSpacing) {
                    overviewCard

                    VStack(alignment: .leading, spacing: 8) {
                        sectionTitle("常用")
                        VStack(spacing: 0) {
                            hubRow("内置大脑", icon: "brain.head.profile", detail: nil, action: actions.openBrain)
                            hubDivider
                            hubRow("检查登录状态", icon: "checkmark.shield", detail: needsReLoginCount > 0 ? "\(needsReLoginCount) 个需登录" : "上次检查正常", action: actions.openSessionCheck)
                            hubDivider
                            hubRow("消息", icon: "text.bubble", detail: previewCount > 0 ? "\(previewCount) 条已缓存" : "暂无消息", action: actions.openMessages)
                            hubDivider
                            hubRow("AI 群聊", icon: "person.3", detail: "选几个账号轮流发言", action: actions.openRooms)
                            hubDivider
                            hubRow("一键群发", icon: "paperplane", detail: "同一句话发给多个账号", action: actions.openBroadcast)
                            hubDivider
                            hubRow("微信与 QQ 远程", icon: "message.badge", detail: remoteChat.hubDetail, action: actions.openRemoteChat)
                            hubDivider
                            hubRow("笔记本", icon: "book.closed", detail: "只保存在这台手机上", action: actions.openNotebook)
                            hubDivider
                            hubRow(
                                "账号关联",
                                icon: "link",
                                detail: accountLinks.links.isEmpty
                                    ? "把两个账号配成关联"
                                    : "\(accountLinks.links.count) 条关联",
                                action: actions.openAccountLinks
                            )
                        }
                        .hubCardBackground()
                    }

                    backupSection
                    appearanceSection
                    privacySection
                    dataSection
                    advancedSection
                    aboutSection
                }
                .padding(.horizontal, AppDesignTokens.horizontalPadding)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.bottom, 104, for: .scrollContent)
            .background(AppPageBackdrop())
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.buttonTap()
                        actions.openTintSettings()
                    } label: {
                        Image(systemName: "paintpalette")
                    }
                    .accessibilityLabel("更改主题色")
                }
            }
        }
    }

    // MARK: 顶部状态

    private var overviewCard: some View {
        HStack(spacing: 12) {
            overviewStat(title: "账号", value: "\(profileCount)")
            Divider().frame(height: 28).overlay(Color.white.opacity(0.15))
            overviewStat(title: "需登录", value: "\(needsReLoginCount)")
            Divider().frame(height: 28).overlay(Color.white.opacity(0.15))
            overviewStat(title: "上次备份", value: lastBackupText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .hubCardBackground()
    }

    private func overviewStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: AppDesignTokens.timestampSize))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: AppDesignTokens.bodySize, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 分组

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("备份与同步")
            VStack(spacing: 10) {
                hubCard("加密备份", icon: "lock.doc", detail: "密码保护的备份文件", action: actions.openEncryptedBackup)
                hubCard("iCloud 备份", icon: "icloud.and.arrow.up", detail: "自动备份账号与设置", action: actions.openICloudBackup)
                hubCard("云同步", icon: "arrow.triangle.2.circlepath.icloud", detail: syncAccountText, action: actions.openSync)
                hubCard("WebDAV 备份", icon: "externaldrive.badge.icloud", detail: lastSyncText, action: actions.openWebDAV)
                hubCard("Gist 与 HTTP 同步", icon: "icloud.and.arrow.up", detail: "备份到 Gist 或自己的 HTTP 端点", action: actions.openGistHTTPSync)
                hubCard("局域网直传", icon: "wifi", detail: "同一 Wi-Fi 下两台设备互传", action: actions.openLocalTransfer)
                hubCard("同步二维码", icon: "qrcode", detail: "扫码连到另一台设备", action: actions.openSyncQRCode)
            }
            VStack(spacing: 0) {
                hubRow("导入备份", icon: "square.and.arrow.down", detail: nil, action: actions.openImportBackup)
                hubDivider
                hubRow("导入登录 Cookie", icon: "key", detail: "需先选择账号", action: actions.importCookies)
            }
            .hubCardBackground()
        }
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("外观")
            VStack(spacing: 0) {
                hubRow("主题色", icon: "paintpalette", detail: nil, action: actions.openTintSettings)
                hubDivider
                hubRow("App 图标", icon: "app.badge", detail: "自由选择主屏幕图标", action: actions.openIconSettings)
                hubDivider
                hubRow("自定义调色板", icon: "eyedropper", detail: "任意颜色、滑杆与色值", action: actions.openCustomTintPalette)
                hubDivider
                hubRow("页面背景图片", icon: "photo", detail: nil, action: actions.openBackgroundSettings)
                hubDivider
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: "circle.lefthalf.filled")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 26)
                        Text("背景强度")
                            .font(.system(size: AppDesignTokens.cardTitleSize))
                        Spacer()
                        Text("\(Int(backgroundIntensity * 100))%")
                            .font(.system(size: AppDesignTokens.captionSize).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $backgroundIntensity, in: 0...1)
                        .tint(Color.accentColor)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                hubDivider
                hubToggle("紧凑卡片", icon: "rectangle.compress.vertical", isOn: $usesCompactCards)
                hubDivider
                hubToggle("默认网格视图", icon: "square.grid.2x2", isOn: $startsInGrid)
            }
            .hubCardBackground()
        }
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("隐私")
            VStack(spacing: 0) {
                hubRow("隐私锁与自动上锁", icon: "lock.shield", detail: "在设置中调整", action: actions.openSettings)
                hubDivider
                hubRow("锁定背景", icon: "photo.on.rectangle.angled", detail: "在设置中调整", action: actions.openSettings)
                hubDivider
                hubToggle("显示消息预览", icon: "eye", isOn: $areMessagePreviewsRevealed)
                hubDivider
                hubRow("通知设置", icon: "bell.badge", detail: "在设置中调整", action: actions.openSettings)
            }
            .hubCardBackground()
        }
    }

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("数据管理")
            VStack(spacing: 0) {
                hubRow("备注模板", icon: "note.text.badge.plus", detail: "\(noteTemplateCount) 条", action: actions.openNoteTemplates)
                hubDivider
                hubRow("清除消息预览", icon: "eraser", detail: previewCount > 0 ? "\(previewCount) 条" : "无", destructive: true, action: actions.clearPreviews)
                hubDivider
                hubRow("清除消息记录", icon: "clock.arrow.circlepath", detail: nil, destructive: true, action: actions.clearMessageHistory)
                hubDivider
                hubRow("清除最近访问", icon: "clock.badge.xmark", detail: visitedPageCount > 0 ? "\(visitedPageCount) 个页面" : "无", destructive: true, action: actions.clearVisitedPages)
                hubDivider
                hubRow("清除全部会话", icon: "person.crop.circle.badge.xmark", detail: nil, destructive: true, action: actions.clearSessions)
            }
            .hubCardBackground()
        }
    }

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("高级")
            VStack(spacing: 0) {
                hubRow("MCP 工具", icon: "wrench.and.screwdriver", detail: nil, action: actions.openMCP)
                hubDivider
                hubRow("MCP 服务", icon: "antenna.radiowaves.left.and.right", detail: mcpServer.hubDetail, action: actions.openMCPServer)
                hubDivider
                hubRow("站点适配规则", icon: "square.grid.2x2", detail: "实验功能", action: actions.openSiteAdapters)
            }
            .hubCardBackground()
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("关于")
            VStack(spacing: 0) {
                hubRow("版本", icon: "info.circle", detail: versionText, action: {})
                hubDivider
                hubRow("检查更新", icon: "arrow.down.circle", detail: nil, action: actions.checkForUpdate)
                hubDivider
                hubRow("闪退记录", icon: "exclamationmark.triangle", detail: nil, action: actions.openCrashLog)
                hubDivider
                hubRow("发送反馈", icon: "envelope", detail: nil, action: actions.sendFeedback)
            }
            .hubCardBackground()
        }
    }

    // MARK: 行部件

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }

    private var hubDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 50)
    }

    private func hubCard(_ title: String, icon: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: {
            Haptics.buttonTap()
            action()
        }) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: AppDesignTokens.cardTitleSize, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.system(size: AppDesignTokens.captionSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hubCardBackground()
    }

    private func hubRow(
        _ title: String,
        icon: String,
        detail: String?,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: {
            Haptics.buttonTap()
            action()
        }) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 20))
                    .foregroundStyle(destructive ? Color.red : Color.accentColor)
                    .frame(width: 26)
                Text(title)
                    .font(.system(size: AppDesignTokens.cardTitleSize))
                    .foregroundStyle(destructive ? Color.red : Color.primary)
                Spacer(minLength: 6)
                if let detail {
                    Text(detail)
                        .font(.system(size: AppDesignTokens.captionSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: AppDesignTokens.menuRowHeight)
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func hubToggle(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            Text(title)
                .font(.system(size: AppDesignTokens.cardTitleSize))
            Spacer(minLength: 6)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Color.accentColor)
        }
        .frame(minHeight: AppDesignTokens.menuRowHeight)
        .padding(.horizontal, 14)
    }
}

private extension View {
    /// 「我的」页的卡片和别的版面一样用扁平卡片，不再有立体效果。
    func hubCardBackground() -> some View {
        flatCardBackground()
    }
}

/// The three first-launch guide pages: adding an account, the privacy lock and
/// backups. Every page can be skipped and the guide never shows again once done.
struct AppOnboardingView: View {
    let onFinish: () -> Void

    @State private var page = 0

    private let pages: [(icon: String, title: String, detail: String)] = [
        ("plus.circle.fill", "添加你的第一个账号", "每个账号都在自己独立的 Muse 会话里打开，登录只留在自己的账号里。"),
        ("lock.shield.fill", "用隐私锁保护列表", "打开 App 时用 Face ID 或设备密码解锁；它只遮挡界面，不会改动账号和会话。"),
        ("externaldrive.badge.icloud.fill", "随时备份与同步", "加密备份、iCloud、WebDAV 与局域网直传都在「我的 → 备份与同步」里。")
    ]

    var body: some View {
        ZStack {
            Color(red: 0.045, green: 0.045, blue: 0.055).ignoresSafeArea()
            AmbientBackdrop()

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("跳过") { onFinish() }
                        .font(.system(size: AppDesignTokens.bodySize, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                TabView(selection: $page) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, item in
                        VStack(spacing: 18) {
                            Spacer()
                            Image(systemName: item.icon)
                                .font(.system(size: 64, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Text(item.title)
                                .font(.system(size: AppDesignTokens.titleSize, weight: .bold))
                                .multilineTextAlignment(.center)
                            Text(item.detail)
                                .font(.system(size: AppDesignTokens.bodySize))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                            Spacer()
                        }
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))

                Button {
                    if page < pages.count - 1 {
                        withAnimation { page += 1 }
                    } else {
                        onFinish()
                    }
                } label: {
                    Text(page < pages.count - 1 ? "下一步" : "开始使用")
                        .font(.system(size: AppDesignTokens.cardTitleSize, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
    }
}

/// 设置页里的长说明默认收成一行小字，点按展开全文，内容与原来一致。
struct CollapsibleFooterText: View {
    let text: String
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(isExpanded ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
            Button(isExpanded ? "收起" : "展开全部说明") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel(isExpanded ? "收起说明" : "展开说明全文")
        }
    }
}

/// The centered logo shown for a moment at launch, under one second.
struct AppLaunchSplashView: View {
    var body: some View {
        ZStack {
            Color(red: 0.045, green: 0.045, blue: 0.055).ignoresSafeArea()
            AmbientBackdrop()
            VStack(spacing: 14) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.system(size: 68, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Turbo")
                    .font(.system(size: AppDesignTokens.titleSize, weight: .bold))
                    .foregroundStyle(.primary)
            }
        }
        .accessibilityLabel("Turbo 正在启动")
    }
}
