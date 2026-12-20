import SwiftUI

/// Asks for the backup password before opening or sealing an encrypted file.
struct BackupPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let message: String
    let confirmTitle: String
    /// Shown when opening a file, which knows how many accounts it holds.
    let profileCount: Int?

    @State private var password = ""
    @State private var confirmation = ""
    @FocusState private var isFieldFocused: Bool

    let onConfirm: (String) -> Void

    private var isCreating: Bool { profileCount == nil }

    private var trimmedPassword: String {
        password.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canConfirm: Bool {
        guard trimmedPassword.count >= EncryptedBackup.minimumPasswordLength else { return false }
        if isCreating {
            return trimmedPassword == confirmation.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("密码", text: $password)
                        .focused($isFieldFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if isCreating {
                        SecureField("再次输入密码", text: $confirmation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text(title)
                } footer: {
                    Text(message)
                }

                if isCreating, !trimmedPassword.isEmpty, !canConfirm {
                    Section {
                        Text("两次输入的密码不一致，或不足 \(EncryptedBackup.minimumPasswordLength) 个字符。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle) {
                        let value = trimmedPassword
                        dismiss()
                        onConfirm(value)
                    }
                    .disabled(!canConfirm)
                }
            }
            .onAppear { isFieldFocused = true }
        }
        .presentationDetents([.medium])
    }
}
