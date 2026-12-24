import Combine
import Foundation
import Network

/// 实时同步的本机设置：WebSocket 服务端地址、开关，以及是否在本机开启服务端。
/// 这些只保存在这台手机上，不随账号资料和设置同步给对端。
enum RealtimeSyncSettings {
    static let addressKey = "muse-accounts:ios:realtime-sync-address:v1"
    static let enabledKey = "muse-accounts:ios:realtime-sync-enabled:v1"
    static let hostingKey = "muse-accounts:ios:realtime-sync-hosting:v1"

    static var address: String {
        get { UserDefaults.standard.string(forKey: addressKey) ?? "" }
        set {
            UserDefaults.standard.set(
                newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                forKey: addressKey
            )
        }
    }

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var isHosting: Bool {
        get { UserDefaults.standard.bool(forKey: hostingKey) }
        set { UserDefaults.standard.set(newValue, forKey: hostingKey) }
    }

    /// 只接受 ws:// 或 wss://；只填 192.168.1.10:8766 时自动补上 ws://。
    static func normalizedAddress(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.lowercased().contains("://") {
            text = "ws://" + text
        }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return text
    }

    static func validatedURL(_ raw: String) -> URL? {
        guard let normalized = normalizedAddress(raw) else { return nil }
        return URL(string: normalized)
    }
}

enum RealtimeSyncError: LocalizedError {
    case invalidAddress
    case timeout
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "请填写以 ws:// 或 wss:// 开头的服务端地址。"
        case .timeout:
            return "连接超时，请确认两台设备在同一个 Wi-Fi 下，并已开启服务端。"
        case .network(let message):
            return message
        }
    }
}

/// 实时通道里的一条事件记录：连接、断开、重连与推送成功或失败。
struct RealtimeSyncEvent: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case connected
        case disconnected
        case reconnecting
        case reconnected
        case pushed
        case pushFailed
    }

    let id: UUID
    let date: Date
    let kind: Kind
    let message: String

    init(kind: Kind, message: String, date: Date = Date()) {
        self.id = UUID()
        self.date = date
        self.kind = kind
        self.message = message
    }
}

/// 实时通道事件的本机记录：只记连接、断开、重连与推送，保存在这台手机上，不进同步备份。
@MainActor
final class RealtimeSyncLog: ObservableObject {
    static let shared = RealtimeSyncLog()
    static let maximumEntries = 30
    private static let entriesKey = "muse-accounts:ios:realtime-sync-events:v1"
    private static let failureReasonKey = "muse-accounts:ios:realtime-sync-last-failure-reason:v1"
    private static let failureDateKey = "muse-accounts:ios:realtime-sync-last-failure-date:v1"

    @Published private(set) var entries: [RealtimeSyncEvent] = []
    @Published private(set) var lastFailureReason: String?
    @Published private(set) var lastFailureAt: Date?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.entriesKey),
           let decoded = try? JSONDecoder().decode([RealtimeSyncEvent].self, from: data) {
            entries = Array(decoded.prefix(Self.maximumEntries))
        }
        if let reason = UserDefaults.standard.string(forKey: Self.failureReasonKey),
           !reason.isEmpty,
           let date = UserDefaults.standard.object(forKey: Self.failureDateKey) as? Date {
            lastFailureReason = reason
            lastFailureAt = date
        }
    }

    /// 记下一条实时通道事件；失败时同时保留最近一次失败的原因和时间。
    func record(_ kind: RealtimeSyncEvent.Kind, _ message: String, failureReason: String? = nil) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let event = RealtimeSyncEvent(kind: kind, message: trimmed)
        entries.insert(event, at: 0)
        if entries.count > Self.maximumEntries {
            entries.removeLast(entries.count - Self.maximumEntries)
        }
        persistEntries()
        let reason = failureReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let failure = kind == .pushFailed ? (reason?.isEmpty == false ? reason : trimmed) : reason
        if let failure, !failure.isEmpty {
            lastFailureReason = failure
            lastFailureAt = event.date
            UserDefaults.standard.set(failure, forKey: Self.failureReasonKey)
            UserDefaults.standard.set(event.date, forKey: Self.failureDateKey)
        }
    }

    /// 一键清空这些记录和最近一次失败，不改其他任何设置。
    func clear() {
        entries = []
        lastFailureReason = nil
        lastFailureAt = nil
        UserDefaults.standard.removeObject(forKey: Self.entriesKey)
        UserDefaults.standard.removeObject(forKey: Self.failureReasonKey)
        UserDefaults.standard.removeObject(forKey: Self.failureDateKey)
    }

    private func persistEntries() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: Self.entriesKey)
    }
}

