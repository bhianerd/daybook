import CryptoKit
import Foundation
import Security

/// The key builds 13 to 15 locked recordings to before uploading them (".dbk2" files).
/// Since build 16 recordings go to the NAS as plain audio, so nothing new is locked. The
/// key stays in the keychain only until every locked file on the NAS has been turned into
/// a plain one (LockedConverter), then it's deleted. A new install never makes one.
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

    /// Makes a key the way builds 13 to 15 did. Only the update test uses it, to put
    /// locked recordings on the stand-in NAS.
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

    /// Deletes the key, once nothing on the NAS is locked to it any more.
    static func delete() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: service, kSecAttrAccount as String: account,
                       kSecAttrSynchronizable as String: kSecAttrSynchronizableAny] as CFDictionary)
    }
}
