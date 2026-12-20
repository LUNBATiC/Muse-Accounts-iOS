import SwiftUI

/// 局域网直传：一台手机上把加密备份开在本地，另一台扫二维码直接下载，
/// 数据不经过任何服务器。
struct LocalTransferView: View {
    let makeBackupData: () throws -> Data
    let onDownload: (Data) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var server = LocalTransferServer()
    @State private var isScanning = false
    @State private var statusMessage = ""
    @State private var isFetching = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if case let .listening(port) = server.state, let address = LocalTransferClient.localAddress(),
                       let link = server.shareURL(address: address) {
                        QRCodeImage(text: link)
                            .frame(maxWidth: 220)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        LabeledContent("地址") {
                            Text("\(address):\(port)")
                                .font(.footnote)
                                .textSelection(.enabled)
                        }
                        LabeledContent("口令") {
                            Text(server.code)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        }
                        Button(role: .destructive) {
                            server.stop()
                            statusMessage = "已停止"
                        } label: {
                            Label("停止共享", systemImage: "stop.circle")
                        }
                        if server.connectedCount > 0 {
                            Text("已经有 \(server.connectedCount) 台设备取走了备份。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        switch server.state {
                        case let .failed(message):
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        default:
                            Text("还没有开始共享。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            startSharing()
                        } label: {
                            Label("开始共享本机备份", systemImage: "wifi")
                        }
                    }
                } header: {
                    Text("从这台手机取走")
                } footer: {
                    Text("两台设备需要连在同一个 Wi-Fi 下。二维码只在这次共享有效，换了口令就作废；备份内容本身是否加密取决于「导出加密备份」里设置的密码。")
                }

                Section {
                    Button {
                        isScanning = true
                    } label: {
                        Label("扫码取回备份", systemImage: "qrcode.viewfinder")
                    }
                    .disabled(isFetching)
                    if isFetching {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在取回…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("取到这台手机")
                } footer: {
                    Text("扫到对方的二维码后会直接下载备份，再照常选择是否恢复；恢复前会先备份本机当前的账号。")
                }

                if !statusMessage.isEmpty {
                    Section {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("局域网直传")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        server.stop()
                        dismiss()
                    }
                }
            }
            .onDisappear {
                server.stop()
            }
            .sheet(isPresented: $isScanning) {
                QRScannerView { value in
                    isScanning = false
                    fetch(value)
                } onCancel: {
                    isScanning = false
                }
                .ignoresSafeArea()
            }
        }
    }

    private func startSharing() {
        do {
            let data = try makeBackupData()
            Task {
                await server.start(payload: data)
                if case let .failed(message) = server.state {
                    statusMessage = message
                } else {
                    statusMessage = "正在共享，等待另一台设备扫码"
                }
            }
        } catch {
            statusMessage = "生成备份失败：\(error.localizedDescription)"
        }
    }

    private func fetch(_ address: String) {
        isFetching = true
        Task {
            defer { isFetching = false }
            do {
                let data = try await LocalTransferClient.download(from: address)
                server.stop()
                onDownload(data)
                statusMessage = "已取回 \(data.count) 字节，接下来会照常询问是否恢复。"
                dismiss()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}