/// 实时通道里的一条消息：同步账号资料和设置，或只用来确认连接仍然在。
struct RealtimeSyncMessage: Codable {
    let type: String
    let payload: SyncClient.Payload?
}

/// 实时通道的编码：和云同步用同一份账号资料与设置，按固定顺序编码以便去重和防止回声。
enum RealtimeSyncCodec {
    static let maximumMessageSize = 16 * 1024 * 1024
    static let typeSync = "sync"
    static let typePing = "ping"
    static let typePong = "pong"

    static let pingText = "{\"type\":\"ping\"}"
    static let pongText = "{\"type\":\"pong\"}"

    static func payloadData(_ payload: SyncClient.Payload) -> Data? {
        encode(RealtimeSyncMessage(type: typeSync, payload: payload))
    }

    static func canonicalData(for message: RealtimeSyncMessage) -> Data? {
        encode(message)
    }

    static func encode(_ message: RealtimeSyncMessage) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(message)
    }

    static func decode(_ data: Data) -> RealtimeSyncMessage? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RealtimeSyncMessage.self, from: data)
    }

    static func decode(_ text: String) -> RealtimeSyncMessage? {
        guard let data = text.data(using: .utf8) else { return nil }
        return decode(data)
    }
}

/// 连接实时同步服务端或测试一个服务端地址。
enum RealtimeSyncClient {
    static func makeSession(
        timeout: TimeInterval = 10,
        resourceTimeout: TimeInterval = 12
    ) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    /// 连上 WebSocket 并真正发出一条消息，确认地址可用后立刻关闭。
    static func test(address raw: String) async throws -> String {
        guard let url = RealtimeSyncSettings.validatedURL(raw) else {
            throw RealtimeSyncError.invalidAddress
        }
        let session = makeSession()
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = RealtimeSyncCodec.maximumMessageSize
        task.resume()
        let started = Date()
        do {
            try await task.send(.string(RealtimeSyncCodec.pingText))
        } catch {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            throw describe(error)
        }
        let elapsed = Date().timeIntervalSince(started)
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
        let milliseconds = max(0, Int((elapsed * 1000).rounded()))
        let seconds = String(format: "%.2f", elapsed)
        return "连接成功 · \(milliseconds) ms（\(seconds) 秒）"
    }

    static func describe(_ error: Error) -> RealtimeSyncError {
        if let realtime = error as? RealtimeSyncError { return realtime }
        let nsError = error as NSError
        switch nsError.code {
        case NSURLErrorTimedOut:
            return .timeout
        case NSURLErrorCannotConnectToHost,
             NSURLErrorCannotFindHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorNotConnectedToInternet:
            return .network("无法连接到服务端：\(nsError.localizedDescription)")
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return .network("系统阻止了明文 ws:// 连接，请改用 wss:// 或检查本地网络权限。")
        default:
            return .network("连接失败：\(nsError.localizedDescription)")
        }
    }
}

/// 局域网里的 WebSocket 服务端：沿用局域网直传的监听方式，把账号资料和设置变化推给连上的设备。
@MainActor
final class RealtimeSyncServer {
    enum State: Equatable {
        case idle
        case listening(port: UInt16)
        case failed(String)
    }

