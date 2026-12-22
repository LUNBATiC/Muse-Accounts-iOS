import SwiftUI

/// 微信与 QQ 远程使用群聊：扫码绑定微信机器人、绑定 QQ 机器人，
/// 管理白名单联系人与默认群聊，以及群聊回复发回的方式。
struct RemoteChatView: View {
    @ObservedObject private var bridge = RemoteChatBridge.shared
    @Environment(\.dismiss) private var dismiss
    @State private var verifyCodeInput = ""
    @State private var appSecretInput = ""
    @State private var newChannel: RemoteChatChannel = .wechat
    @State private var newSenderID = ""
    @State private var newName = ""
    @State private var newGroupID = ""

    var body: some View {
        NavigationStack {
            Form {
                wechatSection
                qqSection
                recentSection
                whitelistSection
                groupChatSection
            }
            .navigationTitle("微信与 QQ 远程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                bridge.refreshForForeground()
            }
            .onChange(of: bridge.wechatNeedsVerifyCode) { _, needs in
                if needs { verifyCodeInput = "" }
            }
        }
    }

    // MARK: - 微信

    @ViewBuilder
    private var wechatSection: some View {
        Section {
            if bridge.wechatBound {
                statusRow(text: wechatBoundText, color: wechatBoundColor)
                if !wechatBoundStatusText.isEmpty {
                    Text(wechatBoundStatusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let error = bridge.wechatError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if bridge.isLoggingInWeChat {
                    wechatLoginRows
                } else {
                    Button("重新扫码绑定") {
                        bridge.startWeChatLogin()
                    }
                    Button("解除绑定", role: .destructive) {
                        bridge.unbindWeChat()
                    }
                }
            } else if bridge.isLoggingInWeChat {
                wechatLoginRows
            } else {
                Button {
                    bridge.startWeChatLogin()
                } label: {
                    Label("获取二维码并绑定", systemImage: "qrcode")
                }
                if let error = bridge.wechatError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("微信")
        } footer: {
            Text("用微信扫一扫绑定后，白名单里的联系人在微信发来的消息才会交给默认群聊。App 没运行时收不到消息；切到微信确认扫码时 App 可以留在后台等。")
        }
    }

    private var wechatBoundText: String {
        if bridge.isLoggingInWeChat { return "正在扫码绑定微信…" }
        if bridge.wechatNeedsReLogin { return "登录已过期，需要重新扫码绑定" }
        return "已绑定微信"
    }

    private var wechatBoundColor: Color {
        if bridge.isLoggingInWeChat { return .yellow }
        if bridge.wechatNeedsReLogin { return .red }
        return .green
    }

    /// 绑定后的登录提示；扫码过程中不在这里重复显示，失败原因由错误行显示。
    private var wechatBoundStatusText: String {
        guard !bridge.isLoggingInWeChat else { return "" }
        return bridge.wechatLoginStatus
    }

    @ViewBuilder
    private var wechatLoginRows: some View {
        if let content = bridge.wechatQRContent {
            QRCodeImage(text: content, scale: 8)
                .frame(width: 190, height: 190)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        if !bridge.wechatLoginStatus.isEmpty {
            Text(bridge.wechatLoginStatus)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if bridge.wechatNeedsVerifyCode {
            TextField("微信里显示的数字验证码", text: $verifyCodeInput)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
            Button("提交验证码") {
                bridge.submitWeChatVerifyCode(verifyCodeInput)
                verifyCodeInput = ""
            }
            .disabled(verifyCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if let error = bridge.wechatError {
            Text(error)
                .font(.footnote)
                .foregroundStyle(.red)
        }
        Button("取消扫码登录", role: .cancel) {
            bridge.cancelWeChatLogin()
        }
    }

    // MARK: - QQ

    @ViewBuilder
    private var qqSection: some View {
        Section {
            TextField("AppID", text: $bridge.qqAppID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(
                bridge.qqHasCredentials ? "AppSecret（已保存，可留空）" : "AppSecret",
                text: $appSecretInput
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Button("连接并绑定") {
                let secret = appSecretInput
                bridge.connectQQ(appSecret: secret)
                if bridge.qqError == nil {
                    appSecretInput = ""
                }
            }
            .disabled(!canConnectQQ)
            statusRow(text: qqStatusText, color: qqStatusColor)
            if let error = bridge.qqError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if bridge.qqHasCredentials {
                Button("解除绑定", role: .destructive) {
                    bridge.unbindQQ()
                }
            }
        } header: {
            Text("QQ")
        } footer: {
            Text("在 QQ 开放平台创建机器人后填 AppID 和 AppSecret。只在 App 处于前台时连接；私聊直接回复，群里只有 @机器人 的消息才会交给默认群聊。")
        }
    }

    private var canConnectQQ: Bool {
        guard !bridge.isLinkingQQ, !bridge.qqConnected else { return false }
        let hasAppID = !bridge.qqAppID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasSecret = !appSecretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || bridge.qqHasCredentials
        return hasAppID && hasSecret
    }

    private var qqStatusText: String {
        if bridge.qqConnected { return "已连接" }
        if bridge.isLinkingQQ { return bridge.qqStatusText.isEmpty ? "正在连接 QQ…" : bridge.qqStatusText }
        if !bridge.qqStatusText.isEmpty { return bridge.qqStatusText }
        return bridge.qqHasCredentials ? "未连接" : "未绑定"
    }

    private var qqStatusColor: Color {
        if bridge.qqConnected { return .green }
        if bridge.isLinkingQQ { return .yellow }
        if bridge.qqError != nil { return .red }
        return .gray
    }

    // MARK: - 最近联系

    @ViewBuilder
    private var recentSection: some View {
        Section {
            if bridge.recentSenders.isEmpty {
                Text("还没有白名单以外的联系人发来消息。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(bridge.recentSenders) { recent in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(recent.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Text(recent.groupID == nil ? "私聊" : "群聊")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Color.secondary.opacity(0.16),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(.secondary)
                            }
                            if !recent.preview.isEmpty {
                                Text(recent.preview)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 6)
                        Button {
                            bridge.addRecentSender(recent)
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("把 \(recent.displayName) 加入白名单")
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("最近联系")
        } footer: {
            Text("不在白名单里的联系人发来的消息不会交给群聊；点 + 把对方加入白名单。")
        }
    }

    // MARK: - 白名单

    @ViewBuilder
    private var whitelistSection: some View {
        Section {
            ForEach(bridge.contacts) { contact in
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(contact.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text(contactDetail(contact))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button(role: .destructive) {
                        bridge.removeContact(contact.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("把 \(contact.displayName) 移出白名单")
                }
                .padding(.vertical, 2)
            }
            if bridge.contacts.isEmpty {
                Text("白名单还是空的。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Picker("渠道", selection: $newChannel) {
                ForEach(RemoteChatChannel.allCases) { channel in
                    Text(channel.title).tag(channel)
                }
            }
            .pickerStyle(.segmented)
            TextField("联系人 ID", text: $newSenderID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("备注名（可选）", text: $newName)
            if newChannel == .qq {
                TextField("群 ID（可选，群里使用时填）", text: $newGroupID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Button("加入白名单") {
                bridge.addContact(
                    channel: newChannel,
                    senderID: newSenderID,
                    groupID: newChannel == .qq ? newGroupID : nil,
                    name: newName
                )
                newSenderID = ""
                newName = ""
                newGroupID = ""
            }
            .disabled(newSenderID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: {
            Text("白名单")
        } footer: {
            Text("只有白名单里的联系人才会交给群聊。QQ 群里填写群 ID 时只认这个群里的这位成员，不填则不限群。发 /群聊 查看或切换默认群聊，发 /账号 查看保存的账号。")
        }
    }

    private func contactDetail(_ contact: RemoteContact) -> String {
        var parts = [contact.channel.title]
        if let groupID = contact.groupID, !groupID.isEmpty {
            parts.append("群 \(groupID)")
        }
        parts.append("ID \(contact.senderID)")
        return parts.joined(separator: " · ")
    }

    // MARK: - 群聊

    @ViewBuilder
    private var groupChatSection: some View {
        Section {
            Picker(
                "默认群聊",
                selection: Binding(
                    get: { bridge.selectedThreadID },
                    set: { bridge.setSelectedThread($0) }
                )
            ) {
                Text("自动：最近更新的一条").tag(UUID?.none)
                ForEach(bridge.savedThreads) { thread in
                    Text("\(thread.displayTitle)（\(thread.turnCount) 条）")
                        .tag(Optional(thread.id))
                }
            }
            Picker("回复方式", selection: $bridge.replyMode) {
                ForEach(RemoteReplyMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("群聊")
        } footer: {
            Text("保存的群聊在 App 里创建；没指定时自动用最近更新的一条。选「摘要」每人最多发 120 个字，选「全部」发完整发言；长回复会分成多条发回。App 没运行时收不到新消息。")
        }
    }

    // MARK: - 状态行

    private func statusRow(text: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }
}
