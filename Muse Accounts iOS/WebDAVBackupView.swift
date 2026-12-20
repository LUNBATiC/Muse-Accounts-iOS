import SwiftUI

/// The WebDAV backup screen: where the copy goes, and the two actions that move it.
/// Uploading writes one file; downloading only hands the bytes back to the normal import
/// flow, so nothing is replaced until the user confirms in that flow.
struct WebDAVBackupView: View {
    @Environment(\.dismiss) private var dismiss

    /// Builds the current backup bytes, including settings and visited pages.
    let makeBackupData: () throws -> Data
    /// Hands downloaded bytes to the app's existing import flow.
    let onDownload: (Data) -> Void

    @State private var folder = WebDAVSettings.folder
    @State private var username = WebDAVSettings.username
    @State private var password = WebDAVSettings.password
    @State private var filename = WebDAVSettings.filename
    @State private var allowSelfSigned = WebDAVSettings.allowSelfSigned
    @State private var statusMessage = ""
    @State private var isBusy = false
    @State private var pendingCertificateChange: WebDAVClient.CertificateChange?
    @State private var lastAction: LastAction?
    @State private var lastSyncAt = WebDAVSettings.lastSyncAt
    @State private var hasPinnedCertificate = WebDAVClient.hasPinnedCertificate
    @State private var trustedHosts = WebDAVClient.trustedHosts
    @State private var confirmForgetTrusted = false
    @State private var confirmClearSettings = false

