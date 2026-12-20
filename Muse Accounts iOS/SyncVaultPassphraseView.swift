import SwiftUI

/// 设置或更换云同步的加密口令；口令只进钥匙串，不上传。
struct SyncVaultPassphraseView: View {
    let isReplacing: Bool
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("加密口令", text: $passphrase)
                    SecureField("再输入一次", text: $confirmation)
                } header: {
                    Text(isReplacing ? "更换加密口令" : "设置加密口令")
                } footer: {
                    Text("口令只保存在这台手机的钥匙串里，不会上传。换新手机时填写同一个口令才能解开云端备份；忘记口令后云端内容无法恢复。")
                }

                if isReplacing {
                    Section {
                        Text("更换口令后请马上上传一次，否则云端旧备份仍然只有旧口令能解开。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(isReplacing ? "更换加密口令" : "加密同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(passphrase.count < SyncVault.minimumPassphraseLength)
                }
            }
        }
    }

    private func save() {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= SyncVault.minimumPassphraseLength else {
            message = VaultMessage.tooShort
            return
        }
        guard trimmed == confirmation.trimmingCharacters(in: .whitespacesAndNewlines) else {
            message = "两次输入的口令不一致。"
            return
        }
        do {
            try SyncVault.setPassphrase(trimmed)
            passphrase = ""
            confirmation = ""
            onSaved()
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }

    private enum VaultMessage {
        static let tooShort = "口令至少需要 \(SyncVault.minimumPassphraseLength) 个字符。"
    }
}
