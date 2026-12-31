import Foundation
import Security

/// The little bit of state the watch face widget shows: recording or not, and since when.
///
/// The app and the widget run in separate processes. They share this through a keychain
/// access group under the team prefix, which every provisioning profile already allows
/// (TEAMID.*), so no App Group has to be registered with Apple. Nothing private is in it.
struct SharedStatus: Codable, Equatable {
    var recording: Bool
    var since: Date?
    /// The app refreshes this every few minutes while it runs. An old value while
    /// "recording" means the app was closed or crashed, so the widget says to check.
    var heartbeat: Date

    static let paused = SharedStatus(recording: false, since: nil, heartbeat: .distantPast)
    /// The app writes a heartbeat every 5 minutes; after this long without one, don't trust "recording".
    static let staleAfter: TimeInterval = 12 * 60

    func isStale(now: Date = Date()) -> Bool {
        recording && now.timeIntervalSince(heartbeat) > Self.staleAfter
    }

    // MARK: keychain

    private static let service = "daybook.status"
    private static let account = "current"

    /// Team KDH8H294B2 + the shared group. Both targets list it in their entitlements.
    /// Unsigned simulator builds have no entitlement, so saves fail quietly there.
    private static let accessGroup: String? = "KDH8H294B2.com.abhikamboji.daybook.shared"

    private static func query() -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    static func load() -> SharedStatus {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let status = try? JSONDecoder().decode(SharedStatus.self, from: data) else { return .paused }
        return status
    }

    @discardableResult
    func save() -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let q = Self.query()
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let update = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = q
        attrs.forEach { add[$0.key] = $0.value }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
