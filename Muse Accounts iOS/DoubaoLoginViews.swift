import SwiftUI

/// 小豆的两种登录入口：App 扫码（显示二维码并轮询）和手机号验证码。
/// 两种方式都只把登录 Cookie 写进这个账号自己的网页存储。
enum DoubaoLoginSheet: Identifiable {
    case qr
    case phone

    var id: String {
        switch self {
        case .qr: return "qr"
        case .phone: return "phone"
        }
    }
}

struct DoubaoQRCodeSheet: View {
    let profileID: UUID
    var onLoggedIn: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var qrCode: DoubaoQRCode?
    @State private var statusText = "正在获取二维码…"
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var isConfirmed = false
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if isConfirmed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.green)
                    Text("已登录小豆")
                        .font(.headline)
                    Text("正在读取最近会话与额度…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else if let qrCode {
                    QRCodeImage(text: qrCode.content)
                        .frame(maxWidth: 240, maxHeight: 240)
                        .padding(12)
                        .background(
                            Color.white,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .accessibilityLabel("小豆登录二维码")
                    Text("请用小豆 App 扫一扫")
                        .font(.headline)
                    Text(statusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                    Button {
                        Haptics.buttonTap()
                        loadQRCode()
                    } label: {
                        Label("刷新二维码", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoading)
                } else {
                    ProgressView()
                    Text(statusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                        Button {
                            Haptics.buttonTap()
                            loadQRCode()
                        } label: {
                            Label("重新获取", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .background(AppPageBackdrop())
            .navigationTitle("小豆扫码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { loadQRCode() }
            .onDisappear { pollTask?.cancel() }
        }
    }

    private func loadQRCode() {
        pollTask?.cancel()
        isLoading = true
        isConfirmed = false
        qrCode = nil
        errorMessage = nil
        statusText = "正在获取二维码…"
        pollTask = Task { @MainActor in
            switch await DoubaoLogin.requestQRCode(profileID: profileID) {
            case .success(let code):
                if Task.isCancelled { return }
                qrCode = code
                isLoading = false
                statusText = "等待用小豆 App 扫码"
                await poll(qrID: code.qrID, expiresAt: code.expiresAt)
            case .needsAuth(let message), .unavailable(let message):
                if Task.isCancelled { return }
                isLoading = false
                errorMessage = message
                statusText = "获取二维码失败"
            }
        }
    }

    private func poll(qrID: String, expiresAt: Date?) async {
        let deadline = expiresAt ?? Date().addingTimeInterval(180)
        while !Task.isCancelled {
            if Date() >= deadline {
                statusText = "二维码已过期，请刷新"
                return
            }
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return
            }
            if Task.isCancelled { return }
            let outcome = await DoubaoLogin.pollQRCode(profileID: profileID, qrID: qrID)
            if Task.isCancelled { return }
            switch outcome {
            case .waiting:
                statusText = "等待用小豆 App 扫码"
            case .scanned:
                statusText = "已扫码，请在手机上确认登录"
            case .confirmed:
                isConfirmed = true
                statusText = "已确认登录"
                onLoggedIn()
                return
            case .expired:
                statusText = "二维码已过期，请刷新"
                return
            case .failed(let message):
                errorMessage = message
                statusText = "二维码轮询失败"
                return
            }
        }
    }
}

struct DoubaoPhoneLoginSheet: View {
    let profileID: UUID
    var onLoggedIn: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    @State private var code = ""
    @State private var isSendingCode = false
    @State private var isLoggingIn = false
    @State private var notice: String?
    @State private var errorMessage: String?
    @State private var cooldown = 0
    @State private var cooldownTask: Task<Void, Never>?

    private var normalizedPhone: String? {
        DoubaoLogin.normalizedPhone(phone)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        .textInputAutocapitalization(.never)
                        .disabled(isLoggingIn)
                } footer: {
                    Text("验证码会发送到这个小豆账号绑定的手机号。")
                }
                Section {
                    TextField("短信验证码", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .disabled(isLoggingIn)
                    Button {
                        Haptics.buttonTap()
                        sendCode()
                    } label: {
                        HStack(spacing: 8) {
                            if isSendingCode {
                                ProgressView()
                                    .scaleEffect(0.8)
                            }
                            Text(sendButtonTitle)
                        }
                    }
                    .disabled(
                        isSendingCode
                            || isLoggingIn
                            || cooldown > 0
                            || normalizedPhone == nil
                    )
                }
                if let notice {
                    Section {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    Button {
                        Haptics.buttonTap()
                        login()
                    } label: {
                        HStack(spacing: 8) {
                            if isLoggingIn {
                                ProgressView()
                                    .scaleEffect(0.8)
                            }
                            Text(isLoggingIn ? "正在登录…" : "登录")
                        }
                    }
                    .disabled(
                        isLoggingIn
                            || isSendingCode
                            || normalizedPhone == nil
                            || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                } footer: {
                    Text("登录成功后，Cookie 只保存在这个账号自己的网页存储里。")
                }
            }
            .navigationTitle("小豆手机号登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onDisappear { cooldownTask?.cancel() }
        }
    }

    private var sendButtonTitle: String {
        if isSendingCode { return "正在发送…" }
        if cooldown > 0 { return "重新获取（\(cooldown)s）" }
        return "获取验证码"
    }

    private func sendCode() {
        guard let phone = normalizedPhone else {
            errorMessage = "请输入正确的手机号"
            return
        }
        errorMessage = nil
        notice = nil
        isSendingCode = true
        Task { @MainActor in
            let outcome = await DoubaoLogin.sendSMSCode(profileID: profileID, phone: phone)
            isSendingCode = false
            switch outcome {
            case .success(let message):
                notice = message
                startCooldown()
            case .needsAuth(let message), .unavailable(let message):
                errorMessage = message
            }
        }
    }

    private func startCooldown() {
        cooldownTask?.cancel()
        cooldown = DoubaoLogin.smsCooldownSeconds
        cooldownTask = Task { @MainActor in
            while cooldown > 0 {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                if Task.isCancelled { return }
                cooldown -= 1
            }
        }
    }

    private func login() {
        guard let phone = normalizedPhone else {
            errorMessage = "请输入正确的手机号"
            return
        }
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCode.isEmpty else {
            errorMessage = "请输入短信验证码"
            return
        }
        errorMessage = nil
        notice = nil
        isLoggingIn = true
        Task { @MainActor in
            let outcome = await DoubaoLogin.loginWithSMSCode(
                profileID: profileID,
                phone: phone,
                code: cleanCode
            )
            isLoggingIn = false
            switch outcome {
            case .success(let message):
                notice = message
                onLoggedIn()
            case .needsAuth(let message), .unavailable(let message):
                errorMessage = message
            }
        }
    }
}
