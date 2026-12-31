import Foundation

/// What the watch records and how.
public struct RecorderSettings: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Saves everything.
        case all
        /// Keeps the mic open but saves only stretches with speech, plus padding.
        case speech
        /// Battery test only: mic on, nothing analysed or saved.
        case listen
        /// Battery test only: mic on and the speech check running, nothing saved.
        case gateOnly
    }

    public enum Engine: String, Codable, CaseIterable, Sendable {
        /// AVAudioEngine tap: our own speech gate, batching and encoding.
        case engine
        /// AVAudioRecorder: the system encoder, a new file every batch. No speech gate.
        case recorder
    }

    public var mode: Mode = .speech
    public var engine: Engine = .engine
    /// Seconds of audio held in memory before it is encoded and written.
    public var batchSeconds: Double = 90
    /// AAC bit rate for chunk files.
    public var bitRate: Int = 24_000
    /// Raw audio on the watch is deleted after this many days if it never reached the iPhone.
    public var keepDays: Int = 30

    public init() {}

    public static let batchChoices: [Double] = [30, 60, 90, 120]
}

/// Battery test steps. They match the WatchBench app's tests B to F, so the
/// numbers can be compared. (WatchBench's test A, idle with no mic, can't run
/// here: without the mic the app is suspended in the background and can't log.)
/// About 35 minutes each fits five steps into a 3-hour test.
public enum TestStep: String, CaseIterable, Codable, Sendable {
    case b = "B. Mic on, nothing saved"
    case c = "C. Mic + speech check, nothing saved"
    case d = "D. All audio saved (AAC 24 kbps)"
    case e = "E. Speech only saved"
    case f = "F. Speech only, Low Power on"

    public var mode: RecorderSettings.Mode {
        switch self {
        case .b: return .listen
        case .c: return .gateOnly
        case .d: return .all
        case .e, .f: return .speech
        }
    }

    /// Whether this step wants Low Power Mode on.
    public var expectsLowPower: Bool { self == .f }
}

/// Plans how to delete "the last N minutes": which chunk files go entirely.
public enum RecentDeletion {
    /// Files whose audio overlaps the last `minutes` before `now`.
    public static func files(_ names: [String], lastMinutes minutes: Double, now: Date,
                             durationOf: (String) -> TimeInterval?) -> [String] {
        let cutoff = now.addingTimeInterval(-minutes * 60)
        return names.filter { name in
            guard let parsed = ChunkName.parse(name) else { return false }
            let end = parsed.start.addingTimeInterval(durationOf(name) ?? 0)
            return end >= cutoff || parsed.start >= cutoff
        }
    }
}
