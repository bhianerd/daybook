import XCTest
@testable import DaybookCore

final class SpeechGateTests: XCTestCase {
    func config() -> SpeechGate<Int>.Config {
        var c = SpeechGate<Int>.Config()
        c.windowSeconds = 0.5
        c.preRollSeconds = 1      // 2 windows
        c.hangoverSeconds = 1.5   // 3 windows
        return c
    }

    func testSilenceSavesNothing() {
        var gate = SpeechGate<Int>(config: config())
        var kept: [Int] = []
        for i in 0..<100 { kept += gate.feed(rms: 0.001, payload: i) }
        XCTAssertTrue(kept.isEmpty)
        XCTAssertFalse(gate.isOpen)
    }

    func testSpeechOpensWithPreRollAndClosesAfterHangover() {
        var gate = SpeechGate<Int>(config: config())
        var kept: [Int] = []
        // 0..<10 quiet, 10..<16 speech, 16..<30 quiet
        for i in 0..<30 {
            let rms: Float = (10..<16).contains(i) ? 0.1 : 0.001
            kept += gate.feed(rms: rms, payload: i)
        }
        // Opens on the second loud window (11), with the 2 pre-roll windows before
        // it (9 and 10), stays open through 15, then 3 hangover windows (16, 17, 18).
        XCTAssertEqual(kept, Array(9...18))
        XCTAssertFalse(gate.isOpen)
    }

    func testSingleClickDoesNotOpen() {
        var gate = SpeechGate<Int>(config: config())
        var kept: [Int] = []
        for i in 0..<20 { kept += gate.feed(rms: i == 5 ? 0.2 : 0.001, payload: i) }
        XCTAssertTrue(kept.isEmpty)
    }

    func testFloorAdaptsToSteadyNoise() {
        var gate = SpeechGate<Int>(config: config())
        // A steady fan at 0.01: after the floor learns it, it stops counting as speech.
        var keptLate: [Int] = []
        for i in 0..<600 {
            let out = gate.feed(rms: 0.01, payload: i)
            if i > 500 { keptLate += out }
        }
        XCTAssertTrue(keptLate.isEmpty, "steady noise should stop opening the gate")
        // Speech well above the fan still opens it.
        var kept: [Int] = []
        for i in 600..<604 { kept += gate.feed(rms: 0.2, payload: i) }
        XCTAssertFalse(kept.isEmpty)
    }

    func testRMS() {
        XCTAssertEqual(rootMeanSquare([Float]()), 0)
        XCTAssertEqual(rootMeanSquare([0.5, -0.5, 0.5, -0.5] as [Float]), 0.5, accuracy: 1e-6)
        XCTAssertEqual(rootMeanSquare(int16: [16384, -16384]), 0.5, accuracy: 1e-4)
    }
}

final class BatchBufferTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func window(at seconds: Double, length: Double = 0.5) -> AudioWindow {
        AudioWindow(start: t0.addingTimeInterval(seconds), samples: Array(repeating: 1, count: Int(length * 16_000)))
    }

    func testBatchesAtLength() {
        var buf = BatchBuffer(batchSeconds: 2)
        var out: [AudioWindow] = []
        for i in 0..<9 { out += buf.append(window(at: Double(i) * 0.5)) }
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].start, t0)
        XCTAssertEqual(out[0].duration, 2, accuracy: 1e-9)
        XCTAssertEqual(out[1].start, t0.addingTimeInterval(2))
        XCTAssertEqual(buf.pendingSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(buf.flush()?.start, t0.addingTimeInterval(4))
        XCTAssertNil(buf.flush())
    }

    func testTimeJumpStartsNewBatch() {
        var buf = BatchBuffer(batchSeconds: 60)
        var out: [AudioWindow] = []
        out += buf.append(window(at: 0))
        out += buf.append(window(at: 0.5))
        out += buf.append(window(at: 30)) // the gate skipped silence
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].duration, 1, accuracy: 1e-9)
        XCTAssertEqual(buf.pending?.start, t0.addingTimeInterval(30))
    }
}

