import CommonCrypto
import CryptoKit
import Foundation

/// Password-protected backup file, so a copy of the account list can leave the phone
/// without its names, notes and cached messages sitting in plain text.
///
/// The envelope names its own parameters, so a file written today can still be read after
/// the format grows: PBKDF2-SHA256 stretches the password, AES-256-GCM seals the payload.
enum EncryptedBackup {
    static let magic = "MUSE_BACKUP"
    static let version = 1
    static let iterations = 120_000
    static let kdf = "pbkdf2-sha256"
    static let cipher = "aes-256-gcm"
    static let minimumPasswordLength = 4

    struct Envelope: Codable {
        let magic: String
        let version: Int
        let kdf: String
        let iterations: Int
        let cipher: String
        let salt: String
        let nonce: String
        let ciphertext: String
        let createdAt: String
        let profileCount: Int
    }

    enum BackupError: LocalizedError {
        case passwordTooShort
        case notEncrypted
        case wrongPassword
        case damaged
        case unsupported

        var errorDescription: String? {
            switch self {
            case .passwordTooShort:
                "密码至少需要 \(EncryptedBackup.minimumPasswordLength) 个字符。"
            case .notEncrypted:
                "这个文件不是加密备份。"
            case .wrongPassword:
                "密码不正确，或文件已损坏。"
            case .damaged:
                "备份文件已损坏，无法读取。"
            case .unsupported:
                "这个备份用了更高版本的格式，请更新 App 后再试。"
            }
        }
    }

    /// Seals the plain backup bytes into an envelope's JSON.
    static func encrypt(_ plaintext: Data, password: String, profileCount: Int) throws -> Data {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumPasswordLength else { throw BackupError.passwordTooShort }

        var salt = Data(count: 16)
        salt.withUnsafeMutableBytes { buffer in
            _ = SecRandomCopyBytes(kSecRandomDefault, 16, buffer.baseAddress!)
        }
        var nonceBytes = Data(count: 12)
        nonceBytes.withUnsafeMutableBytes { buffer in
            _ = SecRandomCopyBytes(kSecRandomDefault, 12, buffer.baseAddress!)
        }

        let key = try deriveKey(password: trimmed, salt: salt, iterations: iterations)
        let sealed = try AES.GCM.seal(
            plaintext,
            using: key,
            nonce: try AES.GCM.Nonce(data: nonceBytes)
        )

        let formatter = ISO8601DateFormatter()
        let envelope = Envelope(
            magic: magic,
            version: version,
            kdf: kdf,
            iterations: iterations,
            cipher: cipher,
            salt: salt.base64EncodedString(),
            nonce: nonceBytes.base64EncodedString(),
            ciphertext: sealed.ciphertext.base64EncodedString() + "." + sealed.tag.base64EncodedString(),
            createdAt: formatter.string(from: Date()),
            profileCount: profileCount
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    /// True when the bytes are one of this app's encrypted envelopes.
    static func isEncrypted(_ data: Data) -> Bool {
        envelope(in: data) != nil
    }

    /// The envelope inside the bytes, when they hold one.
    static func envelope(in data: Data) -> Envelope? {
        guard let decoded = try? JSONDecoder().decode(Envelope.self, from: data),
              decoded.magic == magic else {
            return nil
        }
        return decoded
    }

    /// How many accounts the file claims to hold, for the password prompt.
    static func profileCount(in data: Data) -> Int? {
        envelope(in: data)?.profileCount
    }

    /// Opens the envelope back into the plain backup bytes.
    static func decrypt(_ data: Data, password: String) throws -> Data {
        guard let envelope = envelope(in: data) else { throw BackupError.notEncrypted }
        guard envelope.version == version else { throw BackupError.unsupported }
        guard envelope.cipher == cipher, envelope.kdf == kdf else { throw BackupError.unsupported }
        guard (10_000...1_000_000).contains(envelope.iterations) else { throw BackupError.damaged }
        guard let salt = Data(base64Encoded: envelope.salt),
              let nonceBytes = Data(base64Encoded: envelope.nonce),
              nonceBytes.count == 12 else {
            throw BackupError.damaged
        }
        let parts = envelope.ciphertext.split(separator: ".", maxSplits: 1)
        guard parts.count == 2,
              let ciphertext = Data(base64Encoded: String(parts[0])),
              let tag = Data(base64Encoded: String(parts[1])) else {
            throw BackupError.damaged
        }

        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumPasswordLength else { throw BackupError.passwordTooShort }
        let key = try deriveKey(password: trimmed, salt: salt, iterations: envelope.iterations)
        let box = try AES.GCM.SealedBox(
            nonce: try AES.GCM.Nonce(data: nonceBytes),
            ciphertext: ciphertext,
            tag: tag
        )
        do {
            return try AES.GCM.open(box, using: key)
        } catch {
            throw BackupError.wrongPassword
        }
    }

    /// A 32-byte key from the password; PBKDF2 keeps a short password expensive to guess.
    private static func deriveKey(password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var key = Data(count: 32)
        let passwordBytes = Array(password.utf8)
        let status = key.withUnsafeMutableBytes { keyBuffer -> Int32 in
            salt.withUnsafeBytes { saltBuffer -> Int32 in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.map { Int8(bitPattern: $0) },
                    passwordBytes.count,
                    saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    keyBuffer.bindMemory(to: UInt8.self).baseAddress,
                    32
                )
            }
        }
        guard status == kCCSuccess else { throw BackupError.damaged }
        return SymmetricKey(data: key)
    }
}
