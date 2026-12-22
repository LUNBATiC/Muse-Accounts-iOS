import CryptoKit
import Foundation

/// Noise 读取或解密时出的错都是「这一轮直连不可用」，调用方可以回到网页会话。
enum MuseNoiseError: LocalizedError {
    case truncated
    case handshake(String)
    case crypto(String)
    case timeout(String)
    case reset(UInt64, String, String)
    case closed(String?)
    case cvm

    var errorDescription: String? {
        switch self {
        case .truncated:
            return "Muse Noise 数据不完整"
        case .handshake(let reason):
            return "Muse Noise 握手失败：\(reason)"
        case .crypto(let reason):
            return "Muse Noise 加解密失败：\(reason)"
        case .timeout(let path):
            return "Muse Noise 请求 \(path) 超时"
        case .reset(let code, let reason, let path):
            return reason.isEmpty
                ? "Muse Noise \(path) 重置（\(code)）"
                : "Muse Noise \(path) 重置（\(code)）：\(reason)"
        case .closed(let reason):
            let detail = reason?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return detail.isEmpty
                ? "Muse Noise 连接已关闭"
                : "Muse Noise 连接已关闭：\(detail)"
        case .cvm:
            return "Muse 机密实例需要网页端"
        }
    }
}

// MARK: - 自写 protobuf 编解码（Muse 网关用到的字段）

struct MusePBField {
    let field: Int
    let int: UInt64?
    let bytes: Data?
}

struct MusePBWriter {
    private(set) var data = Data()