final class ChunkNameTests: XCTestCase {
    func testRoundTrip() {
        let d = Date(timeIntervalSince1970: 1_798_675_200) // 2026-12-31T00:00:00Z
        let name = ChunkName.make(start: d, index: 7)
        XCTAssertEqual(name, "daybook-20261231T000000Z-0007.m4a")
        let parsed = ChunkName.parse(name)
        XCTAssertEqual(parsed?.start, d)
        XCTAssertEqual(parsed?.index, 7)
        XCTAssertNil(ChunkName.parse("notes.txt"))
    }

    func testRecentDeletion() {
        let now = Date(timeIntervalSince1970: 1_798_675_200)
        let names = [-30.0, -11, -9, -1].enumerated().map {
            ChunkName.make(start: now.addingTimeInterval($0.element * 60), index: $0.offset)
        }
        // Each file holds 90 s of audio.
        let picked = RecentDeletion.files(names, lastMinutes: 10, now: now) { _ in 90 }
        XCTAssertEqual(picked, Array(names[1...]), "a file that ends inside the window goes too")
    }
}

final class LogAndReportTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    func testJSONLinesRoundTripAndTruncatedLine() {
        let e = LogEvent(t: t0, kind: .battery, battery: 0.9, power: "unplugged", lowPower: true)
        let text = e.jsonLine() + "\n" + "{\"t\":\"2027"
        XCTAssertEqual(LogEvent.parse(lines: text), [e])
    }

    func testGapDetector() {
        var g = GapDetector(tolerance: 2)
        XCTAssertNil(g.observe(start: t0, duration: 0.5))
        XCTAssertNil(g.observe(start: t0.addingTimeInterval(0.5), duration: 0.5))
        XCTAssertEqual(g.observe(start: t0.addingTimeInterval(11), duration: 0.5) ?? 0, 10, accuracy: 1e-9)
    }

    func testDrainPerStep() {
        var events: [LogEvent] = [
            LogEvent(t: at(0), kind: .settings, mode: "all", detail: "step=\(TestStep.d.rawValue)"),
            LogEvent(t: at(0), kind: .start, battery: 1.0, power: "unplugged", lowPower: true, mode: "all"),
        ]
        for m in stride(from: 5.0, through: 60, by: 5) {
            events.append(LogEvent(t: at(m), kind: .battery, battery: Float(1.0 - 0.10 * m / 60), power: "unplugged", lowPower: true))
        }
        events.append(LogEvent(t: at(60), kind: .settings, mode: "speech", detail: "step=\(TestStep.e.rawValue)"))
        for m in stride(from: 60.0, through: 120, by: 5) {
            events.append(LogEvent(t: at(m), kind: .battery, battery: Float(0.9 - 0.05 * (m - 60) / 60), power: "unplugged", lowPower: true))
        }
        events += [
            LogEvent(t: at(70), kind: .chunk, seconds: 90),
            LogEvent(t: at(80), kind: .gap, seconds: 12),
            LogEvent(t: at(90), kind: .interruptionBegan),
            LogEvent(t: at(91), kind: .resumeAttempt, ok: false),
            // On the charger: doesn't count.
            LogEvent(t: at(125), kind: .battery, battery: 0.95, power: "charging", lowPower: true),
            LogEvent(t: at(130), kind: .pause),
        ]
        let r = BatteryReport(events: events)
        XCTAssertEqual(r.steps.map(\.name), [TestStep.d.rawValue, TestStep.e.rawValue])
        XCTAssertEqual(r.steps[0].perHour ?? 0, 10, accuracy: 0.2)
        XCTAssertEqual(r.steps[1].perHour ?? 0, 5, accuracy: 0.2)
        XCTAssertEqual(r.steps[0].lowPowerSeen, [true])
        XCTAssertEqual(r.chunks, 1)
        XCTAssertEqual(r.gaps, 1)
        XCTAssertEqual(r.interruptions, 1)
        XCTAssertEqual(r.resumesFailed, 1)
        XCTAssertEqual(r.recordingHours, 90.0 / 60, accuracy: 1e-6)  // the mic stopped at the interruption
        XCTAssertTrue(r.summary.contains("about 10% an hour"), r.summary)
        XCTAssertEqual(TestStep.allCases.map(\.mode), [.listen, .gateOnly, .all, .speech, .speech])
    }

    func testStoppedMicDoesNotCountAsRecording() {
        var events: [LogEvent] = [LogEvent(t: at(0), kind: .start, battery: 1.0, power: "unplugged", lowPower: false, mode: "all")]
        // 1% every 5 minutes while the mic runs; readings keep coming while it's stopped.
        var level: Float = 1.0
        for m in stride(from: 5.0, through: 60, by: 5) {
            let micOn = m <= 10 || m >= 30
            if micOn { level -= 0.01 }
            events.append(LogEvent(t: at(m), kind: .battery, battery: level, power: "unplugged", lowPower: false))
        }
        events += [
            LogEvent(t: at(10), kind: .captureStopped, detail: "a call or Siri"),
            // A recorder file rotation while stopped changes nothing.
            LogEvent(t: at(20), kind: .resumeAttempt, ok: false, detail: "auto after interruption: busy"),
            LogEvent(t: at(30), kind: .resumeAttempt, ok: true, detail: "auto on open"),
            LogEvent(t: at(45), kind: .resumeAttempt, ok: true, detail: "recorder new file"),
            LogEvent(t: at(60), kind: .pause),
        ]
        let r = BatteryReport(events: events)
        XCTAssertEqual(r.recordingHours, 40.0 / 60, accuracy: 1e-6)
        XCTAssertEqual(r.resumesOK, 2)
        XCTAssertEqual(r.resumesFailed, 1)
        // Two runs (0-10 and 30-60 minutes) at 12% an hour; the stopped stretch isn't counted.
        XCTAssertEqual(r.steps.first?.perHour ?? 0, 12, accuracy: 0.5)
    }

    func testFailedRestartAfterSettingsChangeStopsTheClock() {
        // What the watch logs when a settings change restarts capture and the restart fails.
        let events = [
            LogEvent(t: at(0), kind: .start, battery: 1.0, power: "unplugged", lowPower: false, mode: "speech"),
            LogEvent(t: at(5), kind: .battery, battery: 0.99, power: "unplugged", lowPower: false),
            LogEvent(t: at(10), kind: .settings, mode: "all", detail: nil),
            LogEvent(t: at(10), kind: .captureStopped, detail: "restart after settings change failed: busy"),
            LogEvent(t: at(30), kind: .battery, battery: 0.98, power: "unplugged", lowPower: false),
            LogEvent(t: at(60), kind: .battery, battery: 0.97, power: "unplugged", lowPower: false),
        ]
        let r = BatteryReport(events: events)
        XCTAssertEqual(r.recordingHours, 10.0 / 60, accuracy: 1e-6)
        // Readings after the failed restart aren't counted as recording drain.
        XCTAssertEqual(r.steps.reduce(0) { $0 + $1.hours }, 5.0 / 60, accuracy: 1e-6)
    }
}

