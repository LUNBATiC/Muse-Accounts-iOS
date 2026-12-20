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
    @State private var statusMessage = ""
    @State private var isBusy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://dav.example.com/remote.php/dav/files/me/Muse/", text: $folder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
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
                    Text("只支持 https 地址，例如坚果云、Nextcloud、AList 或 NAS 的 WebDAV 入口。应用密码只保存在本机钥匙串。")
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
        }
    }

    private func saveSettings() {
        WebDAVSettings.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        WebDAVSettings.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        WebDAVSettings.password = password
        let name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        WebDAVSettings.filename = name.isEmpty ? "Muse-Accounts-Backup.json" : name
    }

    private func testConnection() {
        saveSettings()
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "正在连接…"
        Task {
            defer { isBusy = false }
            do {
                statusMessage = try await WebDAVClient.test(WebDAVSettings.config)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func upload() {
        saveSettings()
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "正在上传…"
        Task {
            defer { isBusy = false }
            do {
                let data = try makeBackupData()
                statusMessage = try await WebDAVClient.upload(WebDAVSettings.config, data: data)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func download() {
        saveSettings()
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "正在下载…"
        Task {
            defer { isBusy = false }
            do {
                let data = try await WebDAVClient.download(WebDAVSettings.config)
                statusMessage = "已下载 \(data.count) 字节，接下来请在导入界面确认。"
                dismiss()
                onDownload(data)
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}