    static let preferredPort: UInt16 = 8766

    private(set) var state: State = .idle {
        didSet {
            if oldValue != state { onStateChange?(state) }
        }
    }
    private(set) var connectedCount = 0 {
        didSet {
            if oldValue != connectedCount { onClientsChange?(connectedCount) }
        }
    }

    var onPayload: (@MainActor (SyncClient.Payload) -> Void)?
    var onStateChange: (@MainActor (State) -> Void)?
    var onClientsChange: (@MainActor (Int) -> Void)?

    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private let queue = DispatchQueue(label: "muse.realtime-sync.server")

    /// 优先用固定端口，这样另一台设备保存下来的地址在服务端重开后仍然可用；被占用时换一个空闲端口。
    func start() {
        stop()
        startListener(on: Self.preferredPort, allowsFallback: true)
    }

    private func startListener(on port: UInt16, allowsFallback: Bool) {
        let requestedPort = NWEndpoint.Port(rawValue: port) ?? .any
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = RealtimeSyncCodec.maximumMessageSize
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        guard let listener = try? NWListener(using: parameters, on: requestedPort) else {
            if allowsFallback, port != 0 {
                startListener(on: 0, allowsFallback: false)
            } else {
                state = .failed("无法在本机开启实时同步服务。")
            }
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] newState in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                switch newState {
                case .ready:
                    self.state = .listening(port: listener.port?.rawValue ?? port)
                case .failed(let error):
                    self.invalidateListener()
                    if allowsFallback, port != 0 {
                        self.startListener(on: 0, allowsFallback: false)
                    } else {
                        self.state = .failed("无法开启本机服务：\(error.localizedDescription)")
                    }
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else {
                    connection.cancel()
                    return
                }
                self.accept(connection)
            }
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values {
            connection.cancel()
        }
        connections.removeAll()
        if connectedCount != 0 { connectedCount = 0 }
        if state != .idle { state = .idle }
    }

    /// 把一份同步内容发给所有已连接的设备，返回发出了几份。
    @discardableResult
    func broadcast(text: String) -> Int {
        var sent = 0
        for connection in connections.values {
            send(text: text, to: connection)
            sent += 1
        }
        return sent
    }

    /// 本机服务端地址，放进二维码或让另一台设备手动填写。
    func shareURL(address: String) -> String? {
        guard case let .listening(port) = state, port > 0 else { return nil }
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "ws"
        components.host = host
        components.port = Int(port)
        components.path = "/sync"
        return components.string
    }

    private func invalidateListener() {
        listener?.cancel()
        listener = nil
        for connection in connections.values {
            connection.cancel()
        }
        connections.removeAll()
        if connectedCount != 0 { connectedCount = 0 }
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        connections[id] = connection
        connectedCount = connections.count
        connection.start(queue: queue)
        receiveNext(on: connection, id: id)
    }

    private func receiveNext(on connection: NWConnection, id: UUID) {
        connection.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self,
                      let current = self.connections[id],
                      current === connection else {
                    return
                }
                if let data, !data.isEmpty {
                    self.handle(data: data, from: connection, id: id)
                }
                if error == nil {
                    self.receiveNext(on: connection, id: id)
                } else {
                    self.remove(id)
                }
            }
        }
    }

    private func handle(data: Data, from connection: NWConnection, id: UUID) {
        guard let message = RealtimeSyncCodec.decode(data) else { return }
        switch message.type {
        case RealtimeSyncCodec.typePing:
            send(text: RealtimeSyncCodec.pongText, to: connection)
        case RealtimeSyncCodec.typeSync:
            guard let payload = message.payload else { return }
            if let text = String(data: data, encoding: .utf8) {
                broadcast(text: text, excluding: id)
            }
            onPayload?(payload)
        default:
            break
        }
    }

    private func broadcast(text: String, excluding id: UUID) {
        for (otherID, connection) in connections where otherID != id {
            send(text: text, to: connection)
        }
    }

    private func send(text: String, to connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(
            content: Data(text.utf8),
            contentContext: context,
            isComplete: true,
            completion: .contentProcessed { _ in }
        )
    }

    private func remove(_ id: UUID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connection.cancel()
        connectedCount = connections.count
    }
}