    private enum LastAction {
        case test
        case upload
        case download
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        TextField("https://dav.example.com/remote.php/dav/files/me/Muse/", text: $folder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Button {
                            copyFolderAddress()
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                        }
                        .buttonStyle(.borderless)
                        .disabled(folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel("复制 WebDAV 地址")
                    }
                    TextField("用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("应用密码", text: $password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("文件名", text: $filename)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("WebDAV 文件夹")
                } footer: {
                    Text("支持 https 地址；局域网地址（例如 192.168.x.x、10.x.x.x 或以 .local 结尾的主机）也可以用 http 地址。例如坚果云、Nextcloud、AList 或 NAS 的 WebDAV 入口。应用密码只保存在本机钥匙串。")
                }

                Section {
                    Toggle("信任此服务器的自签证书", isOn: $allowSelfSigned)
                    Button(role: .destructive) {
                        confirmForgetTrusted = true
                    } label: {
                        Label("忘记已信任的证书", systemImage: "trash")
                    }
                    .disabled(isBusy || !hasPinnedCertificate)
                } footer: {
                    Text("只信任你上面填的这个地址；证书变化时会重新确认。")
                }

                Section {
                    if trustedHosts.isEmpty {
                        Text("尚未信任任何服务器")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(trustedHosts, id: \.self) { host in
                            Label(host, systemImage: "lock.shield")
                                .font(.footnote)
                        }
                    }
                } header: {
                    Text("已信任证书的服务器")
                } footer: {
                    Text("这里列出本机已信任自签证书的服务器地址，只用于显示，不会改变 WebDAV 地址或其他设置。")
                }

                Section {
                    Button {
                        testConnection()
                    } label: {
                        Label("测试连接", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(isBusy || folder.isEmpty)
                    Button {
                        upload()
                    } label: {
                        Label("上传备份到 WebDAV", systemImage: "arrow.up.doc")
                    }
                    .disabled(isBusy || folder.isEmpty)
                    Button {
                        download()
                    } label: {
                        Label("从 WebDAV 下载", systemImage: "arrow.down.doc")
                    }
                    .disabled(isBusy || folder.isEmpty)
                } footer: {
                    Text("上传用的是和本地导出相同的 JSON 格式（含账号资料与设置，不含任何会话或 Cookie）；下载后会先让你确认导入哪些工作区，再改动任何账号。")
                }

                Section {
                    Label("上次同步", systemImage: "clock")
                    Text(lastSyncText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button(role: .destructive) {
                        confirmClearSettings = true
                    } label: {
                        Label("清空 WebDAV 设置", systemImage: "trash.slash")
                    }
                    .disabled(isBusy)
                } footer: {
                    Text("只清空上面的地址、用户名、应用密码与文件名，并恢复信任开关的默认值；已信任的证书和上次同步时间保持不变。")
                }

                if !statusMessage.isEmpty {
                    Section {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("WebDAV 备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存设置") {
                        saveSettings()
                        dismiss()
                    }
                }
            }
            .alert(
                "服务器证书变了",
                isPresented: Binding(
                    get: { pendingCertificateChange != nil },
                    set: { isPresented in
                        if !isPresented {
                            pendingCertificateChange = nil
                        }
                    }
                )
            ) {
                Button("信任新证书") {
                    trustNewCertificate()
                }
                Button("取消", role: .cancel) {
                    cancelNewCertificate()
                }
            } message: {
                Text(certificateChangeMessage)
            }
            .confirmationDialog(
                "忘记已信任的证书？",
                isPresented: $confirmForgetTrusted,
                titleVisibility: .visible
            ) {
                Button("忘记", role: .destructive) {
                    forgetTrustedCertificates()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只清除本机保存的证书指纹，下次连接这个服务器时会重新确认证书。WebDAV 地址和其他设置都不会改变。")
            }
            .confirmationDialog(
                "清空 WebDAV 设置？",
                isPresented: $confirmClearSettings,
                titleVisibility: .visible
            ) {
                Button("清空", role: .destructive) {
                    clearWebDAVSettings()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会清空 WebDAV 文件夹地址、用户名、应用密码和文件名，并把「信任此服务器的自签证书」恢复为默认关闭。已信任的证书指纹、上次同步时间、账号、资料、模板、预览和 Muse 会话都不会改变。")
            }
        }
    }

    private var certificateChangeMessage: String {
        guard let change = pendingCertificateChange else { return "" }
        return "\(change.host) 的服务器证书和上次保存的不一样。确认这是你的服务器后可以信任它；否则请点取消。"
    }

    /// The last successful sync as a readable relative time, or 尚未同步.
    private var lastSyncText: String {
        guard let lastSyncAt else { return "尚未同步" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: lastSyncAt, relativeTo: Date())
    }

    /// Copies the address typed above to the clipboard and shows a short notice.
    /// Only the typed text is read; no setting or stored data changes.
    private func copyFolderAddress() {
        let address = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        UIPasteboard.general.string = address
        Haptics.buttonTap()
        statusMessage = "已复制 WebDAV 地址到剪贴板。"
    }

    private func saveSettings() {
        WebDAVSettings.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        WebDAVSettings.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        WebDAVSettings.password = password
        let name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        WebDAVSettings.filename = name.isEmpty ? "Muse-Accounts-Backup.json" : name
        WebDAVSettings.allowSelfSigned = allowSelfSigned
    }

    private func trustNewCertificate() {
        guard let change = pendingCertificateChange else { return }
        WebDAVClient.trustChangedCertificate(change)
        hasPinnedCertificate = WebDAVClient.hasPinnedCertificate
        trustedHosts = WebDAVClient.trustedHosts
        pendingCertificateChange = nil
        switch lastAction {
        case .test:
            testConnection()
        case .upload:
            upload()
        case .download:
            download()
        case .none:
            break
        }
    }

    private func cancelNewCertificate() {
        if let change = pendingCertificateChange {
            WebDAVClient.cancelChangedCertificate(change)
        }
        pendingCertificateChange = nil
    }

    /// Forgets the remembered certificate; the next connection asks again.
    private func forgetTrustedCertificates() {
        WebDAVClient.forgetTrustedCertificates()
        hasPinnedCertificate = WebDAVClient.hasPinnedCertificate
        trustedHosts = WebDAVClient.trustedHosts
        pendingCertificateChange = nil
        statusMessage = "已忘记已信任的证书，下次连接会重新确认。"
    }

    /// Clears only the WebDAV settings and restores the trust toggle to its
    /// default. Trusted certificates, last sync time and app data stay as they are.
    private func clearWebDAVSettings() {
        WebDAVSettings.folder = ""
        WebDAVSettings.username = ""
        WebDAVSettings.password = ""
        WebDAVSettings.filename = "Muse-Accounts-Backup.json"
        WebDAVSettings.allowSelfSigned = false
        folder = ""
        username = ""
        password = ""
        filename = "Muse-Accounts-Backup.json"
        allowSelfSigned = false
        pendingCertificateChange = nil
        statusMessage = "已清空 WebDAV 设置，已信任的证书和上次同步时间保持不变。"
    }

    /// Records when an upload or download last succeeded.
    private func recordSyncSuccess() {
        let now = Date()
        WebDAVSettings.lastSyncAt = now
        lastSyncAt = now
    }

    private func handle(_ error: Error, action: LastAction) {
        if let webdavError = error as? WebDAVClient.WebDAVError,
           case .certificateChanged(let change) = webdavError {
            lastAction = action
            pendingCertificateChange = change
            statusMessage = webdavError.errorDescription ?? "服务器证书变了，需要重新确认。"
            return
        }
        statusMessage = error.localizedDescription
    }

    private func testConnection() {
        saveSettings()
        guard !isBusy else { return }
        lastAction = .test
        isBusy = true
        statusMessage = "正在连接…"
        Task {
            defer {
                isBusy = false
                hasPinnedCertificate = WebDAVClient.hasPinnedCertificate
                trustedHosts = WebDAVClient.trustedHosts
            }
            do {
                statusMessage = try await WebDAVClient.test(WebDAVSettings.config)
            } catch {
                handle(error, action: .test)
            }
        }
    }

    private func upload() {
        saveSettings()
        guard !isBusy else { return }
        lastAction = .upload
        isBusy = true
        statusMessage = "正在上传…"
        Task {
            defer {
                isBusy = false
                hasPinnedCertificate = WebDAVClient.hasPinnedCertificate
                trustedHosts = WebDAVClient.trustedHosts
            }
            do {
                let data = try makeBackupData()
                statusMessage = try await WebDAVClient.upload(WebDAVSettings.config, data: data)
                recordSyncSuccess()
            } catch {
                handle(error, action: .upload)
            }
        }
    }

    private func download() {
        saveSettings()
        guard !isBusy else { return }
        lastAction = .download
        isBusy = true
        statusMessage = "正在下载…"
        Task {
            defer {
                isBusy = false
                hasPinnedCertificate = WebDAVClient.hasPinnedCertificate
                trustedHosts = WebDAVClient.trustedHosts
            }
            do {
                let data = try await WebDAVClient.download(WebDAVSettings.config)
                recordSyncSuccess()
                statusMessage = "已下载 \(data.count) 字节，接下来请在导入界面确认。"
                dismiss()
                onDownload(data)
            } catch {
                handle(error, action: .download)
            }
        }
    }
}
