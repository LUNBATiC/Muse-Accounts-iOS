import SwiftUI
import UIKit

/// App 内的 MCP 服务开关：显示连接地址、随机令牌和可用的工具。
/// 服务只在 App 处于前台时监听，离开 App 前会停止。
struct MCPServerView: View {
    @ObservedObject private var server = MCPServer.shared
    @Environment(\.dismiss) private var dismiss
    @State private var copyNotice: String?
    @State private var copyNoticeTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("开启 MCP 服务", isOn: $server.isEnabled)
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                        Text(server.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("服务")
                } footer: {
                    Text("只在 App 处于前台时运行；离开 App 前会停止，回来后再按开关恢复。使用 MCP 的 Streamable HTTP（POST 到 /mcp）。")
                }

                Section {
                    if let lan = server.lanAddress {
                        addressRow(title: "同一局域网", address: lan)
                    }
                    if let local = server.localAddress {
                        addressRow(title: "这台手机上", address: local)
                    }
                    if server.lanAddress == nil, server.localAddress == nil {
                        Text("开启并回到 App 前台后，这里会显示连接地址。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("连接地址")
                } footer: {
                    Text("同一 Wi-Fi 下的设备用局域网地址；这台手机上用本机地址。地址只在服务运行时可用；局域网连不上时，请到系统设置里允许本 App 访问本地网络。")
                }

                Section {
                    Text(server.token)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    Button {
                        copy(server.token, notice: "已复制令牌")
                    } label: {
                        Label("复制令牌", systemImage: "key")
                    }
                } header: {
                    Text("访问令牌")
                } footer: {
                    Text("外部客户端要在请求头里带上 Authorization: Bearer 令牌，或 X-MCP-Token: 令牌，也可以把地址写成 …/mcp?token=令牌。令牌是随机生成的，只保存在这台手机的钥匙串里。")
                }

                Section {
                    ForEach(MCPServerTools.all, id: \.name) { tool in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(tool.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(tool.readOnly ? "只读" : "会写入")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (tool.readOnly ? Color.green : Color.orange).opacity(0.18),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(tool.readOnly ? Color.green : Color.orange)
                            }
                            Text(tool.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("可用工具")
                } footer: {
                    Text("只提供账号、用量、群聊和笔记的数据与操作，不返回密码、Cookie 或登录数据。")
                }
            }
            .navigationTitle("MCP 服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay(alignment: .bottom) {
                if let copyNotice {
                    Text(copyNotice)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 18)
                        .transition(.opacity)
                }
            }
            .onAppear {
                server.refreshForForeground()
            }
        }
    }

    private var statusColor: Color {
        switch server.state {
        case .running:
            return .green
        case .starting:
            return .yellow
        case .failed:
            return .red
        case .paused, .off:
            return .gray
        }
    }

    private func addressRow(title: String, address: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(address)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Button {
                    copy(address, notice: "已复制地址")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("复制地址")
            }
        }
    }

    private func copy(_ text: String, notice: String) {
        UIPasteboard.general.string = text
        Haptics.buttonTap()
        withAnimation(.easeOut(duration: 0.2)) {
            copyNotice = notice
        }
        copyNoticeTask?.cancel()
        copyNoticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if copyNotice == notice {
                    copyNotice = nil
                }
            }
        }
    }
}
