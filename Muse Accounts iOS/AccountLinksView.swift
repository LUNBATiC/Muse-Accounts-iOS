import SwiftUI
import UIKit

/// 账号关联：列出本地保存的关联，也可以从这里新建一条。
struct AccountLinksView: View {
    let store: ProfileStore
    let initialAccountID: UUID?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var links = AccountLinkStore.shared
    @State private var isCreatingLink = false
    @State private var createStartID: UUID?
    @State private var path: [UUID] = []

    init(store: ProfileStore, initialAccountID: UUID? = nil) {
        self.store = store
        self.initialAccountID = initialAccountID
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                initialAccountSection
                linksSection
            }
            .listStyle(.insetGrouped)
            .navigationDestination(for: UUID.self) { id in
                AccountLinkChatView(linkID: id, store: store)
            }
            .navigationTitle("账号关联")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Haptics.buttonTap()
                        createStartID = initialAccountID
                        isCreatingLink = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建关联")
                    .disabled(store.profiles.count < 2)
                }
            }
            .sheet(isPresented: $isCreatingLink) {
                AccountLinkCreateView(
                    store: store,
                    initialAccountID: createStartID,
                    onCreated: { id in path.append(id) }
                )
                    .presentationBackground(.ultraThinMaterial)
            }
        }
    }

    @ViewBuilder
    private var initialAccountSection: some View {
        if let initialAccountID, let profile = store.profile(with: initialAccountID) {
            Section {
                Button {
                    Haptics.buttonTap()
                    createStartID = initialAccountID
                    isCreatingLink = true
                } label: {
                    Label("用「\(profile.name)」新建关联", systemImage: "link")
                }
                .disabled(store.profiles.count < 2)
            } footer: {
                Text("关联会把两个账号配成一对：先在关联页设置分享规则，然后可以让它们的 Muse 互相聊，还可以一起建共享空间。")
            }
        }
    }

    @ViewBuilder
    private var linksSection: some View {
        Section {
            if links.links.isEmpty {
                emptyRow
            } else {
                ForEach(links.links) { link in
                    NavigationLink(value: link.id) {
                        AccountLinkRow(
                            link: link,
                            first: store.profile(with: link.accountA),
                            second: store.profile(with: link.accountB)
                        )
                    }
                }
            }
        } header: {
            Text("已有 \(links.links.count) 条关联")
        } footer: {
            Text("每条关联只保存在这台手机上；断开只会删除关联的规则、共享空间和对话记录，不影响两个账号、资料和 Muse 会话。")
        }
    }

    private var emptyRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("还没有账号关联", systemImage: "link")
                .font(.subheadline.weight(.semibold))
            Text("点右上角的加号，选两个账号并分别确认后，它们就会出现在这里。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

/// 已有的一条关联在列表里的一行：两个账号、规则摘要与最新状态。
private struct AccountLinkRow: View {
    let link: AccountLink
    let first: MuseProfile?
    let second: MuseProfile?

    var body: some View {
        HStack(spacing: 10) {
            avatar(for: first)
            Image(systemName: "link")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            avatar(for: second)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(firstName) 与 \(secondName)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var firstName: String { first?.name ?? "已删除的账号" }

    private var secondName: String { second?.name ?? "已删除的账号" }

    @ViewBuilder
    private func avatar(for profile: MuseProfile?) -> some View {
        if let profile {
            ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 34)
        } else {
            AccountLinkMissingAvatar(size: 34)
        }
    }

    private var detailText: String {
        var parts: [String] = []
        if link.isPaused {
            parts.append("已暂停")
        }
        let count = link.rules.enabledCount
        parts.append(count == 0 ? "未共享资料" : "共享 \(count) 项")
        if link.rules.asksBeforeSharing { parts.append("先问我") }
        if !link.messages.isEmpty { parts.append("对话 \(link.messages.count) 条") }
        if !link.spaces.isEmpty { parts.append("共享空间 \(link.spaces.count) 个") }
        return parts.joined(separator: " · ")
    }
}

/// 新建关联：选两个账号、分别确认，并先定好这条关联的分享规则。
struct AccountLinkCreateView: View {
    let store: ProfileStore
    let onCreated: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var links = AccountLinkStore.shared
    @State private var accountAID: UUID?
    @State private var accountBID: UUID?
    @State private var rules = AccountShareRules()
    @State private var hasConfirmedA = false
    @State private var hasConfirmedB = false

    init(
        store: ProfileStore,
        initialAccountID: UUID? = nil,
        onCreated: @escaping (UUID) -> Void = { _ in }
    ) {
        self.store = store
        self.onCreated = onCreated
        _accountAID = State(initialValue: initialAccountID)
    }

    private var candidates: [MuseProfile] {
        store.profiles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var firstAccount: MuseProfile? {
        candidates.first { $0.id == accountAID }
    }

    private var secondAccount: MuseProfile? {
        candidates.first { $0.id == accountBID }
    }

    /// 这两个账号之间现有的关联，用来提示已有关联并避免重复建立。
    private var existingLink: AccountLink? {
        guard let first = firstAccount, let second = secondAccount, first.id != second.id else { return nil }
        return links.link(between: first.id, and: second.id)
    }

    private var canCreate: Bool {
        guard let first = firstAccount, let second = secondAccount, first.id != second.id else { return false }
        guard hasConfirmedA, hasConfirmedB else { return false }
        return existingLink == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                accountsSection
                pairSection
                rulesSection
                confirmationSection
                createSection
            }
            .navigationTitle("新建关联")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private var accountsSection: some View {
        Section {
            Picker("账号 A", selection: $accountAID) {
                Text("请选择").tag(UUID?.none)
                ForEach(candidates) { profile in
                    Text("\(profile.name) · \(profile.siteHost)").tag(Optional(profile.id))
                }
            }
            .onChange(of: accountAID) { _, newValue in
                if accountBID == newValue { accountBID = nil }
                hasConfirmedA = false
            }
            Picker("账号 B", selection: $accountBID) {
                Text("请选择").tag(UUID?.none)
                ForEach(candidates.filter { $0.id != accountAID }) { profile in
                    Text("\(profile.name) · \(profile.siteHost)").tag(Optional(profile.id))
                }
            }
            .disabled(accountAID == nil)
            .onChange(of: accountBID) { _, _ in
                hasConfirmedB = false
            }
        } header: {
            Text("选择两个账号")
        } footer: {
            accountsFooter
        }
    }

    @ViewBuilder
    private var accountsFooter: some View {
        if let existingLink {
            Text("这两个账号已经有关联了（\(existingLink.isPaused ? "已暂停" : "进行中")）。可以在关联页里调整规则，或先断开再重新建立。")
        } else if candidates.count < 2 {
            Text("至少需要保存两个账号才能建立关联。")
        } else {
            Text("两个账号都会留在自己的网页会话里；关联只按下面的规则读取和分享资料。")
        }
    }

    @ViewBuilder
    private var pairSection: some View {
        if firstAccount != nil || secondAccount != nil {
            Section {
                HStack(spacing: 16) {
                    AccountLinkAccountCell(profile: firstAccount, missingHint: "账号 A")
                    Image(systemName: "link")
                        .font(.headline)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    AccountLinkAccountCell(profile: secondAccount, missingHint: "账号 B")
                }
                .frame(maxWidth: .infinity)
            } header: {
                Text("关联的账号")
            }
        }
    }

    private var rulesSection: some View {
        Section {
            Toggle(isOn: $rules.sharesNote) {
                Label("共享私有备注", systemImage: "note.text")
            }
            Toggle(isOn: $rules.sharesPreview) {
                Label("共享消息预览", systemImage: "eye")
            }
            Toggle(isOn: $rules.sharesVisitedPages) {
                Label("共享最近访问", systemImage: "clock")
            }
            Toggle(isOn: $rules.sharesQuota) {
                Label("共享用量", systemImage: "gauge")
            }
            Toggle(isOn: $rules.asksBeforeSharing) {
                Label("其他私密信息先问我", systemImage: "hand.raised")
            }
        } header: {
            Text("分享规则")
        } footer: {
            Text("没勾选的资料不会出现在关联页，也不会带进关联对话；开启「先问我」时，把回复发给对方前会先让你确认。之后可在关联页随时修改。")
        }
    }

    private var confirmationSection: some View {
        Section {
            Toggle(isOn: $hasConfirmedA) {
                Label("「\(firstAccount?.name ?? "账号 A")」确认关联", systemImage: "checkmark.seal")
            }
            .disabled(firstAccount == nil)
            Toggle(isOn: $hasConfirmedB) {
                Label("「\(secondAccount?.name ?? "账号 B")」确认关联", systemImage: "checkmark.seal")
            }
            .disabled(secondAccount == nil)
        } header: {
            Text("双方确认")
        } footer: {
            Text("两个账号都确认后关联才会建立。你可以之后在关联页暂停、修改分享规则或随时断开。")
        }
    }

    private var createSection: some View {
        Section {
            Button {
                createLink()
            } label: {
                Label("建立关联", systemImage: "link")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!canCreate)
        } footer: {
            if let existingLink {
                Text("这两个账号已经有关联：\(existingLink.spaces.count) 个共享空间、\(existingLink.messages.count) 条对话记录。")
            }
        }
    }

    private func createLink() {
        guard let first = firstAccount, let second = secondAccount else { return }
        guard let link = links.createLink(between: first.id, and: second.id, rules: rules) else { return }
        Haptics.buttonTap()
        onCreated(link.id)
        dismiss()
    }
}

/// 关联页：两个账号、分享规则、共享内容、关联对话、共享空间与断开操作。
struct AccountLinkDetailView: View {
    let linkID: UUID
    let store: ProfileStore

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var links = AccountLinkStore.shared
    @StateObject private var runner = AccountLinkRunner()

    @State private var topic = ""
    @State private var isShowingDisconnectConfirmation = false
    @State private var isShowingClearMessagesConfirmation = false
    @State private var isShowingNewSpaceAlert = false
    @State private var newSpaceTitle = ""
    @State private var openSpaceRoute: AccountLinkSpaceSheetRoute?

    private var link: AccountLink? {
        links.link(with: linkID)
    }

    private var firstProfile: MuseProfile? {
        guard let link else { return nil }
        return store.profile(with: link.accountA)
    }

    private var secondProfile: MuseProfile? {
        guard let link else { return nil }
        return store.profile(with: link.accountB)
    }

    private var trimmedTopic: String {
        topic.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var relayBlockedReason: String? {
        guard let link else { return nil }
        if link.isPaused { return "这条关联已暂停，继续后才能互相聊。" }
        guard let first = firstProfile, let second = secondProfile else {
            return "关联的一个账号已被删除，不能再互相聊。"
        }
        guard DirectRefreshProtocol.isDirectSite(first), DirectRefreshProtocol.isDirectSite(second) else {
            return "关联对话只支持 Muse、Hark、Cue、Dot 与小豆账号；当前关联的账号是其他网站。"
        }
        return nil
    }

    var body: some View {
        Group {
            if let link {
                detailForm(link)
            } else {
                ContentUnavailableView(
                    "关联已断开",
                    systemImage: "link",
                    description: Text("这条关联已经断开，返回上一页查看其他关联。")
                )
            }
        }
        .navigationTitle("关联页")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            runner.stop()
        }
        .confirmationDialog(
            "断开「\(accountName(.a))」与「\(accountName(.b))」的关联？",
            isPresented: $isShowingDisconnectConfirmation,
            titleVisibility: .visible
        ) {
            Button("断开", role: .destructive) {
                runner.stop()
                links.removeLink(linkID)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除这条关联的分享规则、共享空间和对话记录；两个账号、备注、预览、最近访问、会话和其他关联都不受影响。")
        }
        .confirmationDialog(
            "清空这条关联的对话记录？",
            isPresented: $isShowingClearMessagesConfirmation,
            titleVisibility: .visible
        ) {
            Button("清空记录", role: .destructive) {
                runner.stop()
                links.clearMessages(for: linkID)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除这条关联里保存的对话记录；分享规则、共享空间和两个账号的直连对话历史都保留。")
        }
        .alert("新建共享空间", isPresented: $isShowingNewSpaceAlert) {
            TextField("名称（例如：周末采购）", text: $newSpaceTitle)
            Button("创建") { createSpace() }
            Button("取消", role: .cancel) { newSpaceTitle = "" }
        } message: {
            Text("共享空间只有这条关联的两个账号和它们的关联页能看到。")
        }
        .sheet(item: $openSpaceRoute) { route in
            AccountLinkSpaceView(linkID: linkID, spaceID: route.id, store: store)
                .presentationBackground(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private func detailForm(_ link: AccountLink) -> some View {
        Form {
            accountsSection(link)
            rulesSection(link)
            sharedContentSection(link)
            relaySection(link)
            transcriptSection(link)
            spacesSection(link)
            settingsSection(link)
        }
    }

    // MARK: - 两个账号

    private func accountsSection(_ link: AccountLink) -> some View {
        Section {
            HStack(spacing: 12) {
                AccountLinkAccountCell(profile: firstProfile, missingHint: "账号 A")
                Image(systemName: "link")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                AccountLinkAccountCell(profile: secondProfile, missingHint: "账号 B")
            }
            .frame(maxWidth: .infinity)
            if link.isPaused {
                Label("已暂停：关联对话暂时不能开始，分享规则、对话记录和共享空间都保留。", systemImage: "pause.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("关联的账号")
        }
    }

    // MARK: - 分享规则

    private func rulesSection(_ link: AccountLink) -> some View {
        Section {
            Toggle(isOn: ruleBinding(\.sharesNote)) {
                Label("共享私有备注", systemImage: "note.text")
            }
            Toggle(isOn: ruleBinding(\.sharesPreview)) {
                Label("共享消息预览", systemImage: "eye")
            }
            Toggle(isOn: ruleBinding(\.sharesVisitedPages)) {
                Label("共享最近访问", systemImage: "clock")
            }
            Toggle(isOn: ruleBinding(\.sharesQuota)) {
                Label("共享用量", systemImage: "gauge")
            }
            Toggle(isOn: ruleBinding(\.asksBeforeSharing)) {
                Label("其他私密信息先问我", systemImage: "hand.raised")
            }
        } header: {
            Text("分享规则")
        } footer: {
            Text("每条关联只按这里的规则与对方账号分享资料；没勾选的内容不会显示在下方，也不会带进关联对话。开启「先问我」时，把回复发给对方前会先让你确认。")
        }
    }

    private func ruleBinding(_ keyPath: WritableKeyPath<AccountShareRules, Bool>) -> Binding<Bool> {
        Binding(
            get: { link?.rules[keyPath: keyPath] ?? false },
            set: { newValue in
                guard var rules = link?.rules else { return }
                rules[keyPath: keyPath] = newValue
                links.updateRules(rules, for: linkID)
                Haptics.selectionChanged()
            }
        )
    }

    // MARK: - 共享内容

    @ViewBuilder
    private func sharedContentSection(_ link: AccountLink) -> some View {
        Section {
            if link.rules.enabledCount == 0 {
                Text("还没有共享任何资料。打开上面的开关后，这里会列出两个账号对应分享的内容。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                sharedFieldRows(link, side: .a, profile: firstProfile)
                sharedFieldRows(link, side: .b, profile: secondProfile)
            }
        } header: {
            Text("共享内容")
        } footer: {
            Text("这里只列出已开启的规则对应的资料；消息预览沿用长度与隐藏设置，未勾选的字段不会出现。")
        }
    }

    @ViewBuilder
    private func sharedFieldRows(_ link: AccountLink, side: AccountLinkSide, profile: MuseProfile?) -> some View {
        if let profile {
            if link.rules.sharesNote {
                let note = profile.note.trimmingCharacters(in: .whitespacesAndNewlines)
                sharedValueRow(side: side, title: "备注", value: note.isEmpty ? "没有备注" : note)
            }
            if link.rules.sharesPreview {
                let preview = sharedPreviewText(profile)
                sharedValueRow(side: side, title: "消息预览", value: preview)
            }
            if link.rules.sharesQuota {
                let quota = profile.quotaText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                sharedValueRow(side: side, title: "用量", value: quota.isEmpty ? "没有用量记录" : quota)
            }
            if link.rules.sharesVisitedPages {
                let count = VisitedPageStore.shared.pages(for: profile.id).count
                sharedValueRow(
                    side: side,
                    title: "最近访问",
                    value: count == 0 ? "没有保存的页面" : "\(count) 个页面"
                )
            }
        }
    }

    private func sharedPreviewText(_ profile: MuseProfile) -> String {
        if profile.isMessagePreviewHidden { return "消息预览已隐藏" }
        let preview = profile.latestMessagePreview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if preview.isEmpty { return "没有缓存的预览" }
        return String(preview.prefix(120))
    }

    private func sharedValueRow(side: AccountLinkSide, title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(accountLabel(side)) · \(title)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.footnote)
                .foregroundStyle(.primary)
                .lineLimit(3)
        }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 关联对话

    @ViewBuilder
    private func relaySection(_ link: AccountLink) -> some View {
        Section {
            relayContent(link)
        } header: {
            Text("关联对话")
        } footer: {
            relayFooter
        }
    }

    @ViewBuilder
    private func relayContent(_ link: AccountLink) -> some View {
        if let pending = runner.pendingForward {
            pendingForwardRow(pending)
        } else if runner.isRunning {
            relayRunningRow
        } else {
            relayComposerRow(link)
            if let error = runner.errorMessage {
                relayErrorRow(error)
            }
        }
    }

    private var relayRunningRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(runner.speakingSide.map { "「\(accountName($0))」正在回复…" } ?? "正在准备…")
                    .font(.subheadline)
                Spacer(minLength: 6)
                Button("停止", role: .destructive) {
                    Haptics.buttonTap()
                    runner.stop()
                }
                .buttonStyle(.bordered)
            }
            if !runner.streamingText.isEmpty {
                Text(runner.streamingText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }

    private func pendingForwardRow(_ pending: AccountLinkPendingForward) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                "把「\(accountName(pending.from))」的回复发给「\(accountName(pending.to))」？",
                systemImage: "checkmark.shield"
            )
            .font(.subheadline.weight(.semibold))
            Text(pending.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(5)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Button("允许一次") {
                    Haptics.buttonTap()
                    runner.approvePending()
                }
                .buttonStyle(.borderedProminent)
                Button("本场都允许") {
                    Haptics.buttonTap()
                    runner.approveAllThisRun()
                }
                .buttonStyle(.bordered)
                Button("停止", role: .destructive) {
                    Haptics.buttonTap()
                    runner.stop()
                }
                .buttonStyle(.bordered)
            }
            .font(.footnote)
            Text("「其他私密信息先问我」已开启，所以这条回复先经你同意再发给对方。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func relayComposerRow(_ link: AccountLink) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("想让两个账号聊什么？", text: $topic, axis: .vertical)
                .lineLimit(2...5)
                .disabled(link.isPaused || relayBlockedReason != nil)
            Button {
                Haptics.buttonTap()
                if runner.start(topic: topic, linkID: linkID, store: store, links: links) {
                    topic = ""
                }
            } label: {
                Label("让两个账号互相聊", systemImage: "bubble.left.and.bubble.right")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canStartRelay(link))
        }
        .padding(.vertical, 2)
    }

    private func canStartRelay(_ link: AccountLink) -> Bool {
        !trimmedTopic.isEmpty
            && !link.isPaused
            && !runner.isRunning
            && runner.pendingForward == nil
            && relayBlockedReason == nil
    }

    private func relayErrorRow(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
            Button("知道了") { runner.clearError() }
                .font(.caption)
        }
    }

    @ViewBuilder
    private var relayFooter: some View {
        if let reason = relayBlockedReason {
            Text(reason)
        } else {
            Text("会先让「\(accountName(.a))」回复话题，再把它的回复发给「\(accountName(.b))」回答；只通过两个账号自己的直连通道发送文字，不改账号资料与已有的直连对话。")
        }
    }

    // MARK: - 对话记录

    @ViewBuilder
    private func transcriptSection(_ link: AccountLink) -> some View {
        Section {
            if link.messages.isEmpty {
                Text("还没有关联对话。发起一次后，两个账号的回复会保存在这里。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(link.messages.suffix(20))) { message in
                    AccountLinkTranscriptRow(
                        message: message,
                        accountName: accountName(message.from)
                    )
                }
                Button(role: .destructive) {
                    Haptics.buttonTap()
                    isShowingClearMessagesConfirmation = true
                } label: {
                    Label("清空关联对话记录", systemImage: "eraser")
                }
            }
        } header: {
            Text("对话记录")
        } footer: {
            if !link.messages.isEmpty {
                Text("只保存在这条关联里，最多保留最近 \(AccountLinkStore.maximumMessagesPerLink) 条；清空它不会删除两个账号的直连对话历史。")
            }
        }
    }

    // MARK: - 共享空间

    private func spacesSection(_ link: AccountLink) -> some View {
        Section {
            if link.spaces.isEmpty {
                Text("还没有共享空间。建一个清单或待办，只有这条关联的两个账号能看到。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(link.spaces) { space in
                    Button {
                        Haptics.buttonTap()
                        openSpaceRoute = AccountLinkSpaceSheetRoute(id: space.id)
                    } label: {
                        spaceRow(space)
                    }
                    .buttonStyle(.plain)
                }
            }
            Button {
                Haptics.buttonTap()
                newSpaceTitle = ""
                isShowingNewSpaceAlert = true
            } label: {
                Label("新建共享空间", systemImage: "plus.circle")
            }
        } header: {
            Text("共享空间")
        } footer: {
            Text("共享空间和条目只保存在这条关联里；两个账号都能看、能勾选和添加。删除空间会连同里面的条目一起删除，不影响账号笔记。")
        }
    }

    private func spaceRow(_ space: AccountLinkSpace) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(space.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text(spaceSummary(space))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func spaceSummary(_ space: AccountLinkSpace) -> String {
        if space.items.isEmpty { return "还没有条目" }
        return "\(space.doneCount) / \(space.items.count) 已完成"
    }

    private func createSpace() {
        guard links.addSpace(named: newSpaceTitle, for: linkID) != nil else { return }
        newSpaceTitle = ""
        Haptics.buttonTap()
    }

    // MARK: - 关联设置

    private func settingsSection(_ link: AccountLink) -> some View {
        Section {
            Toggle(isOn: pauseBinding) {
                Label(
                    link.isPaused ? "已暂停这条关联" : "暂停这条关联",
                    systemImage: link.isPaused ? "play.circle" : "pause.circle"
                )
            }
            Button(role: .destructive) {
                Haptics.buttonTap()
                isShowingDisconnectConfirmation = true
            } label: {
                Label("断开关联", systemImage: "link")
            }
        } header: {
            Text("关联设置")
        } footer: {
            Text("暂停后两个账号不会在关联对话里互相发消息，分享规则、对话记录和共享空间都保留；断开只删除这条关联本身，两个账号、资料、会话和其他关联都不受影响。")
        }
    }

    private var pauseBinding: Binding<Bool> {
        Binding(
            get: { link?.isPaused ?? false },
            set: { newValue in
                links.setPaused(newValue, for: linkID)
                Haptics.selectionChanged()
                if newValue { runner.stop() }
            }
        )
    }

    // MARK: - 名称与账号

    private func accountName(_ side: AccountLinkSide) -> String {
        let profile = side == .a ? firstProfile : secondProfile
        return profile?.name ?? "已删除的账号"
    }

    private func accountLabel(_ side: AccountLinkSide) -> String {
        let profile = side == .a ? firstProfile : secondProfile
        return "账号 \(side == .a ? "A" : "B") · \(profile?.name ?? "已删除的账号")"
    }
}

/// 关联对话里的一条回复：发送方、时间与全文。
private struct AccountLinkTranscriptRow: View {
    let message: AccountLinkMessage
    let accountName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("账号 \(message.from == .a ? "A" : "B") · \(accountName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(message.at, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(message.text)
                .font(.subheadline)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// 共享空间：添加条目、勾选完成、滑动移除、删除空间。
struct AccountLinkSpaceView: View {
    let linkID: UUID
    let spaceID: UUID
    let store: ProfileStore

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var links = AccountLinkStore.shared
    @State private var newItemText = ""
    @State private var addingSide: AccountLinkSide = .a
    @State private var isShowingDeleteConfirmation = false

    private var link: AccountLink? {
        links.link(with: linkID)
    }

    private var space: AccountLinkSpace? {
        link?.spaces.first { $0.id == spaceID }
    }

    private var firstProfile: MuseProfile? {
        guard let link else { return nil }
        return store.profile(with: link.accountA)
    }

    private var secondProfile: MuseProfile? {
        guard let link else { return nil }
        return store.profile(with: link.accountB)
    }

    private var trimmedItemText: String {
        newItemText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let space {
                    spaceForm(space)
                } else {
                    ContentUnavailableView(
                        "共享空间已删除",
                        systemImage: "square.stack.3d.up",
                        description: Text("这个共享空间已经删除，返回关联页查看其他空间。")
                    )
                }
            }
            .navigationTitle(space?.title ?? "共享空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "删除共享空间「\(space?.title ?? "")」？",
                isPresented: $isShowingDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("删除空间", role: .destructive) {
                    Haptics.buttonTap()
                    links.removeSpace(spaceID, from: linkID)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("空间和里面的条目会一起删除；这条关联的分享规则、对话记录和两个账号都不受影响。")
            }
        }
    }

    private func spaceForm(_ space: AccountLinkSpace) -> some View {
        Form {
            itemsSection(space)
            addSection
            deleteSection
        }
    }

    @ViewBuilder
    private func itemsSection(_ space: AccountLinkSpace) -> some View {
        Section {
            if space.items.isEmpty {
                Text("还没有条目。在下面写一条，再选由哪个账号添加。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(space.items) { item in
                    itemRow(item)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                links.removeSpaceItem(item.id, spaceID: spaceID, linkID: linkID)
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                }
            }
        } header: {
            Text("\(space.doneCount) / \(space.items.count) 已完成")
        } footer: {
            Text("只有这条关联的两个账号能看到这个空间；勾选只标记完成，不改动账号的笔记、备注或会话。")
        }
    }

    private func itemRow(_ item: AccountLinkSpaceItem) -> some View {
        Button {
            Haptics.selectionChanged()
            links.toggleSpaceItem(item.id, spaceID: spaceID, linkID: linkID)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isDone ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text)
                        .font(.subheadline)
                        .foregroundStyle(item.isDone ? Color.secondary : Color.primary)
                        .strikethrough(item.isDone)
                        .multilineTextAlignment(.leading)
                    Text("由 \(accountName(item.addedBy)) 添加")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.text)，\(item.isDone ? "已完成" : "未完成")")
    }

    private var addSection: some View {
        Section {
            Picker("由哪个账号添加", selection: $addingSide) {
                ForEach(AccountLinkSide.allCases) { side in
                    Text(accountName(side)).tag(side)
                }
            }
            .pickerStyle(.segmented)
            TextField("新条目…", text: $newItemText, axis: .vertical)
                .lineLimit(1...3)
            Button {
                guard links.addSpaceItem(
                    newItemText,
                    addedBy: addingSide,
                    to: spaceID,
                    in: linkID
                ) else { return }
                newItemText = ""
                Haptics.buttonTap()
            } label: {
                Label("添加条目", systemImage: "plus.circle")
            }
            .disabled(trimmedItemText.isEmpty)
        } header: {
            Text("添加")
        }
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                Haptics.buttonTap()
                isShowingDeleteConfirmation = true
            } label: {
                Label("删除这个共享空间", systemImage: "trash")
            }
        }
    }

    private func accountName(_ side: AccountLinkSide) -> String {
        let profile = side == .a ? firstProfile : secondProfile
        return profile?.name ?? "已删除的账号"
    }
}

/// 关联页或新建页里展示的一个账号卡片：头像、名称与网站。
private struct AccountLinkAccountCell: View {
    let profile: MuseProfile?
    let missingHint: String

    var body: some View {
        VStack(spacing: 6) {
            if let profile {
                ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 46)
                Text(profile.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(profile.siteHost)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                AccountLinkMissingAvatar(size: 46)
                Text("已删除")
                    .font(.subheadline.weight(.semibold))
                Text(missingHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// 关联的账号被删除后用来占位的头像。
private struct AccountLinkMissingAvatar: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.secondary.opacity(0.18))
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: size * 0.45))
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 用 sheet 打开某个共享空间时传的编号。
private struct AccountLinkSpaceSheetRoute: Identifiable {
    let id: UUID
}

/// 关联专用聊天页：建立或点开一条关联后进入的正式聊天框。
/// 两个账号的回复按聊天气泡显示，审批、流式回复、停止与错误提示都留在对话里；
/// 分享规则、共享空间与暂停收进右上角的菜单里。
struct AccountLinkChatView: View {
    let linkID: UUID
    let store: ProfileStore

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var links = AccountLinkStore.shared
    @StateObject private var runner = AccountLinkRunner()
    @State private var topic = ""
    @State private var searchText = ""
    @State private var isShowingRules = false
    @State private var isShowingClearMessagesConfirmation = false
    @State private var isShowingShareSheet = false
    @State private var copyNotice: String?
    @State private var copyNoticeTask: Task<Void, Never>?
    @FocusState private var isComposerFocused: Bool
    @FocusState private var isSearchFocused: Bool

    private var link: AccountLink? {
        links.link(with: linkID)
    }

    private var firstProfile: MuseProfile? {
        guard let link else { return nil }
        return store.profile(with: link.accountA)
    }

    private var secondProfile: MuseProfile? {
        guard let link else { return nil }
        return store.profile(with: link.accountB)
    }

    private var trimmedTopic: String {
        topic.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Group {
            if let link {
                VStack(spacing: 0) {
                    linkHeader(link)
                    chatBody(link)
                    composer(link)
                }
                .background(AppPageBackdrop())
            } else {
                ContentUnavailableView(
                    "关联已断开",
                    systemImage: "link",
                    description: Text("这条关联已经断开，返回上一页查看其他关联。")
                )
            }
        }
        .navigationTitle("关联聊天")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    shareTranscript()
                } label: {
                    Image(systemName: "square.and.arrow.up.on.square")
                }
                .disabled(!hasTranscript)
                .accessibilityLabel("分享对话为纯文本")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    copyTranscript()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .disabled(!hasTranscript)
                .accessibilityLabel("复制整段对话")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    Haptics.buttonTap()
                    isShowingClearMessagesConfirmation = true
                } label: {
                    Image(systemName: "eraser")
                }
                .disabled(link?.messages.isEmpty ?? true)
                .accessibilityLabel("清空关联对话记录")
            }
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu
            }
        }
        .onDisappear {
            copyNoticeTask?.cancel()
            runner.stop()
        }
        .onChange(of: link?.isPaused) { _, paused in
            if paused == true { runner.stop() }
        }
        .confirmationDialog(
            "清空这条关联的对话记录？",
            isPresented: $isShowingClearMessagesConfirmation,
            titleVisibility: .visible
        ) {
            Button("清空记录", role: .destructive) {
                runner.stop()
                links.clearMessages(for: linkID)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除这条关联里保存的对话记录；分享规则、共享空间和两个账号的直连对话历史都保留。")
        }
        .sheet(isPresented: $isShowingRules) {
            NavigationStack {
                AccountLinkDetailView(linkID: linkID, store: store)
            }
            .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $isShowingShareSheet) {
            ActivityShareSheet(items: [transcriptText()])
        }
    }

    private var hasTranscript: Bool {
        link?.messages.isEmpty == false
    }

    private func transcriptText() -> String {
        guard let link else { return "" }
        return link.messages
            .map { message in "\(bubbleTitle(message.from))：\(message.text)" }
            .joined(separator: "\n")
    }

    private func copyTranscript() {
        guard hasTranscript else { return }
        Haptics.buttonTap()
        UIPasteboard.general.string = transcriptText()
        showCopyNotice("已复制整段关联对话")
    }

    private func shareTranscript() {
        guard hasTranscript else { return }
        Haptics.buttonTap()
        isShowingShareSheet = true
    }

    private func showCopyNotice(_ message: String) {
        copyNotice = message
        copyNoticeTask?.cancel()
        copyNoticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            if copyNotice == message { copyNotice = nil }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button {
                Haptics.buttonTap()
                isShowingRules = true
            } label: {
                Label("分享规则与共享空间", systemImage: "slider.horizontal.3")
            }
            if let link {
                Button {
                    Haptics.buttonTap()
                    let paused = !link.isPaused
                    links.setPaused(paused, for: linkID)
                    if paused { runner.stop() }
                } label: {
                    Label(
                        link.isPaused ? "继续关联" : "暂停关联",
                        systemImage: link.isPaused ? "play.circle" : "pause.circle"
                    )
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("关联设置")
    }

    // MARK: - 顶部两个账号

    private func linkHeader(_ link: AccountLink) -> some View {
        Button {
            Haptics.buttonTap()
            isShowingRules = true
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    headerAvatar(firstProfile, size: 34)
                    Image(systemName: "link")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTint.activeColor)
                        .accessibilityHidden(true)
                    headerAvatar(secondProfile, size: 34)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(accountName(.a)) ⇄ \(accountName(.b))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(headerStatus(link))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Color.white.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func headerAvatar(_ profile: MuseProfile?, size: CGFloat = 34) -> some View {
        if let profile {
            ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: size)
        } else {
            AccountLinkMissingAvatar(size: size)
        }
    }

    private func headerStatus(_ link: AccountLink) -> String {
        var parts: [String] = []
        parts.append(link.isPaused ? "已暂停" : "已连接")
        let count = link.rules.enabledCount
        parts.append(count == 0 ? "未共享资料" : "共享 \(count) 项")
        if link.rules.asksBeforeSharing { parts.append("先问我") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 聊天记录

    private func chatBody(_ link: AccountLink) -> some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                chatSearchBar(proxy: proxy)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if isSearchingMessages {
                            searchResultsContent(link)
                        } else {
                            chatMessagesContent(link)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .bottom) {
                    if let copyNotice {
                        Text(copyNotice)
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.bottom, 12)
                            .transition(.opacity)
                    }
                }
                .onChange(of: link.messages.count) { _, _ in scrollToBottom(proxy) }
                .onChange(of: runner.streamingText) { _, _ in scrollToBottom(proxy) }
                .onChange(of: runner.isRunning) { _, _ in scrollToBottom(proxy) }
                .onChange(of: runner.pendingForward != nil) { _, _ in scrollToBottom(proxy) }
            }
        }
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchingMessages: Bool {
        !trimmedSearchText.isEmpty
    }

    private func matchingMessages(_ link: AccountLink) -> [AccountLinkMessage] {
        let query = trimmedSearchText
        guard !query.isEmpty else { return [] }
        return link.messages.filter { message in
            message.text.localizedCaseInsensitiveContains(query)
                || accountName(message.from).localizedCaseInsensitiveContains(query)
        }
    }

    private func chatSearchBar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索聊天记录", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isSearchFocused)
            if !searchText.isEmpty {
                Button {
                    clearSearch(proxy: proxy)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Color.white.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private func clearSearch(proxy: ScrollViewProxy) {
        Haptics.buttonTap()
        isSearchFocused = false
        searchText = ""
        scrollToBottom(proxy)
    }

    @ViewBuilder
    private func chatMessagesContent(_ link: AccountLink) -> some View {
        if link.messages.isEmpty && !runner.isRunning && runner.pendingForward == nil {
            emptyChatHint
        }
        ForEach(link.messages) { message in
            chatBubble(message)
                .id(message.id)
        }
        if let pending = runner.pendingForward {
            approvalCard(pending)
        } else if runner.isRunning {
            streamingBubble
        } else if let error = runner.errorMessage {
            errorCard(error)
        }
        Color.clear
            .frame(height: 1)
            .id("chat-bottom")
    }

    @ViewBuilder
    private func searchResultsContent(_ link: AccountLink) -> some View {
        let results = matchingMessages(link)
        if results.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                Text("没有匹配的消息")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("这条关联的对话里没有包含「\(trimmedSearchText)」的消息。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
            .accessibilityElement(children: .combine)
        } else {
            Text("\(results.count) 条匹配")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
                .accessibilityLabel("找到 \(results.count) 条匹配消息")
            ForEach(results) { message in
                chatBubble(message)
                    .id(message.id)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo("chat-bottom", anchor: .bottom)
        }
    }

    private var emptyChatHint: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("还没有对话")
                .font(.subheadline.weight(.semibold))
            Text("在下面写一个话题，先让「\(accountName(.a))」回复，再交给「\(accountName(.b))」接着聊。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 18)
    }

    private func chatBubble(_ message: AccountLinkMessage) -> some View {
        let isFromA = message.from == .a
        let profile = profileForSide(message.from)
        return HStack(alignment: .bottom, spacing: 8) {
            if isFromA {
                incomingCard(message, profile: profile)
                Spacer(minLength: 30)
            } else {
                Spacer(minLength: 30)
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(bubbleTitle(message.from))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(message.at, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(message.text)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            AppTint.activeColor.opacity(0.28),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                headerAvatar(profile, size: 26)
            }
        }
        .frame(maxWidth: .infinity, alignment: isFromA ? .leading : .trailing)
        .accessibilityElement(children: .combine)
    }

    private func incomingCard(_ message: AccountLinkMessage, profile: MuseProfile?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                headerAvatar(profile, size: 24)
                Text(bubbleTitle(message.from))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(message.at, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(message.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            copyMessageButton(message.text)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flatCardBackground(cornerRadius: 18)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func copyMessageButton(_ text: String) -> some View {
        Button {
            Haptics.buttonTap()
            UIPasteboard.general.string = text
            showCopyNotice("已复制这条回复")
        } label: {
            Label("复制", systemImage: "doc.on.doc")
                .font(.caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var streamingBubble: some View {
        let side = runner.speakingSide
        let isFromA = side != .b
        let profile = profileForSide(side)
        return HStack(alignment: .bottom, spacing: 8) {
            if isFromA {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        headerAvatar(profile, size: 24)
                        Text(streamingHeading(side))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .bottom, spacing: 8) {
                        Text(runner.streamingText.isEmpty ? "…" : runner.streamingText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        stopButton
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .flatCardBackground(cornerRadius: 18)
                Spacer(minLength: 30)
            } else {
                Spacer(minLength: 30)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(streamingHeading(side))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(alignment: .bottom, spacing: 8) {
                        Text(runner.streamingText.isEmpty ? "…" : runner.streamingText)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                        stopButton
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        AppTint.activeColor.opacity(0.28),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                headerAvatar(profile, size: 26)
            }
        }
        .frame(maxWidth: .infinity, alignment: isFromA ? .leading : .trailing)
    }

    private var stopButton: some View {
        Button {
            Haptics.buttonTap()
            runner.stop()
        } label: {
            Image(systemName: "stop.circle.fill")
                .font(.title3)
                .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("停止")
    }

    private func profileForSide(_ side: AccountLinkSide?) -> MuseProfile? {
        guard let side else { return nil }
        return side == .a ? firstProfile : secondProfile
    }

    private func bubbleTitle(_ side: AccountLinkSide) -> String {
        let letter = side == .a ? "A" : "B"
        return "账号 \(letter) · \(accountName(side))"
    }

    private func streamingHeading(_ side: AccountLinkSide?) -> String {
        guard let side else { return "正在准备…" }
        return "\(bubbleTitle(side)) · 正在回复…"
    }

    private func approvalCard(_ pending: AccountLinkPendingForward) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                "把「\(accountName(pending.from))」的回复发给「\(accountName(pending.to))」？",
                systemImage: "checkmark.shield"
            )
            .font(.subheadline.weight(.semibold))
            Text(pending.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(6)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Button("允许一次") {
                    Haptics.buttonTap()
                    runner.approvePending()
                }
                .buttonStyle(.borderedProminent)
                Button("本场都允许") {
                    Haptics.buttonTap()
                    runner.approveAllThisRun()
                }
                .buttonStyle(.bordered)
                Button("停止", role: .destructive) {
                    Haptics.buttonTap()
                    runner.stop()
                }
                .buttonStyle(.bordered)
            }
            .font(.footnote)
            Text("「其他私密信息先问我」已开启，所以这条回复先经你同意再发给对方。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.orange.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private func errorCard(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(error)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Button("知道了") { runner.clearError() }
                .font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    // MARK: - 输入框

    @ViewBuilder
    private func composer(_ link: AccountLink) -> some View {
        VStack(spacing: 0) {
            if let reason = blockedReason(link) {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("想让两个账号聊什么？", text: $topic, axis: .vertical)
                    .lineLimit(1...5)
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                    .focused($isComposerFocused)
                    .disabled(!canType(link))
                Button {
                    Haptics.buttonTap()
                    if runner.isRunning {
                        runner.stop()
                    } else {
                        sendTopic()
                    }
                } label: {
                    Image(systemName: runner.isRunning ? "stop.circle.fill" : "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(
                            runner.isRunning || canSend(link) ? AppTint.activeColor : Color.secondary
                        )
                }
                .accessibilityLabel(runner.isRunning ? "停止" : "发送")
                .disabled(!runner.isRunning && !canSend(link))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.ultraThinMaterial)
    }

    private func canType(_ link: AccountLink) -> Bool {
        !link.isPaused && blockedReason(link) == nil && !runner.isRunning && runner.pendingForward == nil
    }

    private func canSend(_ link: AccountLink) -> Bool {
        !trimmedTopic.isEmpty && canType(link)
    }

    private func sendTopic() {
        guard let link, canSend(link) else { return }
        Haptics.buttonTap()
        if runner.start(topic: topic, linkID: linkID, store: store, links: links) {
            topic = ""
        }
    }

    private func blockedReason(_ link: AccountLink) -> String? {
        if link.isPaused { return "这条关联已暂停，继续后才能互相聊。" }
        guard let first = firstProfile, let second = secondProfile else {
            return "关联的一个账号已被删除，不能再互相聊。"
        }
        guard DirectRefreshProtocol.isDirectSite(first), DirectRefreshProtocol.isDirectSite(second) else {
            return "关联对话只支持 Muse、Hark、Cue、Dot 与小豆账号；当前关联的账号是其他网站。"
        }
        return nil
    }

    private func accountName(_ side: AccountLinkSide) -> String {
        let profile = side == .a ? firstProfile : secondProfile
        return profile?.name ?? "已删除的账号"
    }
}
