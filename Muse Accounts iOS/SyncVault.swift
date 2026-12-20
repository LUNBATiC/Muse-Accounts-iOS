import CommonCrypto
import CryptoKit
import Foundation
import Security

/// 端到端加密：云同步之前先把备注、消息预览和头像加密，服务器只能看到密文。
///
/// 只加密会泄露内容的字段，账号结构保持不变，所以以前的明文备份、以及别的设备上
/// 没开加密的版本都还能照常读取；没加密的字段解开时原样保留。
enum SyncVault {
    /// 字符串字段的开头，看到它就知道这段文字是密文。
    static let prefix = "enc:1:"
    /// 头像在 base64 里的开头，这样加密后的内容仍然是合法的 base64，旧代码也能解码。
    private static let dataMagic: [UInt8] = Array("MUSEV".utf8) + [1]
    /// 一次上传只派生一次密钥，口令被 PBKDF2 拉长，猜起来很贵。
    static let iterations = 120_000
    static let minimumPassphraseLength = 6

    /// 同一个盐在一台设备上只算一次，避免每个字段都跑一遍 PBKDF2。
    private static var keyCache: [String: SymmetricKey] = [:]
    private static let cacheLock = NSLock()

    enum VaultError: LocalizedError {
        case passphraseRequired
        case passphraseTooShort
        case wrongPassphrase
        case damaged
        case keychainFailed

        var errorDescription: String? {
            switch self {
            case .passphraseRequired:
                "云端备份已加密，请先在云同步设置里填写加密口令。"
            case .passphraseTooShort:
                "加密口令至少需要 \(SyncVault.minimumPassphraseLength) 个字符。"
            case .wrongPassphrase:
                "加密口令不正确，无法解开云端备份。"
            case .damaged:
                "云端备份里的加密内容已损坏，无法读取。"
            case .keychainFailed:
                "无法把加密口令存进钥匙串，请稍后再试。"
            }
        }
    }

    // MARK: - 口令

    private static let service = "com.organizationName.Muse-Accounts-iOS.sync.vault"
    private static let passphraseAccount = "passphrase"

