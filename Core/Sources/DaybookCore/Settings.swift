import Foundation

/// What the watch records and how.
public struct RecorderSettings: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Saves everything.
        case all
        /// Keeps the mic open but saves only stretches with speech, plus padding.
        case speech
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

/// The three steps of the 3-hour battery test, an hour each.
public enum TestStep: String, CaseIterable, Codable, Sendable {
    case one = "1. All audio, Low Power on"
    case two = "2. Speech only, Low Power on"
    case three = "3. Speech only, Low Power off, Always On off"

    public var mode: RecorderSettings.Mode { self == .one ? .all : .speech }
    public var expectsLowPower: Bool { self != .three }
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
