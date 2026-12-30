import Foundation

/// A cheap "is anyone talking?" gate for the watch.
///
/// The mic stays open either way (third-party apps can't use the low-power
/// "Hey Siri" listening hardware), so the saving comes from not encoding and
/// writing silence. The gate looks at one loudness number (RMS) per window,
/// about every half second, not at every audio buffer.
///
/// - It tracks the room's noise floor and opens when a window is clearly
///   louder than that floor.
/// - It keeps a short pre-roll, so the first word before it opened is kept.
/// - It stays open for a hangover period after the last loud window, so
///   pauses between sentences don't chop a conversation into pieces.
public struct SpeechGate<Payload> {
    public struct Config: Equatable, Codable, Sendable {
        /// Seconds of audio each window covers.
        public var windowSeconds: Double = 0.5
        /// Windows kept from before the gate opened.
        public var preRollSeconds: Double = 2
        /// How long the gate stays open after the last loud window.
        public var hangoverSeconds: Double = 8
        /// A window counts as loud when its RMS is above floor * ratio...
        public var openRatio: Float = 3.0
        /// ...and above this absolute level (full scale is 1.0).
        public var minimumRMS: Float = 0.004
        /// How fast the noise floor follows quieter rooms (0...1, per window).
        public var floorFallRate: Float = 0.2
        /// How fast it follows louder rooms. Slow, so speech (with its pauses) never becomes "the floor".
        public var floorRiseRate: Float = 0.01
        /// Loud windows needed among the last three to open (filters single clicks and bumps).
        public var loudWindowsToOpen: Int = 2

        public init() {}

        var preRollWindows: Int { max(0, Int((preRollSeconds / windowSeconds).rounded())) }
        var hangoverWindows: Int { max(1, Int((hangoverSeconds / windowSeconds).rounded())) }
    }

    public let config: Config
    public private(set) var isOpen = false
    public private(set) var noiseFloor: Float
    private var preRoll: [Payload] = []
    private var recentLoud: [Bool] = []
    private var windowsSinceLoud = 0

    public init(config: Config = Config(), initialFloor: Float = 0.002) {
        self.config = config
        self.noiseFloor = initialFloor
    }

    /// Feed one window. Returns the windows to save now, in order: empty while
    /// quiet, the pre-roll plus this window when the gate opens, and just this
    /// window while it stays open.
    public mutating func feed(rms: Float, payload: Payload) -> [Payload] {
        let threshold = max(config.minimumRMS, noiseFloor * config.openRatio)
        let loud = rms >= threshold
        updateFloor(rms: rms)

        recentLoud.append(loud)
        if recentLoud.count > 3 { recentLoud.removeFirst() }

        if isOpen {
            if loud {
                windowsSinceLoud = 0
            } else {
                windowsSinceLoud += 1
                if windowsSinceLoud >= config.hangoverWindows {
                    isOpen = false
                    // This window is the last one of the hangover. Keep it, so
                    // the saved stretch ends with the full padding.
                    return [payload]
                }
            }
            return [payload]
        }

        let loudCount = recentLoud.filter { $0 }.count
        if loud && loudCount >= config.loudWindowsToOpen {
            isOpen = true
            windowsSinceLoud = 0
            let out = preRoll + [payload]
            preRoll.removeAll(keepingCapacity: true)
            return out
        }

        preRoll.append(payload)
        if preRoll.count > config.preRollWindows {
            preRoll.removeFirst(preRoll.count - config.preRollWindows)
        }
        return []
    }

    /// Drops the pre-roll and closes the gate (on pause or interruption).
    public mutating func reset() {
        isOpen = false
        preRoll.removeAll()
        recentLoud.removeAll()
        windowsSinceLoud = 0
    }

    private mutating func updateFloor(rms: Float) {
        // Falls fast (pauses in a conversation pull it back down), rises slowly,
        // so a steady fan or hum becomes "the room" within a minute or so.
        if rms < noiseFloor {
            noiseFloor += (rms - noiseFloor) * config.floorFallRate
        } else {
            noiseFloor += (rms - noiseFloor) * config.floorRiseRate
        }
        noiseFloor = max(noiseFloor, 0.0001)
    }
}

/// Root mean square of a run of samples (full scale 1.0).
public func rootMeanSquare<C: Collection>(_ samples: C) -> Float where C.Element == Float {
    guard !samples.isEmpty else { return 0 }
    var sum: Float = 0
    for s in samples { sum += s * s }
    return (sum / Float(samples.count)).squareRoot()
}

/// Root mean square of 16-bit samples, scaled to full scale 1.0.
public func rootMeanSquare(int16 samples: [Int16]) -> Float {
    guard !samples.isEmpty else { return 0 }
    var sum: Double = 0
    for s in samples { let v = Double(s) / 32768; sum += v * v }
    return Float((sum / Double(samples.count)).squareRoot())
}
