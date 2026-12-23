import ImageIO
import PhotosUI
import SwiftUI
import UIKit

@MainActor
struct ProfileEditorView: View {
    let profile: MuseProfile?
    let onSave: (String, String, String, Data?, String, ProfileProxySettings, ProfileWebIdentity) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var templates = NoteTemplateStore.shared
    @ObservedObject private var proxyPools = ProfileProxyPoolStore.shared
    @State private var name: String
    @State private var note: String
    @State private var group: String
    @State private var avatarData: Data?
    @State private var siteAddress: String
    @State private var usesCustomSite: Bool
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var usesProxy: Bool
    @State private var proxySource: ProfileProxySource
    @State private var proxyKind: ProfileProxyKind
    @State private var proxyHost: String
    @State private var proxyPort: String
    @State private var proxyUsername: String
    @State private var proxyPassword: String
    @State private var proxyPoolID: UUID?
    @State private var proxyPoolMode: ProfileProxyPoolMode
    @State private var proxyFixedNodeID: UUID?
    @State private var isTestingProxy = false
    @State private var proxyTestResult: ProfileProxyTestResult?
    @State private var webTimeZone: String
    @State private var webLanguage: String
    @State private var webUserAgent: String

    init(
        profile: MuseProfile?,
        onSave: @escaping (String, String, String, Data?, String, ProfileProxySettings, ProfileWebIdentity) -> Void
    ) {
        self.profile = profile
        self.onSave = onSave
        let site = profile?.siteAddress ?? ""
        let proxy = ProfileProxyStore.shared.settings(for: profile?.id)
        _name = State(initialValue: profile?.name ?? "")
        _note = State(initialValue: profile?.note ?? (profile == nil ? (DefaultNoteTemplate.current?.text ?? "") : ""))
        _group = State(initialValue: profile?.group ?? "")
        _avatarData = State(initialValue: profile?.avatarData)
        _siteAddress = State(initialValue: site)
        _usesCustomSite = State(initialValue: profile.map { !MuseSite.isMuse($0.siteAddress) } ?? false)
        _usesProxy = State(initialValue: proxy.isEnabled)
        _proxySource = State(initialValue: proxy.source)
        _proxyKind = State(initialValue: proxy.kind)
        _proxyHost = State(initialValue: proxy.host)
        _proxyPort = State(initialValue: proxy.port.map(String.init) ?? "")
        _proxyUsername = State(initialValue: proxy.username)
        _proxyPassword = State(initialValue: proxy.password)
        _proxyPoolID = State(initialValue: proxy.poolID)
        _proxyPoolMode = State(initialValue: proxy.poolMode)
        _proxyFixedNodeID = State(initialValue: proxy.fixedNodeID)
        _webTimeZone = State(initialValue: profile?.webTimeZone ?? "")
        _webLanguage = State(initialValue: profile?.webLanguage ?? "")
        _webUserAgent = State(initialValue: profile?.webUserAgent ?? "")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Muse when untouched, otherwise the entered https address; nil when the entry is not a valid https URL.
    private var resolvedSiteAddress: String? {
        guard usesCustomSite else { return MuseSite.defaultAddress }
        return MuseSite.validated(siteAddress)
    }

    private var siteAddressError: String? {
        guard usesCustomSite, resolvedSiteAddress == nil else { return nil }
        return "请填写以 https:// 开头的有效地址。"
    }

    private var proxyDraft: ProfileProxySettings {
        ProfileProxySettings(
            isEnabled: usesProxy,
            kind: proxyKind,
            host: proxyHost,
            port: Int(proxyPort.trimmingCharacters(in: .whitespacesAndNewlines)),
            username: proxyUsername,
            password: proxyPassword,
            source: proxySource,
            poolID: proxyPoolID,
            poolMode: proxyPoolMode,
            fixedNodeID: proxyFixedNodeID
        )
    }

    private var webIdentityDraft: ProfileWebIdentity {
        ProfileWebIdentity(
            timeZone: webTimeZone,
            language: webLanguage,
            userAgent: webUserAgent
        )
    }

    private var webTimeZoneError: String? {
        ProfileWebIdentity.timeZoneError(webTimeZone)
    }

    private var webLanguageError: String? {
        ProfileWebIdentity.languageError(webLanguage)
    }

    private var webUserAgentError: String? {
        ProfileWebIdentity.userAgentError(webUserAgent)
    }

    private var webIdentityValidationError: String? {
        webTimeZoneError ?? webLanguageError ?? webUserAgentError
    }

    private var selectedProxyPool: ProfileProxyPool? {
        proxyPools.pool(with: proxyPoolID)
    }

    private func proxyPoolOptionTitle(_ pool: ProfileProxyPool) -> String {
        let localCount = pool.localForwardNodes.count
        if localCount > 0 {
            return "\(pool.name)（\(pool.directNodes.count) 个可用 · \(localCount) 个需本地转发）"
        }
        return "\(pool.name)（\(pool.nodes.count) 个节点）"
    }

    private var proxyValidationError: String? {
        guard usesProxy else { return nil }
        switch proxySource {
        case .single:
            if proxyDraft.cleanHost.isEmpty {
                return "请填写代理地址。"
            }
            if proxyDraft.resolvedPort == nil {
                return "请填写 1–65535 的端口。"
            }
            return nil
        case .pool:
            guard let pool = selectedProxyPool else {
                return proxyPoolID == nil ? "请选择代理池。" : "所选代理池已不存在。"
            }
            guard !pool.nodes.isEmpty else {
                return "这个代理池还没有节点。"
            }
            if pool.directNodes.isEmpty {
                return "这个代理池的节点都需本地转发（vmess/vless/ss/trojan）；iOS 目前只能直连 HTTP/HTTPS/SOCKS5，要等本地转发内核接上才能用。"
            }
            if proxyPoolMode == .fixed {
                guard let fixedID = proxyFixedNodeID,
                      pool.directNodes.contains(where: { $0.id == fixedID }) else {
                    if let fixedID = proxyFixedNodeID,
                       let fixed = pool.nodes.first(where: { $0.id == fixedID }),
                       let protocolName = fixed.localProtocol?.title {
                        return "固定节点是 \(protocolName) 节点，需本地转发；iOS 目前只能直连 HTTP/HTTPS/SOCKS5，要等本地转发内核接上才能用。"
                    }
                    return "请选择固定节点。"
                }
            }
            return nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("头像") {
                    HStack(spacing: 16) {
                        ProfileAvatarView(
                            name: trimmedName.isEmpty ? (profile?.name ?? "") : trimmedName,
                            imageData: avatarData,
                            size: 64
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                                Label(avatarData == nil ? "从相册选择" : "更换头像", systemImage: "photo")
                            }
                            .buttonStyle(.bordered)

                            if avatarData != nil {
                                Button("移除头像", role: .destructive) {
                                    avatarData = nil
                                    selectedPhoto = nil
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("账号") {
                    TextField("账号名称", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                Section {
                    Picker("打开网站", selection: $usesCustomSite) {
                        Text("Muse").tag(false)
                        Text("自定义网站").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if usesCustomSite {
                        TextField("https://example.com", text: $siteAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Menu {
                            ForEach(SiteAdapter.sitePresets, id: \.address) { preset in
                                Button(preset.name) {
                                    usesCustomSite = true
                                    siteAddress = preset.address
                                }
                            }
                        } label: {
                            Label("选择常见站点", systemImage: "square.grid.2x2")
                        }
                        if let siteAddressError {
                            Text(siteAddressError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("网站")
                } footer: {
                    Text("这个账号会在自己独立的网页会话里打开这里选的网站；Muse 以外不会抓取消息预览。")
                }

                Section {
                    TextField("时区（可选，例如 Asia/Shanghai）", text: $webTimeZone)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                    Menu {
                        ForEach(ProfileWebIdentity.commonTimeZones) { preset in
                            Button(preset.name) {
                                webTimeZone = preset.identifier
                            }
                        }
                    } label: {
                        Label("选择常见时区", systemImage: "clock")
                    }
                    if let webTimeZoneError {
                        Text(webTimeZoneError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    TextField("语言（可选，例如 zh-CN）", text: $webLanguage)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                    Menu {
                        ForEach(ProfileWebIdentity.commonLanguages) { preset in
                            Button(preset.name) {
                                webLanguage = preset.identifier
                            }
                        }
                    } label: {
                        Label("选择常见语言", systemImage: "character.bubble")
                    }
                    if let webLanguageError {
                        Text(webLanguageError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    TextField("浏览器标识（可选，User-Agent）", text: $webUserAgent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                    if let webUserAgentError {
                        Text(webUserAgentError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("时区、语言与浏览器标识")
                } footer: {
                    Text("只对这个账号的网页生效，留空时保持现在的行为。保存后这个账号的页面会按新设置重新打开，已保存的登录会话仍然保留；其他账号不受影响。")
                }

                Section {
                    Toggle("使用代理", isOn: $usesProxy)

                    if usesProxy {
                        Picker("代理来源", selection: $proxySource) {
                            ForEach(ProfileProxySource.allCases) { source in
                                Text(source.title).tag(source)
                            }
                        }
                        .pickerStyle(.segmented)

                        if proxySource == .single {
                            Picker("代理类型", selection: $proxyKind) {
                                ForEach(ProfileProxyKind.allCases) { kind in
                                    Text(kind.title).tag(kind)
                                }
                            }

                            TextField("代理地址（主机名或 IP）", text: $proxyHost)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)

                            TextField("端口", text: $proxyPort)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.numberPad)

                            TextField("用户名（可选）", text: $proxyUsername)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()

                            SecureField("密码（可选）", text: $proxyPassword)

                            Button {
                                startProxyTest()
                            } label: {
                                HStack {
                                    if isTestingProxy {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("正在测试连接…")
                                    } else {
                                        Label("测试连接", systemImage: "network")
                                    }
                                }
                            }
                            .disabled(
                                isTestingProxy
                                    || proxyDraft.cleanHost.isEmpty
                                    || proxyDraft.resolvedPort == nil
                            )

                            if let proxyTestResult {
                                Text(proxyTestResult.message)
                                    .font(.caption)
                                    .foregroundStyle(proxyTestResult.success ? .green : .red)
                            }
                        } else {
                            Picker("代理池", selection: $proxyPoolID) {
                                Text("请选择").tag(UUID?.none)
                                ForEach(proxyPools.pools) { pool in
                                    Text(proxyPoolOptionTitle(pool))
                                        .tag(Optional(pool.id))
                                }
                            }
                            .disabled(proxyPools.pools.isEmpty)

                            if let pool = selectedProxyPool {
                                Picker("使用方式", selection: $proxyPoolMode) {
                                    ForEach(ProfileProxyPoolMode.allCases) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)

                                if pool.nodes.isEmpty {
                                    Text("这个代理池还没有节点，请先到设置里的代理池添加或导入。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else if proxyPoolMode == .fixed {
                                    Picker("固定节点", selection: $proxyFixedNodeID) {
                                        Text("请选择节点").tag(UUID?.none)
                                        ForEach(pool.directNodes) { node in
                                            Text(node.addressText)
                                                .tag(Optional(node.id))
                                        }
                                    }
                                }

                                if !pool.localForwardNodes.isEmpty {
                                    Text("另有 \(pool.localForwardNodes.count) 个标为「需本地转发」的节点（vmess/vless/ss/trojan）；iOS 目前只能直连 HTTP/HTTPS/SOCKS5，要等本地转发内核接上后才能使用，暂不能选作固定节点。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Text(proxyPoolMode == .rotate
                                    ? "每次请求按顺序轮换节点；节点连续失败 2 次会冷却 30 秒并换下一个。"
                                    : "固定节点连续失败 2 次后也会冷却并换到下一个可用节点。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if proxyPools.pools.isEmpty {
                                Text("还没有代理池，请先在设置里的代理池创建并添加或导入节点。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let proxyValidationError {
                            Text(proxyValidationError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("代理")
                } footer: {
                    Text("开启后，这个账号的协议直连请求和账号网页都会走这里设置的代理；其他账号不受影响。单个代理和代理池的设置都保存在钥匙串里。")
                }

                Section("工作区") {
                    TextField("可选，例如：个人或团队", text: $group)
                        .textInputAutocapitalization(.words)
                }

                Section("备注") {
                    if !templates.templates.isEmpty {
                        Menu {
                            ForEach(templates.templates) { template in
                                Button(template.text) {
                                    note = template.text
                                }
                            }
                        } label: {
                            Label("套用备注模板", systemImage: "note.text")
                        }
                    }
                    TextEditor(text: $note)
                        .frame(minHeight: 90)
                }
            }
            .onChange(of: usesCustomSite) { _, isCustom in
                if isCustom, MuseSite.isMuse(siteAddress) {
                    siteAddress = ""
                }
            }
            .onChange(of: selectedPhoto) { _, photo in
                guard let photo else { return }
                Task {
                    guard let data = try? await photo.loadTransferable(type: Data.self),
                          let processedData = Self.makeAvatarData(from: data) else { return }
                    avatarData = processedData
                }
            }
            .onChange(of: usesProxy) { _, _ in proxyTestResult = nil }
            .onChange(of: proxySource) { _, _ in proxyTestResult = nil }
            .onChange(of: proxyKind) { _, _ in proxyTestResult = nil }
            .onChange(of: proxyHost) { _, _ in proxyTestResult = nil }
            .onChange(of: proxyPort) { _, _ in proxyTestResult = nil }
            .onChange(of: proxyUsername) { _, _ in proxyTestResult = nil }
            .onChange(of: proxyPassword) { _, _ in proxyTestResult = nil }
            .onChange(of: proxyPoolID) { _, _ in
                proxyFixedNodeID = nil
                proxyTestResult = nil
            }
            .onChange(of: proxyPoolMode) { _, _ in proxyTestResult = nil }
            .navigationTitle(profile == nil ? "添加账号" : "编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let resolvedSiteAddress,
                              proxyValidationError == nil,
                              webIdentityValidationError == nil else { return }
                        onSave(trimmedName, note, group, avatarData, resolvedSiteAddress, proxyDraft, webIdentityDraft)
                        dismiss()
                    }
                    .disabled(
                        trimmedName.isEmpty
                            || resolvedSiteAddress == nil
                            || proxyValidationError != nil
                            || webIdentityValidationError != nil
                    )
                }
            }
        }
    }

    private func startProxyTest() {
        guard !proxyDraft.cleanHost.isEmpty, proxyDraft.resolvedPort != nil else { return }
        let settings = proxyDraft
        let target = resolvedSiteAddress
        proxyTestResult = nil
        isTestingProxy = true
        Task { @MainActor in
            let result = await ProfileProxySupport.testConnection(
                settings: settings,
                targetAddress: target
            )
            proxyTestResult = result
            isTestingProxy = false
        }
    }

    private static func makeAvatarData(from data: Data) -> Data? {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.8)
    }
}
