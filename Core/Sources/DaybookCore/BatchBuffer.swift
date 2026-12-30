import Foundation

/// One stretch of audio kept in memory: 16 kHz mono, 16-bit.
public struct AudioWindow: Equatable, Sendable {
    public var start: Date
    public var samples: [Int16]
    public var sampleRate: Double

    public init(start: Date, samples: [Int16], sampleRate: Double = 16_000) {
        self.start = start
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: TimeInterval { Double(samples.count) / sampleRate }
    public var end: Date { start.addingTimeInterval(duration) }
}

/// Holds audio in memory and hands it back in batches, so the watch encodes
/// and writes to storage every minute or two instead of constantly.
///
/// Every batch is one continuous stretch of audio, so it becomes one chunk
/// file with one start time. A batch ends when it reaches `batchSeconds`, when
/// the next window doesn't follow on in time (the speech gate skipped some
/// silence), or when `flush()` is called. A crash loses at most one batch.
public struct BatchBuffer: Sendable {
    public var batchSeconds: TimeInterval
    /// Windows closer together than this count as continuous.
    public var continuityTolerance: TimeInterval = 0.25
    public private(set) var pending: AudioWindow?

    public init(batchSeconds: TimeInterval) {
        self.batchSeconds = batchSeconds
    }

    public var pendingSeconds: TimeInterval { pending?.duration ?? 0 }

    /// Adds a window. Returns any batches that are complete.
    public mutating func append(_ window: AudioWindow) -> [AudioWindow] {
        var done: [AudioWindow] = []
        if var current = pending {
            let gap = window.start.timeIntervalSince(current.end)
            if abs(gap) > continuityTolerance || window.sampleRate != current.sampleRate {
                done.append(current)
                pending = window
            } else {
                current.samples.append(contentsOf: window.samples)
                pending = current
            }
        } else {
            pending = window
        }
        if let current = pending, current.duration >= batchSeconds {
            done.append(current)
            pending = nil
        }
        return done
    }

    /// Hands back whatever is held, if anything.
    public mutating func flush() -> AudioWindow? {
        defer { pending = nil }
        guard let p = pending, !p.samples.isEmpty else { return nil }
        return p
    }
}
