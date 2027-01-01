import CommonCrypto
import CryptoKit
import Foundation
import Security

/// The key recordings are locked to before they leave the iPhone. The iPhone makes it
/// itself the first time the NAS is set up, so the NAS works without the PC.
///
/// The private half is kept in the keychain as a synchronizable item, so with iCloud
/// Keychain on it also reaches your other Apple devices and a new or restored iPhone
/// (end-to-end encrypted by Apple). With iCloud Keychain off it stays on this iPhone only.
/// It is never written to the NAS in the clear: the PC gets it once, through a file
/// locked with a one-time pairing code (see `pairingFile`).
enum RecordingKey {
    private static let service = "daybook.recordingkey"
    private static let account = "x25519"

    enum KeyError: LocalizedError {
        case keychain(OSStatus), readBack
        var errorDescription: String? {
            switch self {
            case .keychain(let s): return "the keychain said \(s)"
            case .readBack: return "the key didn't read back from the keychain"
            }
        }
    }

    /// The saved key, from this iPhone or synced through iCloud Keychain, if there is one.
    static func existing() -> Curve25519.KeyAgreement.PrivateKey? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: account,
                                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: d)
    }

    /// Whether the saved key is a synchronizable (iCloud Keychain) item.
    static func isSynchronizable() -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service, kSecAttrAccount as String: account,
                                kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    /// Returns the saved key, or makes one, saves it and reads it back. Nothing may be
    /// locked to a key until this returns, since audio locked to a lost key is gone.
    static func loadOrCreate() throws -> Curve25519.KeyAgreement.PrivateKey {
        if let k = existing() { return k }
        let key = Curve25519.KeyAgreement.PrivateKey()
        var add: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: service, kSecAttrAccount as String: account,
                                  kSecAttrLabel as String: "Daybook recording key",
                                  kSecValueData as String: key.rawRepresentation,
                                  // Readable after the first unlock, so overnight uploads can run.
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
                                  kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
        var status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess && status != errSecDuplicateItem {
            // No synced keychain here (it can happen on a simulator): keep it on this device.
            add[kSecAttrSynchronizable as String] = kCFBooleanFalse
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw KeyError.keychain(status) }
        guard let saved = existing() else { throw KeyError.readBack }
        return saved
    }

    // MARK: - pairing the PC (matches daybook/vault.py open_key_transfer)

    static let pairingFileName = "daybook-key-transfer.dbkx"
    static let pairingIterations = 600_000

    /// A one-time code: 20 characters from Crockford's base32 (100 bits), in groups of 4.
    static func newPairingCode() -> String {
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        var bytes = [UInt8](repeating: 0, count: 20)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let chars = bytes.map { alphabet[Int($0) % 32] }  // 256 is a multiple of 32: no bias
        return stride(from: 0, to: 20, by: 4).map { String(chars[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// The code as the key derivation sees it: capitals, no dashes or spaces.
    static func normalized(_ code: String) -> String {
        code.uppercased().filter { !"- ".contains($0) }
    }

    /// The private key locked with `code` (PBKDF2-SHA256, then AES-256-GCM), as the JSON
    /// file the PC's `daybook pair` reads from the NAS.
    static func pairingFile(key: Curve25519.KeyAgreement.PrivateKey, code: String,
                            iterations: Int = pairingIterations) throws -> Data {
        var salt = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt)
        let derived = try pbkdf2(normalized(code), salt: Data(salt), iterations: iterations)
        let box = try AES.GCM.seal(key.rawRepresentation, using: SymmetricKey(data: derived),
                                   authenticating: Data("daybook-key-transfer-v1".utf8))
        let json: [String: Any] = [
            "v": 1, "kdf": "pbkdf2-sha256", "iter": iterations,
            "salt": Data(salt).base64EncodedString(),
            "nonce": box.nonce.withUnsafeBytes { Data($0) }.base64EncodedString(),
            "ct": (box.ciphertext + box.tag).base64EncodedString(),
            "fp": NASUploader.fingerprint(of: key.publicKey.rawRepresentation),
        ]
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    static func pbkdf2(_ password: String, salt: Data, iterations: Int) throws -> Data {
        var out = [UInt8](repeating: 0, count: 32)
        let pw = Array(password.utf8)
        let status = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                 s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &out, out.count)
        }
        guard status == kCCSuccess else { throw KeyError.keychain(OSStatus(status)) }
        return Data(out)
    }
}
