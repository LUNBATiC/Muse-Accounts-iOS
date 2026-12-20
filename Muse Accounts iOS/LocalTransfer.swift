import Foundation
import Network

/// 两台设备在同一个 Wi-Fi 下直接传备份：一台把备份开在自己的屏幕上，
/// 另一台扫一下二维码就拿走，中间不经过任何服务器。
@MainActor
final class LocalTransferServer: ObservableObject {
    enum State: Equatable {
        case idle
        case listening(port: UInt16)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var connectedCount = 0
    @Published private(set) var lastDeliveredAt: Date?

    /// 每次开服都换一个随机口令，二维码里带着它，别人猜不到。
    private(set) var code = ""
    private var payload: Data = Data()
    private var listener: NWListener?

    /// 端口由系统挑一个空闲的，再读回来放进二维码。
    func start(payload: Data) async {
        stop()
        self.payload = payload
        code = Self.randomCode()

        let port = NWEndpoint.Port(rawValue: 0) ?? .any
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: port) else {
            state = .failed("无法在本地监听端口，请检查网络设置。")
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor in
                guard let self else { return }
                switch newState {
                case .ready:
                    let actual = listener.port?.rawValue ?? 0
                    self.state = .listening(port: actual)
                case .failed(let error):
                    self.state = .failed(error.localizedDescription)
                case .cancelled:
                    if case .listening = self.state {
                        self.state = .idle
                    }
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                self?.handle(connection)
            }
        }
        listener.start(queue: DispatchQueue(label: "muse.localtransfer"))
    }

    func stop() {
        listener?.cancel()
        listener = nil
        state = .idle
        code = ""
    }

    /// 二维码内容：地址、端口、口令，扫到就能直接下载。
    func shareURL(address: String) -> String? {
        guard case let .listening(port) = state, port > 0 else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = address
        components.port = Int(port)
        components.path = "/backup"
        components.queryItems = [URLQueryItem(name: "code", value: code)]
        return components.string
    }

    // MARK: - 一个最小的 HTTP 服务

    private func handle(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue(label: "muse.localtransfer.connection"))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self else {
                    connection.cancel()
                    return
                }
                if error != nil {
                    connection.cancel()
                    return
                }
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let target = request
                    .split(separator: "\r\n", maxSplits: 1)
                    .first?
                    .split(separator: " ")
                    .dropFirst()
                    .first
                    .map(String.init) ?? ""

                if target.contains("code=\(self.code)") {
                    self.respond(connection, body: self.payload, contentType: "application/json")
                    self.connectedCount += 1
                    self.lastDeliveredAt = Date()
                } else {
                    self.respond(
                        connection,
                        body: Data("口令不对，请重新扫二维码。".utf8),
                        contentType: "text/plain; charset=utf-8",
                        status: "403 Forbidden"
                    )
                }
            }
        }
    }

    private func respond(
        _ connection: NWConnection,
        body: Data,
        contentType: String,
        status: String = "200 OK"
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func randomCode() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<8).map { _ in letters.randomElement() ?? "A" })
    }
}

/// 从另一台设备拉取备份。
enum LocalTransferClient {
    static func download(from address: String) async throws -> Data {
        guard let url = URL(string: address),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw TransferError.badAddress
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw TransferError.server(String(data: data, encoding: .utf8) ?? "对方拒绝了这次请求")
        }
        guard !data.isEmpty else { throw TransferError.empty }
        return data
    }

    /// 本机的局域网地址，放在二维码里让另一台设备连过来。
    static func localAddress() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var address: String?
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let entry = current.pointee
            let flags = Int32(entry.ifa_flags)
            let isUp = (flags & IFF_UP) == IFF_UP
            let isLoopback = (flags & IFF_LOOPBACK) == IFF_LOOPBACK
            if isUp, !isLoopback, let raw = entry.ifa_addr,
               raw.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(raw, socklen_t(raw.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let value = String(cString: host)
                    if !value.isEmpty, value != "127.0.0.1" {
                        address = value
                    }
                }
            }
            pointer = entry.ifa_next
        }
        return address
    }

    enum TransferError: LocalizedError {
        case badAddress
        case empty
        case server(String)

        var errorDescription: String? {
            switch self {
            case .badAddress:
                "二维码里的地址不是一个可以访问的链接。"
            case .empty:
                "对方没有给出任何内容。"
            case .server(let message):
                message
            }
        }
    }
}
