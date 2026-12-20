import SwiftUI

/// Hands the sync setup to another phone: a QR code of the server address and the signed-in
/// email, and a scanner that reads one back. Nothing here changes an account or a setting.
struct SyncQRCodeSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var isScanning = false
    @State private var scannedText: String?
    @State private var copiedNotice: String?

    private var payload: String {
        var components = URLComponents()
        components.scheme = AccountDeepLink.scheme
        components.host = "sync"
        var items = [URLQueryItem(name: "url", value: SyncClient.baseURL.absoluteString)]
        if let email = SyncClient.storedEmail(), !email.isEmpty {
            items.append(URLQueryItem(name: "email", value: email))
        }
        components.queryItems = items
        return components.string ?? SyncClient.baseURL.absoluteString
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    QRCodeImage(text: payload)
                        .frame(maxWidth: 240)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                } footer: {
                    Text("用另一台设备扫描即可看到同步服务器与登录邮箱。二维码只包含这两项，不含密码，也不含任何账号内容。")
                }

                Section {
                    LabeledContent("同步服务器") {
                        Text(SyncClient.baseURL.absoluteString)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                    LabeledContent("登录邮箱") {
                        Text(SyncClient.storedEmail() ?? "未登录")
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                    Button {
                        UIPasteboard.general.string = SyncClient.baseURL.absoluteString
                        copiedNotice = "已复制服务器地址"
                    } label: {
                        Label("复制服务器地址", systemImage: "doc.on.doc")
                    }
                }

                Section {
                    Button {
                        isScanning = true
                    } label: {
                        Label("扫描二维码", systemImage: "qrcode.viewfinder")
                    }
                    if let scannedText {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("扫到：")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(scannedText)
                                .font(.footnote)
                                .textSelection(.enabled)
                            Button("复制这段内容") {
                                UIPasteboard.general.string = scannedText
                                copiedNotice = "已复制扫描到的内容"
                            }
                            .font(.footnote)
                        }
                    }
                } footer: {
                    Text("扫描只读取内容并显示出来，不会自动改动任何设置。")
                }

                if let copiedNotice {
                    Section {
                        Text(copiedNotice)
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }
            }
            .navigationTitle("同步二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $isScanning) {
                QRScannerView { value in
                    scannedText = value
                    isScanning = false
                } onCancel: {
                    isScanning = false
                }
                .ignoresSafeArea()
            }
        }
    }
}
