import SwiftUI

/// Login and sync controls for the remote backup server.
struct SyncAccountView: View {
    @Environment(\.dismiss) private var dismiss
    let profiles: [MuseProfile]
    let onUpload: () async -> String
    let onDownload: () async -> String

    @State private var email = ""
    @State private var password = ""
    @State private var loggedInEmail: String?
    @State private var statusMessage = ""
    @State private var isWorking = false
    @State private var hasVaultPassphrase = SyncVault.hasPassphrase
    @State private var isShowingVaultPassphrase = false
    @State private var isReplacingVaultPassphrase = false
    @AppStorage("muse-accounts:ios:sync-message-previews:v1") private var syncsMessagePreviews = true
    @AppStorage(SyncScope.storageKey) private var syncScopeRaw = ""

    var body: some View {
        NavigationStack {
            Form {
                if let loggedInEmail {
                    Section("已登录") {
                        Label(loggedInEmail, systemImage: "person.crop.circle")
                        if let expiryText {
                            Text(expiryText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            Task {
                                isWorking = true
                                statusMessage = await onUpload()
                                isWorking = false
                            }
                        } label: {
                            Label("立即上传到云端", systemImage: "icloud.and.arrow.up")
                        }
                        .disabled(isWorking)
                        Button {
                            Task {
                                isWorking = true
                                statusMessage = await onDownload()
                                isWorking = false
                            }
                        } label: {
                            Label("从云端拉取", systemImage: "icloud.and.arrow.down")
                        }
                        .disabled(isWorking)
                    }
                } else {
                    Section("登录云同步") {
                        TextField("邮箱", text: $email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("密码（至少 8 位）", text: $password)
                    }
                }

                Section {
                    Toggle("上传消息预览", isOn: $syncsMessagePreviews)
                } footer: {
                    Text("开启时消息预览会随账号一起上传；关闭后只上传账号资料，预览只留在本机。账号列表和设置会备份到云端，重装 App 后登录同一个邮箱即可找回。网站本身的登录状态不包含在内。")
                }

                Section {
                    NavigationLink {
                        SyncScopeView(profiles: profiles)
                    } label: {
                        HStack {
                            Label("同步范围", systemImage: "checklist")
                            Spacer()
                            Text(scopeSummary)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("默认同步全部账号；只勾选几个账号时，其他账号只留在这台手机上，不会上传。")
                }

                Section {
                    if hasVaultPassphrase {
                        Label("已开启", systemImage: "lock.shield")
                        Button {
                            isReplacingVaultPassphrase = true
                            isShowingVaultPassphrase = true
                        } label: {
                            Label("更换加密口令", systemImage: "key")
                        }
                        Button(role: .destructive) {
                            SyncVault.clearPassphrase()
                            hasVaultPassphrase = false
                            statusMessage = "已关闭加密，下一次上传会是明文备份"
                        } label: {
                            Label("关闭加密", systemImage: "lock.open")
                        }
                    } else {
                        Button {
                            isReplacingVaultPassphrase = false
                            isShowingVaultPassphrase = true
                        } label: {
                            Label("设置加密口令", systemImage: "lock.shield")
                        }
                    }
                } header: {
                    Text("端到端加密")
                } footer: {
                    Text("开启后，备注、消息预览和头像会先在手机上加密再上传，服务器只能看到密文。账号名称、分组和网站地址仍是明文，方便在其他设备上认出列表。换新手机时填写同一个口令即可解开。")
                }

                if !statusMessage.isEmpty {
                    Section {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    if loggedInEmail == nil {
                        Button {
                            Task { await authenticate(path: .login) }
                        } label: {
                            Label("登录", systemImage: "arrow.right.circle")
                        }
                        .disabled(isWorking)

                        Button {
                            Task { await authenticate(path: .register) }
                        } label: {
                            Label("注册并登录", systemImage: "person.badge.plus")
                        }
                        .disabled(isWorking)
                    } else {
                        Button(role: .destructive) {
                            SyncClient.clearToken()
                            loggedInEmail = nil
                            statusMessage = "已退出云同步"
                        } label: {
                            Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } footer: {
                    Text("账号列表和设置会备份到云端，重装 App 后登录同一个邮箱即可找回。网站本身的登录状态不包含在内。")
                }
            }
            .navigationTitle("云同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                loggedInEmail = SyncClient.storedEmail()
                hasVaultPassphrase = SyncVault.hasPassphrase
            }
            .sheet(isPresented: $isShowingVaultPassphrase) {
                SyncVaultPassphraseView(isReplacing: isReplacingVaultPassphrase) {
                    hasVaultPassphrase = SyncVault.hasPassphrase
                    // 存好口令就立刻上传一次，云端马上变成密文。
                    Task {
                        isWorking = true
                        statusMessage = await onUpload()
                        isWorking = false
                    }
                }
            }
        }
    }

    /// 同步范围的短说明，跟着勾选实时变化。
    private var scopeSummary: String {
        guard !syncScopeRaw.isEmpty else { return "全部账号" }
        let count = SyncScope.accounts(from: profiles).count
        return count == 0 ? "未选择" : "已选 \(count) 个"
    }

    /// Says when the saved login runs out, so an expired token is not a mystery.
    private var expiryText: String? {
        guard let expiry = SyncClient.tokenExpiresAt() else { return nil }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        if expiry <= Date() {
            return "登录已过期（\(formatter.string(from: expiry))），请退出后重新登录"
        }
        return "登录有效期至 \(formatter.string(from: expiry))，到期后需要重新登录"
    }

    private var canSubmit: Bool {
        !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && password.count >= 8
    }

    private enum AuthPath {
        case login
        case register
    }

    private func authenticate(path: AuthPath) async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedEmail.contains("@") else {
            statusMessage = "请填写正确的邮箱地址"
            return
        }
        guard password.count >= 8 else {
            statusMessage = "密码至少需要 8 位"
            return
        }
        isWorking = true
        statusMessage = ""
        defer { isWorking = false }
        do {
            let response: SyncClient.AuthResponse
            switch path {
            case .login:
                response = try await SyncClient.login(email: trimmedEmail, password: password)
            case .register:
                response = try await SyncClient.register(email: trimmedEmail, password: password)
            }
            SyncClient.saveToken(response.token, email: response.email)
            loggedInEmail = response.email
            statusMessage = await onDownload()
            password = ""
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