final class RecordingHoursTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }()

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    func testDaytimeWindow() {
        let h = RecordingHours(startHour: 8, endHour: 23)
        XCTAssertFalse(h.contains(at(5, 7, 59), calendar: cal))
        XCTAssertTrue(h.contains(at(5, 8), calendar: cal))
        XCTAssertTrue(h.contains(at(5, 22, 59), calendar: cal))
        XCTAssertFalse(h.contains(at(5, 23), calendar: cal))
    }

    func testWindowPastMidnight() {
        let h = RecordingHours(startHour: 20, endHour: 2)
        XCTAssertTrue(h.contains(at(5, 23), calendar: cal))
        XCTAssertTrue(h.contains(at(6, 1), calendar: cal))
        XCTAssertFalse(h.contains(at(6, 2), calendar: cal))
        XCTAssertEqual(h.windowDay(for: at(6, 1), calendar: cal), cal.startOfDay(for: at(5, 12)))
    }

    func testHoursAreOffByDefault() {
        XCTAssertFalse(RecordingHours().enabled)
    }

    func testOpeningStartsOffTheChargerAtAnyHour() {
        let none = RecordingHours()
        XCTAssertTrue(AutoRecording.shouldStartOnOpen(hours: none, now: at(5, 3), onCharger: false, offByUser: false, calendar: cal))
        XCTAssertFalse(AutoRecording.shouldStartOnOpen(hours: none, now: at(5, 3), onCharger: true, offByUser: false, calendar: cal))
        // With hours on, only inside them.
        let h = RecordingHours(startHour: 8, endHour: 23)
        XCTAssertTrue(AutoRecording.shouldStartOnOpen(hours: h, now: at(5, 9), onCharger: false, offByUser: false, calendar: cal))
        XCTAssertFalse(AutoRecording.shouldStartOnOpen(hours: h, now: at(5, 6), onCharger: false, offByUser: false, calendar: cal))
    }

    func testTurnedOffByHandStaysOff() {
        let none = RecordingHours()
        XCTAssertFalse(AutoRecording.shouldStartOnOpen(hours: none, now: at(5, 9), onCharger: false, offByUser: true, calendar: cal))
        XCTAssertFalse(AutoRecording.shouldStartOnOpen(hours: none, now: at(9, 9), onCharger: false, offByUser: true, calendar: cal))
    }

    func testOffChargerReminderOncePerUnplugAndNeverWhenTurnedOff() {
        let none = RecordingHours()
        func remind(_ charger: Bool, rec: Bool = false, off: Bool = false, done: Bool = false) -> Bool {
            AutoRecording.shouldRemindOffCharger(hours: none, now: at(5, 9), onCharger: charger, recording: rec,
                                                 offByUser: off, remindedSinceCharger: done, calendar: cal)
        }
        XCTAssertTrue(remind(false))
        XCTAssertFalse(remind(true))
        XCTAssertFalse(remind(false, rec: true))
        XCTAssertFalse(remind(false, off: true))
        XCTAssertFalse(remind(false, done: true))
        let h = RecordingHours(startHour: 8, endHour: 23)
        XCTAssertFalse(AutoRecording.shouldRemindOffCharger(hours: h, now: at(5, 3), onCharger: false, recording: false,
                                                            offByUser: false, remindedSinceCharger: false, calendar: cal))
    }

    func testStopsOnlyOnAChange() {
        let h = RecordingHours(startHour: 8, endHour: 23)
        XCTAssertEqual(AutoRecording.shouldStop(hours: h, wasInside: true, isInside: false, wasOnCharger: false, isOnCharger: false, runningTest: false), .endOfHours)
        // Started by hand outside the hours: keeps going.
        XCTAssertNil(AutoRecording.shouldStop(hours: h, wasInside: false, isInside: false, wasOnCharger: false, isOnCharger: false, runningTest: false))
        XCTAssertEqual(AutoRecording.shouldStop(hours: h, wasInside: true, isInside: true, wasOnCharger: false, isOnCharger: true, runningTest: false), .charger)
        XCTAssertNil(AutoRecording.shouldStop(hours: h, wasInside: true, isInside: true, wasOnCharger: true, isOnCharger: true, runningTest: false))
        // A battery test the wearer started isn't cut off by the end of the hours.
        XCTAssertNil(AutoRecording.shouldStop(hours: h, wasInside: true, isInside: false, wasOnCharger: false, isOnCharger: false, runningTest: true))
    }

    func testHourLabels() {
        XCTAssertEqual(AutoRecording.label(hour: 0), "12 AM")
        XCTAssertEqual(AutoRecording.label(hour: 8), "8 AM")
        XCTAssertEqual(AutoRecording.label(hour: 12), "12 PM")
        XCTAssertEqual(AutoRecording.label(hour: 23), "11 PM")
    }
}