    mutating func varint(_ value: UInt64) {
        var v = value
        while v > 0x7f {
            data.append(UInt8((v & 0x7f) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func tag(_ field: Int, _ wire: Int) {
        varint(UInt64((field << 3) | wire))
    }

    mutating func uint(_ field: Int, _ value: UInt64) {
        tag(field, 0)
        varint(value)
    }

    mutating func bool(_ field: Int, _ value: Bool) {
        uint(field, value ? 1 : 0)
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        tag(field, 2)
        varint(UInt64(value.count))
        data.append(contentsOf: value)
    }

    mutating func string(_ field: Int, _ value: String) {
        bytes(field, Data(value.utf8))
    }
}

enum MusePB {
    static func decode(_ data: Data) -> [MusePBField]? {
        let buffer = [UInt8](data)
        var position = 0
        var fields: [MusePBField] = []

        while position < buffer.count {
            guard let key = readVarint(buffer, &position) else { return nil }
            let field = Int(key >> 3)
            let wire = Int(key & 7)
            guard field > 0 else { return nil }

            switch wire {
            case 0:
                guard let value = readVarint(buffer, &position) else { return nil }
                fields.append(MusePBField(field: field, int: value, bytes: nil))
            case 2:
                guard let length = readVarint(buffer, &position),
                      length <= UInt64(buffer.count - position) else { return nil }
                let count = Int(length)
                let value = Data(buffer[position..<(position + count)])
                position += count
                fields.append(MusePBField(field: field, int: nil, bytes: value))
            case 1:
                guard position + 8 <= buffer.count else { return nil }
                position += 8
            case 5:
                guard position + 4 <= buffer.count else { return nil }
                position += 4
            default:
                return nil
            }
        }
        return fields
    }

    static func field(_ number: Int, in fields: [MusePBField]) -> MusePBField? {
        fields.first { $0.field == number }
    }

    private static func readVarint(_ buffer: [UInt8], _ position: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while position < buffer.count {
            let byte = buffer[position]
            position += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { return nil }
        }
        return nil
    }
}

// MARK: - Noise_XX_25519_AESGCM_SHA256（发起方）

/// 只实现 Muse 用到的 XX 握手：-> e / <- e, ee, s, es / -> s, se。
final class MuseNoiseInitiator {
    private var h: Data
    private var ck: Data
    private var cipherKey: Data?
    private var nonce: UInt64 = 0

    private let localStatic: Curve25519.KeyAgreement.PrivateKey
    private let ephemeral: Curve25519.KeyAgreement.PrivateKey
    private var remoteEphemeral: Curve25519.KeyAgreement.PublicKey?
    private var remoteStatic: Curve25519.KeyAgreement.PublicKey?
    private var complete = false

    init() {
        let name = "Noise_XX_25519_AESGCM_SHA256"
        var initial = Data(name.utf8)
        if initial.count <= 32 {
            initial.append(Data(count: 32 - initial.count))
        } else {
            initial = Data(SHA256.hash(data: initial))
        }
        // InitializeSymmetric 先把协议名补零成 h 和 ck，接着 Initialize 会
        // 无条件 MixHash(prologue)；Muse 没有 prologue，所以 h 再哈希一次空。
        ck = initial
        h = Data(SHA256.hash(data: initial))
        localStatic = Curve25519.KeyAgreement.PrivateKey()
        ephemeral = Curve25519.KeyAgreement.PrivateKey()
    }

    /// 第一条消息：只发临时公钥。
    func message1() throws -> Data {
        let publicKey = ephemeral.publicKey.rawRepresentation
        mixHash(publicKey)
        // 还没有密钥，空载荷原样写出，但仍按 Noise 的 EncryptAndHash 混入哈希。
        let payload = try encryptAndHash(Data())
        return publicKey + payload
    }

    /// 读第二条消息：e, ee, s, es，再解出载荷。
    func readMessage2(_ message: Data) throws -> Data {
        var cursor = 0
        let remotePublic = try take(32, from: message, cursor: &cursor)
        guard let ephemeralPublic = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: remotePublic) else {
            throw MuseNoiseError.handshake("对端临时公钥无效")
        }
        remoteEphemeral = ephemeralPublic
        mixHash(remotePublic)

        let ee = try sharedSecret(ephemeral, ephemeralPublic)
        mixKey(ee)

        let encryptedStatic = try take(48, from: message, cursor: &cursor)
        let staticPlain = try decryptAndHash(encryptedStatic)
        guard staticPlain.count == 32,
              let staticPublic = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: staticPlain) else {
            throw MuseNoiseError.handshake("对端静态公钥无效")
        }
        remoteStatic = staticPublic

        let es = try sharedSecret(ephemeral, staticPublic)
        mixKey(es)

        let payload = Data(message[cursor...])
        return try decryptAndHash(payload)
    }

    /// 第三条消息：s, se，再写出密文空载荷。
    func message3() throws -> Data {
        guard let remoteStatic, let remoteEphemeral else {
            throw MuseNoiseError.handshake("还没有读到对端公钥")
        }
        let staticCipher = try encryptAndHash(localStatic.publicKey.rawRepresentation)
        let se = try sharedSecret(localStatic, remoteEphemeral)
        mixKey(se)
        let payload = try encryptAndHash(Data())
        complete = true
        return staticCipher + payload
    }

    /// 握手完成后拆出双向传输密钥：发起方发送用第一把，接收用第二把。
    func transportKeys() throws -> (send: Data, recv: Data) {
        guard complete else { throw MuseNoiseError.handshake("尚未完成") }
        let keys = hkdf(Data(), count: 2)
        return (keys[0], keys[1])
    }

    private func mixHash(_ data: Data) {
        var input = h
        input.append(data)
        h = Data(SHA256.hash(data: input))
    }

    private func mixKey(_ inputKeyMaterial: Data) {
        let keys = hkdf(inputKeyMaterial, count: 2)
        ck = keys[0]
        cipherKey = keys[1]
        nonce = 0
    }

    private func hkdf(_ inputKeyMaterial: Data, count: Int) -> [Data] {
        let tempKey = Data(
            HMAC<SHA256>.authenticationCode(
                for: inputKeyMaterial,
                using: SymmetricKey(data: ck)
            )
        )
        var outputs: [Data] = []
        var previous = Data()
        for index in 1...count {
            var input = previous
            input.append(UInt8(index))
            let output = Data(
                HMAC<SHA256>.authenticationCode(
                    for: input,
                    using: SymmetricKey(data: tempKey)
                )
            )
            outputs.append(output)
            previous = output
        }
        return outputs
    }

    private func encryptAndHash(_ plaintext: Data) throws -> Data {
        let ciphertext = try encryptWithAd(plaintext)
        mixHash(ciphertext)
        return ciphertext
    }

    private func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let plaintext = try decryptWithAd(ciphertext)
        mixHash(ciphertext)
        return plaintext
    }

    private func encryptWithAd(_ plaintext: Data) throws -> Data {
        guard let cipherKey else { return plaintext }
        let nonceData = Self.nonceData(nonce)
        guard let aesNonce = try? AES.GCM.Nonce(data: nonceData) else {
            throw MuseNoiseError.crypto("nonce 无效")
        }
        let sealed = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: cipherKey),
            nonce: aesNonce,
            authenticating: h
        )
        nonce += 1
        return sealed.ciphertext + sealed.tag
    }

    private func decryptWithAd(_ ciphertext: Data) throws -> Data {
        guard let cipherKey else { return ciphertext }
        guard ciphertext.count >= 16 else { throw MuseNoiseError.truncated }
        let nonceData = Self.nonceData(nonce)
        let combined = nonceData + ciphertext
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(
                box,
                using: SymmetricKey(data: cipherKey),
                authenticating: h
            )
            nonce += 1
            return plaintext
        } catch {
            throw MuseNoiseError.crypto(error.localizedDescription)
        }
    }

    private static func nonceData(_ nonce: UInt64) -> Data {
        var bytes = Data(count: 12)
        // Noise 的 AESGCM 用 4 字节零 + 8 字节大端 n（ChaChaPoly 才是小端）。
        for index in 0..<8 {
            bytes[4 + index] = UInt8((nonce >> UInt64(8 * (7 - index))) & 0xff)
        }
        return bytes
    }

    private func sharedSecret(
        _ privateKey: Curve25519.KeyAgreement.PrivateKey,
        _ publicKey: Curve25519.KeyAgreement.PublicKey
    ) throws -> Data {
        do {
            let secret = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
            return secret.withUnsafeBytes { Data($0) }
        } catch {
            throw MuseNoiseError.handshake(error.localizedDescription)
        }
    }

    private func take(_ count: Int, from data: Data, cursor: inout Int) throws -> Data {
        guard cursor + count <= data.count else { throw MuseNoiseError.truncated }
        let start = data.startIndex + cursor
        let end = start + count
        cursor += count
        return Data(data[start..<end])
    }
}

