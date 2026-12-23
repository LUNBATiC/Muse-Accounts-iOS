import SwiftUI

/// 管理保存的代理池：新建或删除代理池，再进入每个池添加节点、导入订阅和测试延迟。
@MainActor
struct ProfileProxyPoolView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = ProfileProxyPoolStore.shared

    @State private var isShowingAddPool = false
    @State private var newPoolName = ""
    @State private var poolPendingDeletion: ProfileProxyPool?

    var body: some View {
        NavigationStack {
            List {
                if store.pools.isEmpty {
                    Section {
                        Text("还没有代理池。新建一个后，可以手动添加节点，或从订阅地址导入 HTTP、HTTPS、SOCKS5 节点；订阅里的 vmess、vless、ss、trojan 节点也会识别出来单独列出，并标「需本地转发」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(store.pools) { pool in
                            NavigationLink {
                                ProfileProxyPoolDetailView(poolID: pool.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(pool.name)
                                        .font(.body.weight(.semibold))
                                    Text(poolSummary(pool))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    poolPendingDeletion = pool
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text("代理池")
                    } footer: {
                        Text("给账号指定代理池后，可固定节点或轮换使用；节点连续失败 \(ProfileProxySupport.consecutiveFailureLimit) 次会冷却 \(Int(ProfileProxySupport.cooldownDuration)) 秒并换下一个，全部不可用时会明确报错，不会直连。")
                    }
                }
            }
            .navigationTitle("代理池")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newPoolName = ""
                        isShowingAddPool = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建代理池")
                }
            }
            .alert("新建代理池", isPresented: $isShowingAddPool) {
                TextField("代理池名称", text: $newPoolName)
                Button("创建") {
                    store.addPool(named: newPoolName)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("名称只用在本机给账号选择；节点和账号密码保存在钥匙串里。")
            }
            .confirmationDialog(
                "删除代理池「\(poolPendingDeletion?.name ?? "")」？",
                isPresented: Binding(
                    get: { poolPendingDeletion != nil },
                    set: { if !$0 { poolPendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: poolPendingDeletion
            ) { pool in
                Button("删除", role: .destructive) {
                    store.deletePool(pool.id)
                    poolPendingDeletion = nil
                }
                Button("取消", role: .cancel) {
                    poolPendingDeletion = nil
                }
            } message: { _ in
                Text("已指定它的账号之后会报代理池不存在，直到重新选择代理池或改用单个代理。")
            }
        }
    }

    private func poolSummary(_ pool: ProfileProxyPool) -> String {
        let localCount = pool.localForwardNodes.count
        var parts: [String] = []
        if localCount > 0 {
            parts.append("\(pool.directNodes.count) 个可用 · \(localCount) 个需本地转发")
        } else {
            parts.append("\(pool.nodes.count) 个节点")
        }
        let subscription = pool.subscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subscription.isEmpty {
            parts.append("有订阅地址")
        }
        return parts.joined(separator: " · ")
    }
}

/// 一个代理池的详情：从订阅导入节点、手动添加节点、逐个或全部测试延迟与可用性。
@MainActor
struct ProfileProxyPoolDetailView: View {
    let poolID: UUID

    @ObservedObject private var store = ProfileProxyPoolStore.shared

    @State private var subscriptionURL = ""
    @State private var isImporting = false
    @State private var importMessage: String?
    @State private var importHasWarnings = false
    @State private var importError: String?

    @State private var nodeKind: ProfileProxyKind = .http
    @State private var nodeHost = ""
    @State private var nodePort = ""
    @State private var nodeUsername = ""
    @State private var nodePassword = ""
    @State private var manualError: String?
    @State private var manualNotice: String?

    @State private var testResults: [UUID: ProfileProxyTestResult] = [:]
    @State private var testingNodeIDs: Set<UUID> = []
    @State private var isTestingAll = false

    private var pool: ProfileProxyPool? {
        store.pool(with: poolID)
    }

    private var trimmedSubscriptionURL: String {
        subscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            if let pool {
                subscriptionSection(pool)
                manualSection(pool)
                nodesSection(pool)
            } else {
                Text("这个代理池已不存在。")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(pool?.name ?? "代理池")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let pool {
                subscriptionURL = pool.subscriptionURL
            }
        }
        .onChange(of: subscriptionURL) { _, _ in
            importMessage = nil
            importHasWarnings = false
            importError = nil
        }
    }

    @ViewBuilder
    private func subscriptionSection(_ pool: ProfileProxyPool) -> some View {
        Section {
            TextField("https://example.com/subscription", text: $subscriptionURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button {
                importSubscription(into: pool.id)
            } label: {
                HStack(spacing: 8) {
                    if isImporting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isImporting ? "正在导入…" : "从订阅导入节点")
                }
            }
            .disabled(isImporting || trimmedSubscriptionURL.isEmpty)
            if let importMessage {
                Text(importMessage)
                    .font(.caption)
                    .foregroundStyle(importHasWarnings ? .orange : .green)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("订阅地址")
        } footer: {
            Text("支持纯文本或 Base64 的 http://、https://、socks5://、socks5h://，以及 vmess://、vless://、ss://、trojan:// 节点；也接受只有 host:port 的行。导入会合并到当前代理池并去重。iOS 目前只能直连 HTTP/HTTPS/SOCKS5，vmess、vless、ss、trojan 节点会单独列出并标「需本地转发」，要等本地转发内核接上后才能使用；无法解析的行会提示，不会静默丢掉。")
        }
    }

    @ViewBuilder
    private func manualSection(_ pool: ProfileProxyPool) -> some View {
        Section {
            Picker("类型", selection: $nodeKind) {
                ForEach(ProfileProxyKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            TextField("地址（主机名或 IP）", text: $nodeHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("端口", text: $nodePort)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.numberPad)
            TextField("用户名（可选）", text: $nodeUsername)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("密码（可选）", text: $nodePassword)
            Button {
                addManualNode(to: pool.id)
            } label: {
                Label("添加节点", systemImage: "plus.circle")
            }
            if let manualError {
                Text(manualError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let manualNotice {
                Text(manualNotice)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        } header: {
            Text("手动添加节点")
        } footer: {
            Text("地址、端口、用户名和密码会和代理池一起保存在钥匙串里。")
        }
    }

    @ViewBuilder
    private func nodesSection(_ pool: ProfileProxyPool) -> some View {
        Section {
            if !pool.directNodes.isEmpty {
                Button {
                    testAllNodes(pool)
                } label: {
                    HStack(spacing: 8) {
                        if isTestingAll {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Label(
                            isTestingAll ? "正在测试全部节点…" : "测试全部节点",
                            systemImage: "speedometer"
                        )
                    }
                }
                .disabled(isTestingAll || !testingNodeIDs.isEmpty)
            }
            if pool.nodes.isEmpty {
                Text("还没有节点。手动添加，或从订阅地址导入。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if pool.directNodes.isEmpty {
                Text("还没有可直接使用的 HTTP、HTTPS、SOCKS5 节点。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(pool.directNodes) { node in
                    nodeRow(node)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                store.removeNode(node.id, from: poolID)
                                testResults[node.id] = nil
                                testingNodeIDs.remove(node.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
        } header: {
            Text(pool.localForwardNodes.isEmpty
                ? "节点（\(pool.directNodes.count)）"
                : "可直接使用（\(pool.directNodes.count)）")
        } footer: {
            Text("iOS 目前只能直连 HTTP、HTTPS、SOCKS5。测试会访问 https://muse.ai/ 并显示可用性与延迟。节点连续失败 \(ProfileProxySupport.consecutiveFailureLimit) 次后会冷却 \(Int(ProfileProxySupport.cooldownDuration)) 秒并换下一个；全部不可用时会明确报错，不会直连。")
        }

        if !pool.localForwardNodes.isEmpty {
            Section {
                ForEach(pool.localForwardNodes) { node in
                    localForwardRow(node)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                store.removeNode(node.id, from: poolID)
                                testResults[node.id] = nil
                                testingNodeIDs.remove(node.id)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            } header: {
                Text("需本地转发（\(pool.localForwardNodes.count)）")
            } footer: {
                Text("这些 vmess、vless、ss、trojan 节点已识别并单独保存在代理池里，标为「需本地转发」；iOS 目前只能直连 HTTP/HTTPS/SOCKS5，它们要等本地转发内核接上后才能使用，暂时不参与连接和延迟测试，也不影响已保存的 HTTP/SOCKS5 节点和账号的代理设置。")
            }
        }
    }

    private func localForwardRow(_ node: ProfileProxyNode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(node.addressText)
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                Label("需本地转发", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Text("需本地转发：iOS 目前只能直连 HTTP/HTTPS/SOCKS5，要等本地转发内核接上后才能使用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    private func nodeRow(_ node: ProfileProxyNode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(node.addressText)
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if ProfileProxySupport.isCoolingDown(node.id) {
                        let remaining = max(
                            1,
                            Int(ProfileProxySupport.cooldownRemaining(node.id).rounded(.up))
                        )
                        Label("冷却中 \(remaining) 秒", systemImage: "hourglass")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
            }
            if !node.username.isEmpty {
                Text("账号：\(node.username)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    testNode(node)
                } label: {
                    if testingNodeIDs.contains(node.id) {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("测试", systemImage: "speedometer")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(testingNodeIDs.contains(node.id) || isTestingAll)
                if let result = testResults[node.id] {
                    Text(result.success
                        ? "可用 · \(result.latencyMilliseconds ?? 0) ms"
                        : result.message)
                        .font(.caption)
                        .foregroundStyle(result.success ? .green : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func importSubscription(into poolID: UUID) {
        let raw = trimmedSubscriptionURL
        guard !raw.isEmpty else { return }
        importMessage = nil
        importHasWarnings = false
        importError = nil
        isImporting = true
        Task { @MainActor in
            do {
                let outcome = try await store.importSubscription(urlString: raw, into: poolID)
                importMessage = outcome.message
                importHasWarnings = outcome.hasWarnings
            } catch {
                importError = error.localizedDescription
            }
            isImporting = false
        }
    }

    private func addManualNode(to poolID: UUID) {
        let portText = nodePort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(portText), (1...65535).contains(port) else {
            manualError = "请填写 1–65535 的端口。"
            manualNotice = nil
            return
        }
        let host = ProfileProxySettings.normalizedHost(nodeHost)
        guard !host.isEmpty else {
            manualError = "请填写代理地址。"
            manualNotice = nil
            return
        }
        guard store.addNode(
            to: poolID,
            kind: nodeKind,
            host: host,
            port: port,
            username: nodeUsername,
            password: nodePassword
        ) != nil else {
            manualError = "无法添加节点，请确认代理池还在。"
            manualNotice = nil
            return
        }
        manualError = nil
        manualNotice = "已添加节点。"
        nodeHost = ""
        nodePort = ""
        nodeUsername = ""
        nodePassword = ""
    }

    private func testNode(_ node: ProfileProxyNode) {
        guard !testingNodeIDs.contains(node.id) else { return }
        testingNodeIDs.insert(node.id)
        Task { @MainActor in
            let result = await ProfileProxySupport.testNode(node)
            testingNodeIDs.remove(node.id)
            testResults[node.id] = result
        }
    }

    private func testAllNodes(_ pool: ProfileProxyPool) {
        guard !isTestingAll else { return }
        isTestingAll = true
        Task { @MainActor in
            for node in pool.directNodes {
                if testingNodeIDs.contains(node.id) { continue }
                testingNodeIDs.insert(node.id)
                let result = await ProfileProxySupport.testNode(node)
                testingNodeIDs.remove(node.id)
                testResults[node.id] = result
            }
            isTestingAll = false
        }
    }
}