/// 实时同步的调度：保存服务端地址并保持 WebSocket 长连接，
/// 账号资料或设置一变就在几秒内推给对端；失败时保留手动上传/下载作为退路。
@MainActor
final class RealtimeSyncManager: ObservableObject {
    enum ConnectionState: Equatable {
        case off
        case connecting
        case connected
        case waiting(String)
        case failed(String)
    }

    @Published private(set) var state: ConnectionState = .off
    @Published private(set) var isEnabled = RealtimeSyncSettings.isEnabled
    @Published private(set) var clientAddress = RealtimeSyncSettings.address
    @Published private(set) var isHosting = RealtimeSyncSettings.isHosting
    @Published private(set) var serverState: RealtimeSyncServer.State = .idle
    @Published private(set) var connectedClients = 0
    @Published private(set) var lastSentAt: Date?
    @Published private(set) var lastReceivedAt: Date?
    @Published private(set) var lastError: String?

    let server = RealtimeSyncServer()

    private var makePayload: (() -> SyncClient.Payload)?
    private var applyPayload: ((SyncClient.Payload) -> Void)?
    private var socket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var isClientConnected = false
    private var isActive = true
    private var reconnectAttempt = 0
    private var pendingData: Data?
    private var lastSyncedData: Data?
    private var connectionTask: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?

    init() {
        server.onPayload = { [weak self] payload in
            self?.receive(payload: payload)
        }
        server.onStateChange = { [weak self] newState in
            guard let self else { return }
            let previous = self.serverState
            self.serverState = newState
            if previous != newState {
                switch newState {
                case .listening(let port):
                    RealtimeSyncLog.shared.record(.connected, "本机服务已开启（端口 \(port)）")
                case .failed(let message):
                    RealtimeSyncLog.shared.record(
                        .disconnected,
                        "本机服务失败：\(message)",
                        failureReason: message
                    )
                case .idle:
                    break
                }
            }
            self.refreshIdleState()
        }
        server.onClientsChange = { [weak self] count in
            guard let self else { return }
            let previous = self.connectedClients
            self.connectedClients = count
            if count > previous {
                RealtimeSyncLog.shared.record(.connected, "有设备连接到本机服务（共 \(count) 台）")
            } else if count < previous {
                RealtimeSyncLog.shared.record(.disconnected, "有设备断开本机服务（剩 \(count) 台）")
            }
            if count > 0 {
                self.flushPendingPayload()
            }
            self.refreshIdleState()
        }
    }

    func configure(
        makePayload: @escaping () -> SyncClient.Payload,
        applyPayload: @escaping (SyncClient.Payload) -> Void
    ) {
        self.makePayload = makePayload
        self.applyPayload = applyPayload
        // 记下启动时的内容作为基线，只有之后真的改了账号资料或设置才推送。
        if let data = RealtimeSyncCodec.payloadData(makePayload()) {
            lastSyncedData = data
        }
    }

    /// 云同步页里的「实时同步」摘要。
    var summaryText: String {
        switch state {
        case .connected:
            return "已连接"
        case .connecting:
            return "连接中…"
        case .waiting:
            return "未连接"
        case .failed:
            return "连接失败"
        case .off:
            if isHosting {
                switch serverState {
                case .listening:
                    return connectedClients > 0
                        ? "本机共享中 · \(connectedClients) 台设备"
                        : "本机共享中"
                case .failed:
                    return "本机服务失败"
                case .idle:
                    return isActive ? "正在开启本机服务…" : "未开启"
                }
            }
            return "未开启"
        }
    }