final class BatteryReportResolutionTests: XCTestCase {
    /// A watch that reports its battery in 5-point steps: a short step that crossed no
    /// step change mustn't read as 0% an hour, and older runs before the latest one-tap
    /// test are left out.
    func testCoarseBatteryStepsAndLatestTestOnly() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
        var ev: [LogEvent] = [
            // An old manual run of B that must not be counted.
            LogEvent(t: at(-300), kind: .settings, detail: "step=B"),
            LogEvent(t: at(-300), kind: .start, battery: 1.0, power: "unplugged"),
            LogEvent(t: at(-200), kind: .battery, battery: 0.90, power: "unplugged"),
            LogEvent(t: at(-199), kind: .pause, battery: 0.90, power: "unplugged"),
            LogEvent(t: at(0), kind: .note, detail: "auto test started: 2 steps of 2100 s"),
            LogEvent(t: at(0), kind: .settings, detail: "step=B"),
            LogEvent(t: at(0), kind: .start, battery: 0.80, power: "unplugged"),
        ]
        for m in stride(from: 5.0, through: 35, by: 5) {
            ev.append(LogEvent(t: at(m), kind: .battery, battery: 0.80, power: "unplugged"))
        }
        ev.append(LogEvent(t: at(35), kind: .settings, detail: "step=D"))
        for (i, m) in stride(from: 35.0, through: 95, by: 5).enumerated() {
            ev.append(LogEvent(t: at(m), kind: .battery, battery: i < 6 ? 0.80 : 0.75, power: "unplugged"))
        }
        let r = BatteryReport(events: ev)
        XCTAssertTrue(r.latestTestOnly)
        XCTAssertEqual(r.resolution, 5)
        XCTAssertEqual(r.steps.map(\.name), ["B", "D"])
        XCTAssertTrue(r.summary.contains("B: under the watch's 5% step"), r.summary)
        XCTAssertTrue(r.summary.contains("All steps: about"), r.summary)
        XCTAssertFalse(r.summary.contains("0.0% an hour"), r.summary)
    }
}