/// 握手后的传输态：每个方向各自计数，密文只保留 ciphertext + 16 字节 tag。
struct MuseNoiseTransport {
    let sendKey: Data
    let recvKey: Data
    var sendNonce: UInt64 = 0
    var recvNonce: UInt64 = 0

    mutating func encrypt(_ plaintext: Data) throws -> Data {
        let nonceData = nonceData(sendNonce)
        guard let nonce = try? AES.GCM.Nonce(data: nonceData) else {
            throw MuseNoiseError.crypto("nonce 无效")
        }
        let sealed = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: sendKey),
            nonce: nonce
        )
        sendNonce += 1
        return sealed.ciphertext + sealed.tag
    }

    mutating func decrypt(_ ciphertext: Data) throws -> Data {
        guard ciphertext.count >= 16 else { throw MuseNoiseError.truncated }
        let combined = nonceData(recvNonce) + ciphertext
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(box, using: SymmetricKey(data: recvKey))
            recvNonce += 1
            return plaintext
        } catch {
            throw MuseNoiseError.crypto(error.localizedDescription)
        }
    }

    private func nonceData(_ nonce: UInt64) -> Data {
        var bytes = Data(count: 12)
        // AESGCM 的 nonce 是 4 字节零 + 8 字节大端 n。
        for index in 0..<8 {
            bytes[4 + index] = UInt8((nonce >> UInt64(8 * (7 - index))) & 0xff)
        }
        return bytes
    }
}
