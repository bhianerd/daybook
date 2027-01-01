import Foundation

/// What the iPhone knows about its NAS connection, and the one line the main screen shows
/// for it. Kept apart from the network code so it can be tested: a saved password must
/// never look like "Not set up", and an upload attempt mustn't hide the sign-in result.
public struct NASStatus: Codable, Equatable, Sendable {
    public enum SignIn: Codable, Equatable, Sendable {
        /// Signed in; `keyOnNAS` says whether the PC's key file was there.
        case ok(keyOnNAS: Bool)
        /// Couldn't sign in, with a plain reason.
        case failed(String)
    }

    public var hasAddress = false
    public var hasUser = false
    public var hasPassword = false
    /// The last sign-in check, and when. Nil until one has run for the current address.
    public var signIn: SignIn?
    public var checkedAt: Date?
    /// A PC key fetched but not yet matched against the code the PC printed.
    public var codeWaiting = false
    /// The PC's key is confirmed for this address: uploads can run.
    public var keyConfirmed = false

    public init() {}

    public var headline: String {
        if !hasAddress { return "Not set up: add the NAS address" }
        if !hasUser || !hasPassword { return "Add the NAS user name and password" }
        if keyConfirmed { return "Ready: recordings go to the NAS while the iPhone charges" }
        if codeWaiting { return "Signed in. Check the PC's code, then tap The codes match" }
        switch signIn {
        case nil:
            return "Password saved. Checking the sign-in…"
        case .failed(let why):
            return "Can't sign in to the NAS: \(why)"
        case .ok(keyOnNAS: false):
            return "Signed in to the NAS. Waiting for your PC's key"
        case .ok(keyOnNAS: true):
            return "Signed in. Your PC's key is on the NAS: tap Connect to check its code"
        }
    }

    /// Whether the headline is a problem, for the warning color.
    public var isProblem: Bool {
        if case .failed = signIn, !keyConfirmed { return true }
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