final class BatteryReportManualSendTests: XCTestCase {
    func testCountsCopiesByHandOffTheCharger() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let ev = [
            LogEvent(t: t0, kind: .start, battery: 1.0, power: "unplugged"),
            LogEvent(t: t0.addingTimeInterval(60), kind: .sync, detail: LogEvent.sendOffChargerDetail),
            LogEvent(t: t0.addingTimeInterval(120), kind: .sync, detail: "send by hand"),
        ]
        let r = BatteryReport(events: ev)
        XCTAssertEqual(r.sendsOffCharger, 1)
        XCTAssertTrue(r.summary.contains("Sent to iPhone by hand off the charger 1 time"), r.summary)
    }
}

final class NASStatusTests: XCTestCase {
    func testSavedPasswordNeverReadsNotSetUp() {
        var s = NASStatus()
        XCTAssertEqual(s.headline, "Not set up: add the NAS address")
        s.hasAddress = true; s.hasUser = true
        XCTAssertEqual(s.headline, "Add the NAS user name and password")
        s.hasPassword = true
        XCTAssertEqual(s.headline, "Password saved. Checking the sign-in…")
        s.signIn = .ok
        XCTAssertEqual(s.headline, "Connected: recordings go to the NAS while the iPhone charges")
        XCTAssertFalse(s.isProblem)
        // Nothing about the PC: the NAS works on its own.
        XCTAssertFalse(s.headline.contains("PC"))
    }

    func testFailedSignInSaysWhy() {
        var s = NASStatus()
        s.hasAddress = true; s.hasUser = true; s.hasPassword = true
        s.signIn = .failed(NASStatus.reason(httpStatus: 401))
        XCTAssertEqual(s.headline, "Can't sign in to the NAS: the NAS didn't accept the user name or password")
        XCTAssertTrue(s.isProblem)
        XCTAssertTrue(NASStatus.reason(httpStatus: nil).contains("Tailscale"))
        XCTAssertTrue(NASStatus.reason(httpStatus: 404).contains("folder"))
    }

    func testAudioLine() {
        XCTAssertEqual(NASStatus.audioLine(onIPhone: 1, sentToNAS: 0), "1 recording on this iPhone waiting, 0 sent to the NAS")
        XCTAssertEqual(NASStatus.audioLine(onIPhone: 133, sentToNAS: 2), "133 recordings on this iPhone waiting, 2 sent to the NAS")
    }
}

