import Foundation

/// Turns a battery-test log into drain per hour for each test step, plus gaps
/// and interruptions. Only time spent recording and off the charger counts.
public struct BatteryReport: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public var name: String
        public var hours: Double
        /// Battery percentage points used.
        public var used: Double
        public var lowPowerSeen: Set<Bool>
        public var perHour: Double? { hours >= 0.05 ? used / hours : nil }
    }

    public var steps: [Step] = []
    public var recordingHours: Double = 0
    public var savedAudioHours: Double = 0
    public var chunks = 0
    public var writeFailures = 0
    public var gaps = 0
    public var gapSeconds: Double = 0
    public var interruptions = 0
    public var resumesOK = 0
    public var resumesFailed = 0
    public var firstBattery: Float?
    public var lastBattery: Float?

    public init() {}

    public init(events: [LogEvent]) {
        self.init()
        var recording = false
        var step = "unlabelled"
        var mode = "all"
        var lastStart: Date?
        var stepOrder: [String] = []
        var totals: [String: Step] = [:]
        // The current run of readings for one step: (time, level, lowPower)
        var run: [(Date, Float, Bool?)] = []
        var runStep = ""
        var recHours = 0.0

        func closeRun() {
            defer { run.removeAll() }
            guard run.count >= 2, let first = run.first, let last = run.last else { return }
            let hours = last.0.timeIntervalSince(first.0) / 3600
            let used = Double(first.1 - last.1) * 100
            var s = totals[runStep] ?? Step(name: runStep, hours: 0, used: 0, lowPowerSeen: [])
            s.hours += hours
            s.used += used
            for r in run { if let lp = r.2 { s.lowPowerSeen.insert(lp) } }
            if totals[runStep] == nil { stepOrder.append(runStep) }
            totals[runStep] = s
        }

        /// The mic stopped (pause or interruption): end the recording stretch and battery run.
        func stopCapture(at t: Date) {
            closeRun()
            if recording, let s = lastStart { recHours += t.timeIntervalSince(s) / 3600 }
            recording = false
            lastStart = nil
        }

        func label() -> String { step == "unlabelled" ? "\(mode == "speech" ? "Speech only" : "All audio")" : step }

        for e in events.sorted(by: { $0.t < $1.t }) {
            if let b = e.battery {
                if firstBattery == nil { firstBattery = b }
                lastBattery = b
            }
            if let m = e.mode { mode = m }
            switch e.kind {
            case .start:
                closeRun()
                recording = true
                lastStart = e.t
            case .pause:
                stopCapture(at: e.t)
            case .settings:
                if let d = e.detail, d.hasPrefix("step=") { step = String(d.dropFirst(5)) }
            case .chunk:
                chunks += 1
                savedAudioHours += (e.seconds ?? 0) / 3600
            case .writeFailed:
                writeFailures += 1
            case .gap:
                gaps += 1
                gapSeconds += e.seconds ?? 0
            case .interruptionBegan:
                interruptions += 1
                // The app stops the mic for a call or Siri. Builds before 0.2.0 logged no
                // captureStopped, so this and the cases below also mark the stop.
                stopCapture(at: e.t)
            case .captureStopped, .mediaReset:
                stopCapture(at: e.t)
            case .note where e.detail == "engine configuration changed":
                stopCapture(at: e.t)
            case .resumeAttempt:
                if e.ok == true { resumesOK += 1 } else { resumesFailed += 1 }
                let rotation = e.detail?.hasPrefix("recorder new file") == true
                if e.ok == true, !recording, !rotation {
                    // The mic came back: a new stretch of recording starts here.
                    closeRun()
                    recording = true
                    lastStart = e.t
                } else if e.ok != true, rotation {
                    stopCapture(at: e.t)
                }
            default:
                break
            }
            guard let b = e.battery else { continue }
            let charging = e.power == "charging" || e.power == "full"
            let name = label()
            if !recording || charging {
                closeRun()
                continue
            }
            if name != runStep { closeRun(); runStep = name }
            run.append((e.t, b, e.lowPower))
        }
        closeRun()
        if recording, let s = lastStart, let end = events.map(\.t).max() {
            recHours += end.timeIntervalSince(s) / 3600
        }
        recordingHours = recHours
        steps = stepOrder.compactMap { totals[$0] }
    }

    /// A short plain-text summary for the watch and iPhone screens.
    public var summary: String {
        var lines: [String] = []
        for s in steps {
            let lp = s.lowPowerSeen == [true] ? ", Low Power on" : s.lowPowerSeen == [false] ? ", Low Power off" : ""
            if let p = s.perHour {
                lines.append("\(s.name)\(lp): \(String(format: "%.1f", p))% an hour over \(String(format: "%.1f", s.hours)) h")
            } else {
                lines.append("\(s.name)\(lp): not enough time yet")
            }
        }
        lines.append(String(format: "Recorded %.1f h, saved %.1f h of audio in %d chunks", recordingHours, savedAudioHours, chunks))
        lines.append(String(format: "Gaps: %d (%.0f s). Interruptions: %d. Auto-resume worked %d, failed %d", gaps, gapSeconds, interruptions, resumesOK, resumesFailed))
        if writeFailures > 0 { lines.append("Write failures: \(writeFailures)") }
        return lines.joined(separator: "\n")
    }
}