    private static var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: passphraseAccount
        ]
    }

    static var hasPassphrase: Bool { storedPassphrase() != nil }

    static func storedPassphrase() -> String? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    static func setPassphrase(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumPassphraseLength else { throw VaultError.passphraseTooShort }
        clearPassphrase()
        var item = keychainQuery
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw VaultError.keychainFailed
        }
    }

    static func clearPassphrase() {
        SecItemDelete(keychainQuery as CFDictionary)
        cacheLock.lock()
        keyCache.removeAll()
        cacheLock.unlock()
    }

    // MARK: - 上传前加密

    /// 把要上传的 JSON 对象里的敏感字段换成密文；没设口令时原样返回。
    static func sealedPayloadObject(_ object: Any) throws -> Any {
        guard let passphrase = storedPassphrase(),
              var payload = object as? [String: Any],
              var accounts = payload["accounts"] as? [[String: Any]] else {
            return object
        }
        var salt = Data(count: 16)
        salt.withUnsafeMutableBytes { buffer in
            _ = SecRandomCopyBytes(kSecRandomDefault, 16, buffer.baseAddress!)
        }
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        remember(key, for: salt)

        for index in accounts.indices {
            for field in ["note", "latestMessagePreview"] {
                guard let text = accounts[index][field] as? String,
                      !text.isEmpty,
                      !text.hasPrefix(prefix) else { continue }
                let blob = try seal(Data(text.utf8), key: key, salt: salt)
                accounts[index][field] = prefix + blob.base64EncodedString()
            }
            if let base64 = accounts[index]["avatarData"] as? String,
               let raw = Data(base64Encoded: base64),
               !raw.starts(with: dataMagic) {
                let blob = try seal(raw, key: key, salt: salt)
                accounts[index]["avatarData"] = (Data(dataMagic) + blob).base64EncodedString()
            }
        }
        payload["accounts"] = accounts
        return payload
    }

    // MARK: - 下载后解开

    /// 解开云端对象里的密文字段；没有任何密文时原样返回。
    static func openedPayloadObject(_ object: Any) throws -> Any {
        guard var payload = object as? [String: Any],
              let accounts = payload["accounts"] as? [[String: Any]] else {
            return object
        }
        guard accounts.contains(where: holdsSealedField) else { return object }
        guard let passphrase = storedPassphrase() else { throw VaultError.passphraseRequired }

        var opened = accounts
        for index in opened.indices {
            if let text = opened[index]["note"] as? String, text.hasPrefix(prefix) {
                opened[index]["note"] = try openString(text, passphrase: passphrase)
            }
            if let text = opened[index]["latestMessagePreview"] as? String, text.hasPrefix(prefix) {
                opened[index]["latestMessagePreview"] = try openString(text, passphrase: passphrase)
            }
            if let base64 = opened[index]["avatarData"] as? String,
               let raw = Data(base64Encoded: base64),
               raw.starts(with: dataMagic) {
                let plain = try openBytes(Data(raw.dropFirst(dataMagic.count)), passphrase: passphrase)
                opened[index]["avatarData"] = plain.base64EncodedString()
            }
        }
        payload["accounts"] = opened
        return payload
    }

    /// 云端这份备份里有没有加密过的字段，供界面提示使用。
    static func hasSealedFields(in object: Any) -> Bool {
        guard let payload = object as? [String: Any],
              let accounts = payload["accounts"] as? [[String: Any]] else {
            return false
        }
        return accounts.contains(where: holdsSealedField)
    }

    /// 上传前要不要加密，取决于这台设备有没有设口令。
    static var isEncryptingUploads: Bool { hasPassphrase }

    private static func holdsSealedField(_ account: [String: Any]) -> Bool {
        if let text = account["note"] as? String, text.hasPrefix(prefix) { return true }
        if let text = account["latestMessagePreview"] as? String, text.hasPrefix(prefix) { return true }
        if let base64 = account["avatarData"] as? String,
           let raw = Data(base64Encoded: base64),
           raw.starts(with: dataMagic) { return true }
        return false
    }

    private static func openString(_ text: String, passphrase: String) throws -> String {
        guard let blob = Data(base64Encoded: String(text.dropFirst(prefix.count))) else {
            throw VaultError.damaged
        }
        let plain = try openBytes(blob, passphrase: passphrase)
        guard let value = String(data: plain, encoding: .utf8) else { throw VaultError.damaged }
        return value
    }

    // MARK: - 密文格式

    /// 盐(16) + 随机数(12) + 密文 + 校验标签(16)，全部用一次上传的同一个盐。
    private static func seal(_ plaintext: Data, key: SymmetricKey, salt: Data) throws -> Data {
        var nonceBytes = Data(count: 12)
        nonceBytes.withUnsafeMutableBytes { buffer in
            _ = SecRandomCopyBytes(kSecRandomDefault, 12, buffer.baseAddress!)
        }
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: try AES.GCM.Nonce(data: nonceBytes))
        return salt + nonceBytes + sealed.ciphertext + sealed.tag
    }

    private static func openBytes(_ blob: Data, passphrase: String) throws -> Data {
        guard blob.count > 16 + 12 + 16 else { throw VaultError.damaged }
        let salt = Data(blob.prefix(16))
        let rest = blob.dropFirst(16)
        let nonceBytes = Data(rest.prefix(12))
        let body = rest.dropFirst(12)
        let tag = Data(body.suffix(16))
        let ciphertext = Data(body.dropLast(16))
        let key = try key(for: salt, passphrase: passphrase)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonceBytes),
                ciphertext: ciphertext,
                tag: tag
            )
            return try AES.GCM.open(box, using: key)
        } catch {
            throw VaultError.wrongPassphrase
        }
    }

    private static func remember(_ key: SymmetricKey, for salt: Data) {
        cacheLock.lock()
        keyCache[salt.base64EncodedString()] = key
        cacheLock.unlock()
    }

    private static func key(for salt: Data, passphrase: String) throws -> SymmetricKey {
        let cacheKey = salt.base64EncodedString()
        cacheLock.lock()
        let cached = keyCache[cacheKey]
        cacheLock.unlock()
        if let cached { return cached }
        let derived = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        remember(derived, for: salt)
        return derived
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var key = Data(count: 32)
        let passwordBytes = Array(passphrase.utf8)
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
        guard status == kCCSuccess else { throw VaultError.damaged }
        return SymmetricKey(data: key)
    }
}
