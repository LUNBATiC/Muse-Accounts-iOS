import SwiftUI

/// GitHub Gist 与通用 HTTP 端点的同步界面：保存令牌和地址、测试连接，
/// 上传前用现有的加密备份流程加密，下载后交回现有的导入流程确认。
struct GistHTTPSyncView: View {
    @Environment(\.dismiss) private var dismiss

    let profileCount: Int
    let makeBackupData: () throws -> Data
    let onDownload: (Data) -> Void

    @State private var gistToken = GistSyncSettings.token
    @State private var gistAddress = GistSyncSettings.address
    @State private var gistStatus = ""
    @State private var gistBusy = false

    @State private var httpAddress = HTTPSyncSettings.address
    @State private var httpToken = HTTPSyncSettings.token
    @State private var httpStatus = ""
    @State private var httpBusy = false

    @State private var pendingUpload: UploadTarget?

    private enum UploadTarget: String, Identifiable, Equatable {
        case gist
        case http

        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Form {
                gistSection
                httpSection
            }
            .navigationTitle("Gist 与 HTTP 同步")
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
            .sheet(item: $pendingUpload) { target in
                BackupPasswordSheet(
                    title: "设置备份密码",
                    message: target == .gist
                        ? "上传到 Gist 的备份会用这个密码加密，只有输入同一密码才能打开。密码不会保存在任何地方。"
                        : "上传到 HTTP 端点的备份会用这个密码加密，只有输入同一密码才能打开。密码不会保存在任何地方。",
                    confirmTitle: "加密并上传",
                    profileCount: nil
                ) { password in
                    switch target {
                    case .gist:
                        uploadGist(password: password)
                    case .http:
                        uploadHTTP(password: password)
                    }
                }
            }
        }
    }

    private var trimmedGistToken: String {
        gistToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedGistAddress: String {
        gistAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedHTTPAddress: String {
        httpAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - GitHub Gist

    @ViewBuilder
    private var gistSection: some View {
        Section {
            SecureField("GitHub 令牌（需要 gist 权限）", text: $gistToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Gist 地址或 ID（可留空）", text: $gistAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button {
                testGist()
            } label: {
                Label("测试 Gist 连接", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(gistBusy || trimmedGistToken.isEmpty)
            Button {
                pendingUpload = .gist
            } label: {
                Label("上传加密备份到 Gist", systemImage: "arrow.up.doc")
            }
            .disabled(gistBusy || trimmedGistToken.isEmpty)
            Button {
                downloadGist()
            } label: {
                Label("从 Gist 下载", systemImage: "arrow.down.doc")
            }
            .disabled(gistBusy || trimmedGistToken.isEmpty || trimmedGistAddress.isEmpty)
            if !gistStatus.isEmpty {
                Text(gistStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("GitHub Gist")
        } footer: {
            Text("在 GitHub 设置里创建带 gist 权限的个人访问令牌；令牌只保存在本机钥匙串，地址保存在本机。地址留空时第一次上传会自动创建一个私有 Gist，并把地址记下来。上传前输入备份密码加密，下载后由导入界面输入同一密码打开，沿用现有的加密备份。")
        }
    }

    private func testGist() {
        saveSettings()
        guard !gistBusy else { return }
        gistBusy = true
        gistStatus = "正在连接 GitHub…"
        let config = GistSyncSettings.config
        Task {
            defer { gistBusy = false }
            do {
                gistStatus = try await GistSyncClient.test(config)
            } catch {
                gistStatus = error.localizedDescription
            }
        }
    }

    private func uploadGist(password: String) {
        saveSettings()
        guard !gistBusy else { return }
        gistBusy = true
        gistStatus = "正在加密并上传到 Gist…"
        let config = GistSyncSettings.config
        let count = profileCount
        let builder = makeBackupData
        Task {
            defer { gistBusy = false }
            do {
                let plain = try builder()
                let sealed = try EncryptedBackup.encrypt(
                    plain,
                    password: password,
                    profileCount: count
                )
                let result = try await GistSyncClient.upload(config, data: sealed)
                if let address = result.address, !address.isEmpty {
                    gistAddress = address
                    GistSyncSettings.address = address
                }
                gistStatus = result.message
            } catch {
                gistStatus = error.localizedDescription
            }
        }
    }

    private func downloadGist() {
        saveSettings()
        guard !gistBusy else { return }
        gistBusy = true
        gistStatus = "正在从 Gist 下载…"
        let config = GistSyncSettings.config
        Task {
            defer { gistBusy = false }
            do {
                let data = try await GistSyncClient.download(config)
                gistStatus = "已下载 \(data.count) 字节，接下来请在导入界面确认。"
                dismiss()
                onDownload(data)
            } catch {
                gistStatus = error.localizedDescription
            }
        }
    }

    // MARK: - 通用 HTTP 端点

    @ViewBuilder
    private var httpSection: some View {
        Section {
            TextField("https://example.com/muse-backup.json", text: $httpAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            SecureField("访问令牌（可选）", text: $httpToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                testHTTP()
            } label: {
                Label("测试 HTTP 端点连接", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(httpBusy || trimmedHTTPAddress.isEmpty)
            Button {
                pendingUpload = .http
            } label: {
                Label("上传加密备份到 HTTP 端点", systemImage: "arrow.up.doc")
            }
            .disabled(httpBusy || trimmedHTTPAddress.isEmpty)
            Button {
                downloadHTTP()
            } label: {
                Label("从 HTTP 端点下载", systemImage: "arrow.down.doc")
            }
            .disabled(httpBusy || trimmedHTTPAddress.isEmpty)
            if !httpStatus.isEmpty {
                Text(httpStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("通用 HTTP 端点")
        } footer: {
            Text("支持 http 与 https 地址；令牌可选，填写后会以 Bearer 放进请求头，同样只保存在本机钥匙串。上传用 PUT 覆盖这个地址，下载用 GET 读取；上传前输入备份密码加密，下载后由导入界面输入同一密码打开，沿用现有的加密备份。")
        }
    }

    private func testHTTP() {
        saveSettings()
        guard !httpBusy else { return }
        httpBusy = true
        httpStatus = "正在连接 HTTP 端点…"
        let config = HTTPSyncSettings.config
        Task {
            defer { httpBusy = false }
            do {
                httpStatus = try await HTTPSyncClient.test(config)
            } catch {
                httpStatus = error.localizedDescription
            }
        }
    }

    private func uploadHTTP(password: String) {
        saveSettings()
        guard !httpBusy else { return }
        httpBusy = true
        httpStatus = "正在加密并上传到 HTTP 端点…"
        let config = HTTPSyncSettings.config
        let count = profileCount
        let builder = makeBackupData
        Task {
            defer { httpBusy = false }
            do {
                let plain = try builder()
                let sealed = try EncryptedBackup.encrypt(
                    plain,
                    password: password,
                    profileCount: count
                )
                httpStatus = try await HTTPSyncClient.upload(config, data: sealed)
            } catch {
                httpStatus = error.localizedDescription
            }
        }
    }

    private func downloadHTTP() {
        saveSettings()
        guard !httpBusy else { return }
        httpBusy = true
        httpStatus = "正在从 HTTP 端点下载…"
        let config = HTTPSyncSettings.config
        Task {
            defer { httpBusy = false }
            do {
                let data = try await HTTPSyncClient.download(config)
                httpStatus = "已下载 \(data.count) 字节，接下来请在导入界面确认。"
                dismiss()
                onDownload(data)
            } catch {
                httpStatus = error.localizedDescription
            }
        }
    }

    // MARK: - 保存设置

    private func saveSettings() {
        GistSyncSettings.token = trimmedGistToken
        GistSyncSettings.address = trimmedGistAddress
        HTTPSyncSettings.address = trimmedHTTPAddress
        HTTPSyncSettings.token = httpToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