    var statusText: String {
        switch state {
        case .off:
            if isHosting {
                switch serverState {
                case .listening(let port):
                    return "本机服务已开启（端口 \(port)）"
                case .failed(let message):
                    return message
                case .idle:
                    return isActive ? "正在开启本机服务…" : "本机服务未开启"
                }
            }
            return isEnabled ? "未连接" : "未开启"
        case .connecting:
            return "正在连接服务端…"
        case .connected:
            return "已连接服务端"
        case .waiting(let message):
            return message
        case .failed(let message):
            return message
        }
    }

    /// 按已保存的地址、开关和本机服务开关重新配置。
    func applySettings() {
        let newEnabled = RealtimeSyncSettings.isEnabled
        let newAddress = RealtimeSyncSettings.address
        let newHosting = RealtimeSyncSettings.isHosting
        let enabledChanged = newEnabled != isEnabled
        let addressChanged = newAddress != clientAddress
        let hostingChanged = newHosting != isHosting
        isEnabled = newEnabled
        clientAddress = newAddress
        isHosting = newHosting

        if newHosting {
            if hostingChanged || server.state == .idle {
                server.start()
            }
        } else if hostingChanged || server.state != .idle {
            let wasListening = server.state != .idle
            server.stop()
            if wasListening {
                RealtimeSyncLog.shared.record(.disconnected, "本机服务已关闭")
            }
        }

        guard newEnabled else {
            disconnectClient(reason: enabledChanged ? "已关闭「改完就同步」" : nil)
            refreshIdleState()
            return
        }
        guard RealtimeSyncSettings.validatedURL(newAddress) != nil else {
            disconnectClient(reason: isClientConnected ? "服务端地址无效，已断开连接" : nil)
            state = .failed("请填写 ws:// 或 wss:// 服务端地址")
            return
        }
        if enabledChanged || addressChanged || (!isClientConnected && reconnectTask == nil && socket == nil) {
            if addressChanged, isClientConnected {
                RealtimeSyncLog.shared.record(.reconnecting, "服务端地址已更改，正在重新连接")
            }
            reconnectAttempt = 0
            connectNow()
        }
    }

    /// App 回到前台：重新连接服务端，并恢复本机服务。
    func activate() {
        isActive = true
        let newEnabled = RealtimeSyncSettings.isEnabled
        let newAddress = RealtimeSyncSettings.address
        let newHosting = RealtimeSyncSettings.isHosting
        isEnabled = newEnabled
        clientAddress = newAddress
        isHosting = newHosting
        if newHosting, server.state == .idle {
            server.start()
        }
        if newEnabled {
            guard RealtimeSyncSettings.validatedURL(newAddress) != nil else {
                disconnectClient()
                state = .failed("请填写 ws:// 或 wss:// 服务端地址")
                return
            }
            if !isClientConnected, socket == nil {
                reconnectAttempt = 0
                connectNow()
            }
        } else {
            disconnectClient()
            refreshIdleState()
        }
    }

    /// App 离开前台：断开长连接并停止监听，回到前台时再恢复；设置保持不变。
    func pause() {
        isActive = false
        let wasConnected = isClientConnected
        let wasListening = server.state != .idle
        disconnectClient()
        if server.state != .idle {
            server.stop()
        }
        state = .off
        if wasConnected || wasListening {
            RealtimeSyncLog.shared.record(.disconnected, "已断开实时通道：App 离开前台")
        }
    }

