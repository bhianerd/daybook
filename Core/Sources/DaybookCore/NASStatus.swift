import Foundation

/// What the iPhone knows about its NAS connection, and the one line the main screen shows
/// for it. Kept apart from the network code so it can be tested: a saved password must
/// never look like "Not set up", and an upload attempt mustn't hide the sign-in result.
public struct NASStatus: Codable, Equatable, Sendable {
    public enum SignIn: Codable, Equatable, Sendable {
        case ok
        /// Couldn't sign in, with a plain reason.
        case failed(String)
    }

    public var hasAddress = false
    public var hasUser = false
    public var hasPassword = false
    /// The last sign-in check, and when. Nil until one has run for the current address.
    public var signIn: SignIn?
    public var checkedAt: Date?
    /// The iPhone's recording key is made and saved: uploads can run.
    public var keyReady = false
    /// Why the key couldn't be saved, if it couldn't.
    public var keyError: String?
    /// Whether the key is an iCloud Keychain item (it reaches a new iPhone only if
    /// iCloud Keychain is on, which the app can't check).
    public var keySynced = false

    public init() {}

    public var headline: String {
        if !hasAddress { return "Not set up: add the NAS address" }
        if !hasUser || !hasPassword { return "Add the NAS user name and password" }
        if let keyError { return "Can't save the recording key: \(keyError)" }
        switch signIn {
        case nil:
            return "Password saved. Checking the sign-in…"
        case .failed(let why):
            return "Can't sign in to the NAS: \(why)"
        case .ok:
            return keyReady ? "Connected: recordings go to the NAS while the iPhone charges"
                            : "Signed in. Setting up the recording key…"
        }
    }

    /// Whether the headline is a problem, for the warning color.
    public var isProblem: Bool {
        if keyError != nil { return true }
        if case .failed = signIn { return true }
        return false
    }

    /// Where the audio is, for the main screen.
    public static func audioLine(onIPhone: Int, sentToNAS: Int) -> String {
        let here = onIPhone == 1 ? "1 recording" : "\(onIPhone) recordings"
        let there = sentToNAS == 1 ? "1" : "\(sentToNAS)"
        return "\(here) on this iPhone waiting, \(there) sent to the NAS"
    }

    /// A plain reason for a failed sign-in check, from the HTTP status (nil for a network error).
    public static func reason(httpStatus: Int?, networkError: String? = nil) -> String {
        switch httpStatus {
        case 401?, 403?: return "the NAS didn't accept the user name or password"
        case 404?: return "the daybook folder isn't on the NAS at that address"
        case let code?: return "the NAS answered \(code)"
        case nil:
            return "the iPhone can't reach the NAS. Check that Tailscale is on, then try again"
                + (networkError.map { " (\($0))" } ?? "")
        }
    }
}
