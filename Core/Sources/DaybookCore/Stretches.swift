import Foundation

/// Clips grouped into stretches of time for the iPhone's home screen: clips that follow
/// on within `gap` of each other play as one stretch ("10:42 to 11:05, 23 minutes").
public struct Stretch: Equatable, Sendable {
    public struct Clip: Equatable, Sendable {
        public var name: String
        public var start: Date
        public var seconds: TimeInterval
        public init(name: String, start: Date, seconds: TimeInterval) {
            self.name = name; self.start = start; self.seconds = seconds
        }
        public var end: Date { start.addingTimeInterval(seconds) }
    }

    public var clips: [Clip]
    public var start: Date { clips[0].start }
    public var end: Date { clips.map(\.end).max() ?? start }
    /// Audio actually saved (the gaps between clips are silence that wasn't kept).
    public var seconds: TimeInterval { clips.reduce(0) { $0 + $1.seconds } }
    public var id: String { clips[0].name }

    /// Groups clips (any order) into stretches, oldest first.
    public static func group(_ clips: [Clip], gap: TimeInterval = 120) -> [Stretch] {
        var out: [Stretch] = []
        for c in clips.sorted(by: { $0.start < $1.start }) {
            if var last = out.last, c.start.timeIntervalSince(last.end) <= gap {
                last.clips.append(c)
                out[out.count - 1] = last
            } else {
                out.append(Stretch(clips: [c]))
            }
        }
        return out
    }

    /// "23 minutes", "1 minute", "40 seconds".
    /// "8:00 AM to 8:23 AM", or just "8:00 AM" when it starts and ends in the same minute.
    public func timeRange(_ format: (Date) -> String) -> String {
        let a = format(start), b = format(end)
        return a == b ? a : "\(a) to \(b)"
    }

    public static func length(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds.rounded())) seconds" }
        let m = Int((seconds / 60).rounded())
        if m < 60 { return m == 1 ? "1 minute" : "\(m) minutes" }
        let h = m / 60, r = m % 60
        let hours = h == 1 ? "1 hour" : "\(h) hours"
        return r == 0 ? hours : "\(hours) \(r) min"
    }
}

/// The one status line at the top of the iPhone's home screen.
public enum HomeStatus {
    /// A warning when the recording key might not survive losing the iPhone. The app can
    /// see whether the key is an iCloud Keychain item and whether the PC took its copy,
    /// but not whether iCloud Keychain is on, so it says "only if" and lets you confirm.
    public static func keyWarning(keyReady: Bool, synced: Bool, pcPaired: Bool, acknowledged: Bool) -> String? {
        guard keyReady, !pcPaired else { return nil }
        if !synced {
            return "Your recording key is only on this iPhone. If you lose it, the recordings on your NAS can't be opened. Pair your PC to keep a second copy."
        }
        if acknowledged { return nil }
        return "Your recording key is backed up only if iCloud Keychain is on. If it's off and you lose this iPhone, the recordings on your NAS can't be opened. Check that it's on, or pair your PC for a second copy."
    }

    /// - Parameters:
    ///   - waitingSeconds: audio on the iPhone not yet on the NAS.
    public static func line(nas: NASStatus, waitingSeconds: TimeInterval, waitingClips: Int) -> (text: String, needsYou: Bool) {
        if !nas.hasAddress {
            return ("Recordings stay on this iPhone. Tap to set up your NAS.", true)
        }
        if nas.isProblem || nas.signIn == nil || !nas.keyReady || !nas.hasPassword || !nas.hasUser {
            return (nas.headline, nas.isProblem || !nas.hasPassword || !nas.hasUser)
        }
        if waitingClips == 0 { return ("All saved to your NAS", false) }
        return ("\(Stretch.length(waitingSeconds)) waiting to upload. They go to your NAS while the iPhone charges.", false)
    }
}