final class StretchTests: XCTestCase {
    func testClipsCloseTogetherMakeOneStretch() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clips = [
            Stretch.Clip(name: "c", start: t0.addingTimeInterval(600), seconds: 30),  // 10 min later: new stretch
            Stretch.Clip(name: "a", start: t0, seconds: 90),
            Stretch.Clip(name: "b", start: t0.addingTimeInterval(150), seconds: 60),  // 60 s after a ends
        ]
        let s = Stretch.group(clips)
        XCTAssertEqual(s.map { $0.clips.map(\.name) }, [["a", "b"], ["c"]])
        XCTAssertEqual(s[0].seconds, 150)
        XCTAssertEqual(s[0].end, t0.addingTimeInterval(210))
        XCTAssertEqual(Stretch.length(40), "40 seconds")
        XCTAssertEqual(Stretch.length(23 * 60), "23 minutes")
        XCTAssertEqual(Stretch.length(95 * 60), "1 hour 35 min")
    }

    func testHomeStatusLine() {
        var nas = NASStatus()
        XCTAssertTrue(HomeStatus.line(nas: nas, waitingSeconds: 0, waitingClips: 0).needsYou)
        nas.hasAddress = true; nas.hasUser = true; nas.hasPassword = true; nas.signIn = .ok
        XCTAssertEqual(HomeStatus.line(nas: nas, waitingSeconds: 0, waitingClips: 0).text, "All saved to your NAS")
        XCTAssertTrue(HomeStatus.line(nas: nas, waitingSeconds: 720, waitingClips: 5).text.hasPrefix("12 minutes waiting to upload"))
        nas.signIn = .failed("the NAS didn't accept the user name or password")
        let bad = HomeStatus.line(nas: nas, waitingSeconds: 0, waitingClips: 0)
        XCTAssertTrue(bad.needsYou)
        XCTAssertTrue(bad.text.contains("didn't accept"))
    }
}

final class RangeTests: XCTestCase {
    func testShortStretchShowsOneTime() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let f = DateFormatter(); f.dateFormat = "h:mm a"; f.timeZone = TimeZone(identifier: "UTC")
        let short = Stretch(clips: [Stretch.Clip(name: "a", start: t0, seconds: 6)])
        XCTAssertEqual(short.timeRange(f.string(from:)), "8:00 AM")
        let long = Stretch(clips: [Stretch.Clip(name: "a", start: t0, seconds: 600)])
        XCTAssertEqual(long.timeRange(f.string(from:)), "8:00 AM to 8:10 AM")
    }
}


final class NASNameTests: XCTestCase {
    func testReadableNameKeepsTheExactTime() {
        let t = Date(timeIntervalSince1970: 1_798_833_932)  // 2027-01-01 14:05:32 CST
        let cst = TimeZone(identifier: "America/Chicago")!
        let p = NASName.path(start: t, timeZone: cst)
        XCTAssertEqual(p.full, "2027-01-01/14-05-32_UTC-0600.m4a")
        XCTAssertEqual(NASName.parse(day: p.day, file: p.file), t)
        let ist = NASName.path(start: t, timeZone: TimeZone(identifier: "Asia/Kolkata")!)
        XCTAssertEqual(ist.full, "2027-01-02/01-35-32_UTC+0530.m4a")
        XCTAssertEqual(NASName.parse(day: ist.day, file: ist.file), t)
        XCTAssertEqual(NASName.parse(day: "2027-01-01", file: "14-05-32_UTC-0600_2.m4a"), t, "a second file in the same second")
        XCTAssertNil(NASName.parse(day: "2027-01-01", file: "notes.txt"))
    }

    func testLockedFilesMoveToPlainNames() {
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(NASName.plainPath(forLocked: "2027-01-15/daybook-20270115T080000Z-0000.m4a.dbk2", timeZone: utc),
                       "2027-01-15/08-00-00_UTC+0000.m4a")
        XCTAssertEqual(NASName.plainPath(forLocked: "context/context-2027-01-15.json.dbk2", timeZone: utc),
                       "context/context-2027-01-15.json")
        XCTAssertEqual(NASName.plainPath(forLocked: "places/2027-01-15/place-20270115T080000Z.json.dbk2", timeZone: utc),
                       "places/2027-01-15/place-20270115T080000Z.json")
        XCTAssertNil(NASName.plainPath(forLocked: "2027-01-15/08-00-00_UTC+0000.m4a"))
    }
}
