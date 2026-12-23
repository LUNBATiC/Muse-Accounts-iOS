import SwiftUI

/// 实时同步：保存 WebSocket 服务端地址并测试连接，也可以把本机作为局域网服务端共享。
struct RealtimeSyncView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var manager: RealtimeSyncManager
    @ObservedObject private var log = RealtimeSyncLog.shared

    @State private var address = RealtimeSyncSettings.address
    @State private var isEnabled = RealtimeSyncSettings.isEnabled
    @State private var isHosting = RealtimeSyncSettings.isHosting
    @State private var isTesting = false
    @State private var testMessage = ""
    @State private var testSucceeded = false
    @State private var hostCopyMessage = ""

    private var trimmedAddress: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                TextField("ws://192.168.1.10:8766/sync", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit { saveSettings() }
                Toggle("改完就同步", isOn: $isEnabled)
                    .onChange(of: isEnabled) { _, _ in saveSettings() }
                Button {
                    testConnection()
                } label: {
                    HStack(spacing: 8) {
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Label(
                            isTesting ? "正在测试连接…" : "测试连接",
                            systemImage: "antenna.radiowaves.left.and.right"
                        )
                    }
                }
                .disabled(isTesting || trimmedAddress.isEmpty)
                if !testMessage.isEmpty {
                    Text(testMessage)
                        .font(.footnote)
                        .foregroundStyle(testSucceeded ? .green : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("服务端地址")
            } footer: {
                Text("填写对端的 WebSocket 服务端地址（ws:// 或 wss://，也可以只填 192.168.1.10:8766）。开启后，账号资料或设置变化会在约 1 秒内推给对端；连接失败或断开时会自动重连，期间照常使用云同步页里的手动上传和拉取。只传账号资料和设置，不含 Cookie、密码与登录状态。")
            }

            Section {
                Toggle("本机作为服务端共享", isOn: $isHosting)
                    .onChange(of: isHosting) { _, _ in
                        hostCopyMessage = ""
                        saveSettings()
                    }
                if case let .listening(port) = manager.serverState {
                    if let ip = LocalTransferClient.localAddress(),
                       let link = manager.server.shareURL(address: ip) {
                        QRCodeImage(text: link)
                            .frame(maxWidth: 200)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        LabeledContent("服务端地址") {
                            Text(link)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                                .multilineTextAlignment(.trailing)
                        }
                        Button {
                            UIPasteboard.general.string = link
                            hostCopyMessage = "已复制服务端地址"
                        } label: {
                            Label("复制服务端地址", systemImage: "doc.on.clipboard")
                        }
                    } else {
                        Text("请先让这台设备连上同一个 Wi-Fi，再让另一台设备填写上面的地址。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(manager.connectedClients > 0
                        ? "已有 \(manager.connectedClients) 台设备连接到本机服务（端口 \(port)）。"
                        : "还没有设备连接到本机服务（端口 \(port)）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !hostCopyMessage.isEmpty {
                        Text(hostCopyMessage)
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                } else if case let .failed(message) = manager.serverState {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if isHosting {
                    Text("正在开启本机服务…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("本机服务（局域网直传）")
            } footer: {
                Text("开启后，同一 Wi-Fi 下的另一台设备把这台手机显示的地址填到「服务端地址」即可连接；两边谁改了账号资料或设置都会在几秒内推给对方。关闭后停止监听，地址和二维码只在本机共享期间有效。")
            }

            Section {
                LabeledContent("连接状态") {
                    Text(manager.statusText)
                        .font(.footnote)
                        .foregroundStyle(statusColor)
                        .multilineTextAlignment(.trailing)
                }
                if let lastSentAt = manager.lastSentAt {
                    LabeledContent("上次推送") {
                        Text(Self.relativeText(lastSentAt))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if let lastReceivedAt = manager.lastReceivedAt {
                    LabeledContent("上次收到") {
                        Text(Self.relativeText(lastReceivedAt))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if let error = manager.lastError, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("实时状态")
            } footer: {
                Text("实时通道只发送账号资料和设置，不含 Cookie、密码与登录状态；连接失败时会在后台重试，也可以回到云同步页使用现有的手动上传和下载。")
            }

            Section {
                if let reason = log.lastFailureReason, let date = log.lastFailureAt {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("最近一次失败")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(reason)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(Self.relativeText(date))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if log.entries.isEmpty {
                    Text("还没有连接或推送记录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(log.entries) { event in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: event.kind.symbolName)
                                .foregroundStyle(event.kind.tint)
                                .frame(width: 18, alignment: .center)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.kind.title)
                                    .font(.footnote.weight(.semibold))
                                Text(event.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Text(Self.relativeText(event.date))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
                Button(role: .destructive) {
                    log.clear()
                } label: {
                    Label("清空通道记录", systemImage: "trash")
                }
                .disabled(log.entries.isEmpty && log.lastFailureReason == nil)
            } header: {
                Text("连接与推送记录")
            } footer: {
                Text("只记录实时通道的连接、断开、重连与推送结果，保留最近一次失败的原因和时间；清空只删除这些记录，不改账号资料、设置、服务端地址、手动上传下载或现有的同步备份。")
            }
        }
        .navigationTitle("实时同步")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            address = RealtimeSyncSettings.address
            isEnabled = RealtimeSyncSettings.isEnabled
            isHosting = RealtimeSyncSettings.isHosting
            manager.activate()
        }
        .onDisappear {
            saveSettings()
        }
    }

    private var statusColor: Color {
        switch manager.state {
        case .connected:
            return .green
        case .failed:
            return .red
        case .connecting, .waiting:
            return .orange
        case .off:
            if isHosting {
                if case .listening = manager.serverState { return .green }
                if case .failed = manager.serverState { return .red }
            }
            return .gray
        }
    }

    private func saveSettings() {
        RealtimeSyncSettings.address = trimmedAddress
        RealtimeSyncSettings.isEnabled = isEnabled
        RealtimeSyncSettings.isHosting = isHosting
        manager.applySettings()
    }

    private func testConnection() {
        let raw = trimmedAddress
        guard !raw.isEmpty, !isTesting else { return }
        saveSettings()
        isTesting = true
        testSucceeded = false
        testMessage = "正在连接…"
        Task { @MainActor in
            defer { isTesting = false }
            do {
                testMessage = try await RealtimeSyncClient.test(address: raw)
                testSucceeded = true
            } catch {
                testMessage = error.localizedDescription
                testSucceeded = false
            }
        }
    }

    private static func relativeText(_ date: Date) -> String {
        AppTimeFormat.relativeFullChinese.localizedString(for: date, relativeTo: Date())
    }
}

private extension RealtimeSyncEvent.Kind {
    var title: String {
        switch self {
        case .connected:
            return "已连接"
        case .disconnected:
            return "已断开"
        case .reconnecting:
            return "等待重连"
        case .reconnected:
            return "已重连"
        case .pushed:
            return "推送成功"
        case .pushFailed:
            return "推送失败"
        }
    }

    var symbolName: String {
        switch self {
        case .connected:
            return "checkmark.circle.fill"
        case .disconnected:
            return "xmark.circle.fill"
        case .reconnecting:
            return "arrow.triangle.2.circlepath"
        case .reconnected:
            return "arrow.triangle.2.circlepath.circle.fill"
        case .pushed:
            return "arrow.up.circle.fill"
        case .pushFailed:
            return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .connected, .reconnected, .pushed:
            return .green
        case .disconnected:
            return .gray
        case .reconnecting:
            return .orange
        case .pushFailed:
            return .red
        }
    }
}