    /// 账号资料或设置变化后调用：合并短时间内的多次变化，约 1 秒后推送最新内容。
    func noteLocalChange() {
        guard isEnabled || isHosting else { return }
        guard makePayload != nil else { return }
        pushTask?.cancel()
        pushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self else { return }
            await self.pushCurrentPayload()
        }
    }

    private func refreshIdleState() {
        guard !isEnabled else { return }
        switch state {
        case .connected, .connecting, .waiting, .failed:
            state = .off
        case .off:
            break
        }
    }

    private func connectNow() {
        guard isActive else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        connectionTask?.cancel()
        connectionTask = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
        isClientConnected = false

        guard isEnabled else {
            state = .off
            return
        }
        guard let url = RealtimeSyncSettings.validatedURL(clientAddress) else {
            state = .failed("请填写 ws:// 或 wss:// 服务端地址")
            return
        }
        state = .connecting
        lastError = nil

        let session = RealtimeSyncClient.makeSession(timeout: 60, resourceTimeout: 86_400)
        let socket = session.webSocketTask(with: url)
        socket.maximumMessageSize = RealtimeSyncCodec.maximumMessageSize
        self.session = session
        self.socket = socket
        socket.resume()

        connectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await socket.send(.string(RealtimeSyncCodec.pingText))
            } catch {
                guard !Task.isCancelled, self.socket === socket else { return }
                self.handleClientFailure(error)
                return
            }
            guard !Task.isCancelled, self.socket === socket else { return }
            let wasReconnect = self.reconnectAttempt > 0
            self.isClientConnected = true
            self.state = .connected
            self.reconnectAttempt = 0
            self.lastError = nil
            RealtimeSyncLog.shared.record(
                wasReconnect ? .reconnected : .connected,
                wasReconnect ? "已重新连接服务端" : "已连接服务端"
            )
            self.startKeepalive(for: socket)
            self.flushPendingPayload()
            await self.receiveLoop(socket)
        }
    }

    private func receiveLoop(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await socket.receive()
                guard !Task.isCancelled, self.socket === socket else { return }
                switch message {
                case .string(let text):
                    handleIncoming(text: text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handleIncoming(text: text)
                    }
                @unknown default:
                    break
                }
            } catch {
                guard !Task.isCancelled, self.socket === socket else { return }
                handleClientFailure(error)
                return
            }
        }
    }

    private func startKeepalive(for socket: URLSessionWebSocketTask) {
        keepaliveTask?.cancel()
        keepaliveTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled,
                      let self,
                      self.socket === socket,
                      self.isClientConnected else {
                    return
                }
                do {
                    try await socket.send(.string(RealtimeSyncCodec.pingText))
                } catch {
                    guard !Task.isCancelled, self.socket === socket else { return }
                    self.handleClientFailure(error)
                    return
                }
            }
        }
    }

    private func handleClientFailure(_ error: Error) {
        let described = RealtimeSyncClient.describe(error)
        let message = described.errorDescription ?? "连接失败"
        lastError = message
        keepaliveTask?.cancel()
        keepaliveTask = nil
        socket?.cancel(with: .abnormalClosure, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
        isClientConnected = false
        connectionTask?.cancel()
        connectionTask = nil

        guard isEnabled, isActive else {
            state = .off
            return
        }
        RealtimeSyncLog.shared.record(
            .disconnected,
            "连接断开：\(message)",
            failureReason: message
        )
        let delay = nextReconnectDelay()
        state = .waiting("连接断开：\(message)；\(Int(delay)) 秒后重连，也可以先用云同步页里的手动上传和拉取。")
        RealtimeSyncLog.shared.record(.reconnecting, "\(Int(delay)) 秒后重连服务端")
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isEnabled, self.isActive else { return }
            self.connectNow()
        }
    }

    private func nextReconnectDelay() -> TimeInterval {
        let delays: [TimeInterval] = [2, 5, 10, 30]
        let delay = delays[min(reconnectAttempt, delays.count - 1)]
        reconnectAttempt += 1
        return delay
    }

    private func disconnectClient(reason: String? = nil) {
        let wasConnected = isClientConnected
        reconnectTask?.cancel()
        reconnectTask = nil
        keepaliveTask?.cancel()
        keepaliveTask = nil
        connectionTask?.cancel()
        connectionTask = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session?.invalidateAndCancel()
        session = nil
        isClientConnected = false
        state = .off
        if wasConnected, let reason {
            RealtimeSyncLog.shared.record(.disconnected, reason)
        }
    }

    private func pushCurrentPayload() async {
        guard isEnabled || isHosting else { return }
        guard let makePayload else { return }
        let payload = makePayload()
        // 整份账号资料和设置可能有几百条，编码放到后台线程，避免改完设置后卡一下。
        let data = await Task.detached(priority: .utility) {
            RealtimeSyncCodec.payloadData(payload)
        }.value
        guard !Task.isCancelled else { return }
        guard let data else { return }
        if data == lastSyncedData {
            pendingData = nil
            return
        }
        pendingData = data
        deliverPendingPayload()
    }

    private func deliverPendingPayload() {
        guard let data = pendingData,
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        let sendingViaClient = isClientConnected && socket != nil
        if sendingViaClient, let socket {
            sendViaClient(socket, text: text, data: data)
        }
        var sentViaServer = 0
        if isHosting, server.connectedCount > 0 {
            let sent = server.broadcast(text: text)
            if sent > 0 {
                sentViaServer = sent
                lastSentAt = Date()
                lastError = nil
                if !sendingViaClient {
                    lastSyncedData = data
                    if pendingData == data { pendingData = nil }
                }
                RealtimeSyncLog.shared.record(.pushed, "已推送给本机连上的 \(sent) 台设备")
            }
        }
        if !sendingViaClient, sentViaServer == 0 {
            let reason = isHosting ? "还没有设备连接到本机服务" : "实时通道未连接"
            RealtimeSyncLog.shared.record(.pushFailed, "推送失败：\(reason)", failureReason: reason)
        }
    }

    private func sendViaClient(_ socket: URLSessionWebSocketTask, text: String, data: Data) {
        Task { @MainActor [weak self] in
            do {
                try await socket.send(.string(text))
                guard let self,
                      self.socket === socket,
                      self.isClientConnected else {
                    return
                }
                RealtimeSyncLog.shared.record(.pushed, "已推送账号资料和设置")
                guard self.pendingData == data else { return }
                self.lastSyncedData = data
                self.lastSentAt = Date()
                self.lastError = nil
                self.pendingData = nil
            } catch {
                guard let self, self.socket === socket else { return }
                let reason = RealtimeSyncClient.describe(error).errorDescription ?? "连接失败"
                RealtimeSyncLog.shared.record(
                    .pushFailed,
                    "推送失败：\(reason)",
                    failureReason: reason
                )
                self.handleClientFailure(error)
            }
        }
    }

    private func flushPendingPayload() {
        guard pendingData != nil else { return }
        deliverPendingPayload()
    }

    private func handleIncoming(text: String) {
        guard let message = RealtimeSyncCodec.decode(text) else { return }
        if message.type == RealtimeSyncCodec.typePong { return }
        guard message.type == RealtimeSyncCodec.typeSync,
              let payload = message.payload else {
            return
        }
        processIncoming(payload: payload, message: message)
    }

    private func receive(payload: SyncClient.Payload) {
        let message = RealtimeSyncMessage(type: RealtimeSyncCodec.typeSync, payload: payload)
        processIncoming(payload: payload, message: message)
    }

    private func processIncoming(payload: SyncClient.Payload, message: RealtimeSyncMessage) {
        guard let canonical = RealtimeSyncCodec.canonicalData(for: message) else { return }
        if canonical == lastSyncedData { return }
        lastSyncedData = canonical
        pendingData = nil
        pushTask?.cancel()
        pushTask = nil
        lastReceivedAt = Date()
        lastError = nil
        applyPayload?(payload)
        // 应用设置时合并模板等操作可能让本机内容与刚收到的副本略有不同，
        // 把应用后的本机内容记为已同步，避免两边来回推送。
        if let makePayload, let local = RealtimeSyncCodec.payloadData(makePayload()) {
            lastSyncedData = local
        }
        pushTask?.cancel()
        pushTask = nil
    }
}
