import Foundation

/// One line of the battery-test log (JSON Lines). Holds no audio and no words:
/// only times, battery levels, settings and what happened to the recording.
public struct LogEvent: Codable, Equatable, Sendable {
    /// Detail of a `.sync` event for a copy to the iPhone started by hand off the charger.
    public static let sendOffChargerDetail = "send by hand off charger"

    public enum Kind: String, Codable, Sendable {
        case start            // recording started (user tapped Start)
        case pause            // user tapped Pause
        case battery          // periodic battery reading
        case chunk            // a chunk file was written
        case writeFailed      // encoding or writing a chunk failed
        case gap              // audio stopped arriving for a while
        case interruptionBegan
        case interruptionEnded
        case resumeAttempt    // detail says how; ok says whether it worked
        case phase            // app moved to active / inactive / background
        case settings         // settings changed (mode, engine, batch length)
        case routeChange
        case mediaReset
        case sync             // files sent to the iPhone
        case note
        case captureStopped   // the mic stopped without the user pausing (call, Siri, audio reset)
    }

    public var t: Date
    public var kind: Kind
    /// 0...1, or nil when the watch didn't report it.
    public var battery: Float?
    /// "charging", "full", "unplugged" or "unknown".
    public var power: String?
    public var lowPower: Bool?
    /// "all" or "speech".
    public var mode: String?
    /// "engine" or "recorder".
    public var engine: String?
    public var batchSeconds: Double?
    public var seconds: Double?
    public var bytes: Int?
    public var ok: Bool?
    public var detail: String?

    public init(t: Date = Date(), kind: Kind, battery: Float? = nil, power: String? = nil,
                lowPower: Bool? = nil, mode: String? = nil, engine: String? = nil,
                batchSeconds: Double? = nil, seconds: Double? = nil, bytes: Int? = nil,
                ok: Bool? = nil, detail: String? = nil) {
        self.t = t; self.kind = kind; self.battery = battery; self.power = power
        self.lowPower = lowPower; self.mode = mode; self.engine = engine
        self.batchSeconds = batchSeconds; self.seconds = seconds; self.bytes = bytes
        self.ok = ok; self.detail = detail
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func jsonLine() -> String {
        guard let data = try? LogEvent.encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads a JSON Lines log, skipping lines it can't read (a crash can cut the last one short).
    public static func parse(lines text: String) -> [LogEvent] {
        text.split(whereSeparator: \.isNewline).compactMap {
            try? decoder.decode(LogEvent.self, from: Data($0.utf8))
        }
    }
}

/// Notices when audio stops arriving: the gap between two buffers is longer
/// than the audio the first one held, plus some slack.
public struct GapDetector: Sendable {
    public var tolerance: TimeInterval
    private var expectedNext: Date?

    public init(tolerance: TimeInterval = 2) { self.tolerance = tolerance }

    /// Call for every buffer, with when it started and how long it is.
    /// Returns the length of the gap before it, if there was one.
    public mutating func observe(start: Date, duration: TimeInterval) -> TimeInterval? {
        defer { expectedNext = start.addingTimeInterval(duration) }
        guard let expected = expectedNext else { return nil }
        let gap = start.timeIntervalSince(expected)
        return gap > tolerance ? gap : nil
    }

    public mutating func reset() { expectedNext = nil }
}
