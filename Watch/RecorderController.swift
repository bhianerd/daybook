import AVFoundation
import Combine
import Foundation
import UserNotifications
import WatchKit

/// Runs a recording: the audio session, the capture, the speech gate, batching,
/// interruptions and the battery log. The screen reads its published state.
@MainActor
final class RecorderController: ObservableObject {
    enum Status: Equatable {
        case idle
        case recording
        case interrupted
        case failed(String)

        var label: String {
            switch self {
            case .idle: return "Paused"
            case .recording: return "Recording"
            case .interrupted: return "Stopped by a call or Siri"
            case .failed: return "Couldn't record"
            }
        }
    }

    static let shared = RecorderController()

    @Published private(set) var status: Status = .idle
    @Published private(set) var startedAt: Date?
    @Published private(set) var chunkCount = 0
    @Published private(set) var hearingSpeech = false
    @Published private(set) var battery: Float?
    @Published private(set) var lowPower = false
    @Published private(set) var report = BatteryReport()
    @Published private(set) var lastMessage: String?
    /// Whether `lastMessage` is a problem (warning style) or just a confirmation.
    @Published private(set) var lastMessageWarns = false
    /// True after a batch failed to save, until one saves again.
    @Published private(set) var notSaving = false
    @Published var settings: RecorderSettings {
        didSet {
            guard settings != oldValue else { return }
            saveSettings()
            logSettings(detail: nil)
            applyWhileRecording(from: oldValue)
        }
    }
    @Published var step: TestStep? {
        didSet {
            guard let step, step != oldValue else { return }
            if settings.mode != step.mode { settings.mode = step.mode }
            logSettings(detail: "step=\(step.rawValue)")
        }
    }

    /// When the app records by itself. Saved apart from `settings` so older saved settings still load.
    @Published var hours: RecordingHours {
        didSet {
            guard hours != oldValue else { return }
            if let data = try? JSONEncoder().encode(hours) { UserDefaults.standard.set(data, forKey: "hours") }
            log.add(LogEvent(kind: .settings, detail: "hours \(hours.enabled ? "\(hours.startHour)-\(hours.endHour)" : "off") charger-stop=\(hours.stopOnCharger)"))
            scheduleDailyReminder()
        }
    }
    /// For the periodic check: only a change (leaving the hours, going on the charger) stops recording.
    private var wasInsideHours = false
    private var wasOnCharger = false

    let store = ChunkStore.shared
    let log = EventLog.shared
    let synthetic: Bool

    private var capture: AudioCapture?
    private var recorder: SystemRecorder?
    private let pipeline = Pipeline()
    private var batteryTimer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var askedForNotifications = false

    private init() {
        let defaults = UserDefaults.standard
        synthetic = defaults.bool(forKey: "DaybookSynthetic")
        var s = RecorderSettings()
        if let data = defaults.data(forKey: "settings"),
           let saved = try? JSONDecoder().decode(RecorderSettings.self, from: data) {
            s = saved
        }
        // Launch arguments win (the UI test passes -DaybookBatchSeconds 5).
        let batch = defaults.double(forKey: "DaybookBatchSeconds")
        if batch > 0 { s.batchSeconds = batch }
        var h = RecordingHours()
        if let data = defaults.data(forKey: "hours"), let saved = try? JSONDecoder().decode(RecordingHours.self, from: data) { h = saved }
        // Build 12 made the hours optional and off by default: turn off the hours saved by
        // earlier builds once, so the charger alone decides.
        if !defaults.bool(forKey: "hoursOptional") {
            h.enabled = false
            defaults.set(true, forKey: "hoursOptional")
            defaults.removeObject(forKey: "pausedByUser")
        }
        // UI tests: -DaybookNoHours starts by hand (turned off), -DaybookHoursAllDay starts on open.
        if defaults.bool(forKey: "DaybookNoHours") { h.enabled = false; defaults.set(true, forKey: Self.offByUserKey) }
        if defaults.bool(forKey: "DaybookHoursAllDay") {
            h = RecordingHours(enabled: false, startHour: 8, endHour: 23)
            defaults.removeObject(forKey: Self.offByUserKey)
        }
        hours = h
        settings = s
        offByUser = defaults.bool(forKey: Self.offByUserKey)
        if let raw = defaults.string(forKey: "step") { step = TestStep(rawValue: raw) }

        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        pipeline.onBatch = { [weak self] batch in self?.write(batch) }
        pipeline.onSpeechChange = { [weak self] open in
            Task { @MainActor in self?.hearingSpeech = open }
        }
        observeAudioSession()
        let pruned = store.prune(olderThanDays: s.keepDays)
        if pruned > 0 { log.add(LogEvent(kind: .note, detail: "deleted \(pruned) chunks older than \(s.keepDays) days")) }
        chunkCount = store.chunkNames().count
        readBattery()
        refreshReport()
        restoreEngine()  // a battery test was cut short by the app closing: back to normal recording
    }

    // MARK: - Start and pause

    /// Set when the wearer turns recording off by hand. It then stays off, on or off the
    /// charger, until they turn it on again.
    static let offByUserKey = "offByUser"
    @Published private(set) var offByUser = UserDefaults.standard.bool(forKey: RecorderController.offByUserKey)
    /// Whether the watch was on its charger at the last reading.
    @Published private(set) var charging = false

    func toggle() {
        if autoTest != nil {  // Pause during the test ends it, and counts as turning off by hand
            stopAutoTest()
            turnedOffByUser()
            return
        }
        if status == .recording {
            pause()
            turnedOffByUser()
        } else {
            start(reason: "tap")
        }
    }

    private func turnedOffByUser() {
        UserDefaults.standard.set(true, forKey: Self.offByUserKey)
        offByUser = true
        log.add(LogEvent(kind: .note, detail: "turned off by hand"))
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.offChargerReminderID])
        show("Off until you turn it on.")
    }

    func start(reason: String) {
        if !synthetic {
            switch AVAudioApplication.shared.recordPermission {
            case .undetermined:
                AVAudioApplication.requestRecordPermission { granted in
                    Task { @MainActor in
                        if granted { self.start(reason: reason) } else { self.status = .failed(Self.micOff) }
                    }
                }
                return
            case .denied:
                status = .failed(Self.micOff)
                return
            default:
                break
            }
        }
        requestNotificationsOnce()
        let resuming = status == .interrupted
        do {
            try activateSession()
            try beginCapture()
            status = .recording
            if !notSaving { lastMessage = nil }  // keep a save-failure warning until a save works
            if !resuming || startedAt == nil { startedAt = Date() }
            let b = batterySnapshot()
            if resuming {
                log.add(LogEvent(kind: .resumeAttempt, battery: b.level, power: b.power, lowPower: b.lowPower, ok: true, detail: reason))
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            } else {
                log.add(LogEvent(kind: .start, battery: b.level, power: b.power, lowPower: b.lowPower,
                                 mode: settings.mode.rawValue, engine: settings.engine.rawValue,
                                 batchSeconds: settings.batchSeconds, detail: synthetic ? "synthetic" : reason))
            }
            if reason == "tap" || reason == "shortcut" {
                UserDefaults.standard.removeObject(forKey: Self.offByUserKey)
                offByUser = false
            }
            wasInsideHours = hours.contains(Date())
            wasOnCharger = onCharger
            startBatteryTimer()
            startChargerWatch()
        } catch {
            endCapture(keepPending: false)
            if resuming {
                log.add(LogEvent(kind: .resumeAttempt, ok: false, detail: "\(reason): \(error.localizedDescription)"))
                show(warning: "Couldn't restart: tap the button.")
                notifyStopped(body: "It couldn't start again by itself. Tap here to start recording.")
            } else {
                status = .failed(error.localizedDescription)
                log.add(LogEvent(kind: .note, ok: false, detail: "start failed: \(error.localizedDescription)"))
            }
        }
    }

    func pause() {
        endCapture(keepPending: true)
        status = .idle
        startedAt = nil
        let b = batterySnapshot()
        log.add(LogEvent(kind: .pause, battery: b.level, power: b.power, lowPower: b.lowPower))
        stopBatteryTimer()
        stopChargerWatch()
        if !synthetic {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        refreshReport()
    }

    private static let micOff = "Microphone access is off. Turn it on in Settings > Privacy & Security > Microphone."

    private func activateSession() throws {
        guard !synthetic else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [])
        // watchOS has no preferred sample rate or buffer length (iOS only): EngineCapture
        // asks for large tap buffers and converts to 16 kHz itself.
        // Ringtones and other alerts shouldn't stop us (calls themselves still do).
        try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        try session.setActive(true)
    }

    private func beginCapture() throws {
        let s = settings
        pipeline.configure(mode: s.mode, batchSeconds: s.batchSeconds)
        // The system recorder always saves everything, so it only runs for "all audio".
        // Speech-only and the no-save test steps use the engine, whatever is picked.
        if s.engine == .recorder && s.mode == .all && !synthetic {
            let r = SystemRecorder(store: store)
            r.onRotate = { [weak self] url, seconds, ok, error in
                Task { @MainActor in self?.recorderRotated(url: url, seconds: seconds, ok: ok, error: error) }
            }
            try r.start(batchSeconds: s.batchSeconds, bitRate: s.bitRate)
            recorder = r
            return
        }
        let c: AudioCapture = synthetic ? SyntheticCapture() : EngineCapture()
        let pipeline = self.pipeline
        c.onWindow = { window, rms in pipeline.feed(window, rms: rms) }
        c.onGap = { [weak self] seconds in self?.log.add(LogEvent(kind: .gap, seconds: seconds)) }
        try c.start()
        capture = c
    }

    private func endCapture(keepPending: Bool) {
        capture?.stop()
        capture = nil
        if let r = recorder {
            r.stop()
            recorder = nil
        }
        pipeline.finish(keep: keepPending)
        chunkCount = store.chunkNames().count
    }

    // MARK: - Writing

    nonisolated private func write(_ batch: AudioWindow) {
        // Noted before the hop to the main actor, so a delete that happens while this
        // batch waits still drops it (ChunkStore checks it against deletions).
        let handedOff = Date()
        Task { @MainActor in self.save(batch, handedOff: handedOff, then: nil) }
    }

    private func save(_ batch: AudioWindow, handedOff: Date, then done: (() -> Void)?) {
        store.write(batch, bitRate: settings.bitRate, handedOff: handedOff) { result in
            Task { @MainActor in
                switch result {
                case .success(let (_, bytes)):
                    self.log.add(LogEvent(kind: .chunk, seconds: batch.duration, bytes: bytes))
                    self.chunkCount += 1
                    if self.notSaving {
                        self.notSaving = false
                        self.show("Saving audio again.")
                    }
                case .failure(ChunkStore.WriteError.deleted):
                    break
                case .failure(let error):
                    self.log.add(LogEvent(kind: .writeFailed, detail: error.localizedDescription))
                    self.writeFailed(error)
                }
                done?()
            }
        }
    }

    // MARK: - Send to iPhone

    /// "Send to iPhone": works any time, on or off the charger. While recording it first
    /// saves the audio still in memory (the microphone keeps running, so nothing is missed),
    /// then queues every clip that isn't on the iPhone yet. Clips wait in the queue if the
    /// iPhone is out of range and go when it's back; the watch deletes one only after the
    /// iPhone says it saved it.
    func sendToIPhone(reason: String = "tap") {
        let b = batterySnapshot()
        let charging = onCharger
        log.add(LogEvent(kind: .sync, battery: b.level, power: b.power, lowPower: b.lowPower,
                         detail: charging ? "send by hand" : LogEvent.sendOffChargerDetail))
        let send = { WatchSync.shared.sendAll(reason: reason, manual: true) }
        guard status == .recording else { send(); return }
        if let r = recorder {
            r.rotateNow()  // onRotate logs the finished file; it's on disk already
            Task { @MainActor in
                self.chunkCount = self.store.chunkNames().count
                send()
            }
        } else if let batch = pipeline.flushNow() {
            save(batch, handedOff: Date(), then: send)
        } else {
            send()
        }
    }

    /// Audio couldn't be saved (storage full, encoder error). Say so on screen and once
    /// as an alert, rather than showing REC while batches are lost.
    private func writeFailed(_ error: Error) {
        show(warning: "Couldn't save audio: \(error.localizedDescription)")
        guard !notSaving else { return }
        notSaving = true
        WKInterfaceDevice.current().play(.failure)
        let content = UNMutableNotificationContent()
        content.title = "Daybook can't save audio"
        content.body = "It's still listening but nothing is being kept. Open Daybook to check."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "notSaving", content: content, trigger: nil))
    }

    private func recorderRotated(url: URL?, seconds: Double, ok: Bool, error: String?) {
        if url != nil {
            log.add(LogEvent(kind: .chunk, seconds: seconds, detail: "recorder"))
            chunkCount = store.chunkNames().count
        }
        log.add(LogEvent(kind: .resumeAttempt, ok: ok, detail: ok ? "recorder new file" : "recorder new file: \(error ?? "")"))
        if !ok { interrupted(reason: "the recorder couldn't start a new file") }
    }

    // MARK: - Interruptions

    private func observeAudioSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in self?.handleInterruption(type: raw.flatMap { AVAudioSession.InterruptionType(rawValue: $0) }, options: options) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            Task { @MainActor in self?.log.add(LogEvent(kind: .routeChange, detail: "reason \(reason)")) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.log.add(LogEvent(kind: .mediaReset))
                self?.interrupted(reason: "the audio system restarted")
            }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.status == .recording, self.capture is EngineCapture else { return }
                self.log.add(LogEvent(kind: .note, detail: "engine configuration changed"))
                self.interrupted(reason: "the audio setup changed")
                self.start(reason: "auto after configuration change")
            }
        })
    }

    private func handleInterruption(type: AVAudioSession.InterruptionType?, options: UInt) {
        switch type {
        case .began:
            log.add(LogEvent(kind: .interruptionBegan, battery: batterySnapshot().level))
            if status == .recording { interrupted(reason: "a call or Siri") }
        case .ended:
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            log.add(LogEvent(kind: .interruptionEnded, detail: shouldResume ? "shouldResume" : nil))
            // Apple says this fails while we're in the background; we try anyway and log it.
            if status == .interrupted { start(reason: "auto after interruption") }
        default:
            break
        }
    }

    /// Recording stopped without the user asking: keep what we have and tell them.
    private func interrupted(reason: String) {
        guard status == .recording else { return }
        endCapture(keepPending: true)
        status = .interrupted
        log.add(LogEvent(kind: .captureStopped, battery: batterySnapshot().level, detail: reason))
        WKInterfaceDevice.current().play(.retry)
        notifyStopped(body: "\(reason.prefix(1).uppercased() + reason.dropFirst()) stopped it. Tap here to start again.")
    }

    /// One alert; tapping it opens Daybook, which starts recording again (becameActive).
    private func notifyStopped(body: String) {
        let content = UNMutableNotificationContent()
        content.title = "Daybook stopped recording"
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "interrupted", content: content, trigger: nil))
    }

    /// Called when the app comes to the front.
    func becameActive() {
        log.add(LogEvent(kind: .phase, detail: "active"))
        readBattery()
        // On the charger with the app open: send the log and audio now. (The five-minute
        // check only runs while recording, so after the battery test nothing else would.)
        if onCharger { WatchSync.shared.sendAll(reason: "opened on charger") }
        if onCharger { remindedSinceCharger = false }
        if status == .interrupted, !onCharger {
            start(reason: "auto on open")
        } else if status != .recording, autoTest == nil,
                  AutoRecording.shouldStartOnOpen(hours: hours, now: Date(), onCharger: onCharger, offByUser: offByUser) {
            start(reason: "opened off the charger")
        }
        if status == .recording {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.offChargerReminderID])
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.offChargerReminderID, "interrupted"])
        }
        refreshReport()
    }

    func phaseChanged(_ name: String) {
        log.add(LogEvent(kind: .phase, detail: name))
    }

    private func requestNotificationsOnce() {
        guard !askedForNotifications, !synthetic else { return }
        askedForNotifications = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: - Battery

    struct BatterySnapshot { var level: Float?; var power: String; var lowPower: Bool }

    func batterySnapshot() -> BatterySnapshot {
        let device = WKInterfaceDevice.current()
        let level: Float? = device.batteryLevel >= 0 ? device.batteryLevel : nil
        let power: String
        switch device.batteryState {
        case .charging: power = "charging"
        case .full: power = "full"
        case .unplugged: power = "unplugged"
        default: power = "unknown"
        }
        return BatterySnapshot(level: level, power: power, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private func readBattery() {
        let b = batterySnapshot()
        battery = b.level
        lowPower = b.lowPower
        charging = onCharger
    }

    var onCharger: Bool {
        // UI tests can't plug in a simulated watch: -DaybookFakeCharger YES (synthetic mic only).
        if synthetic && UserDefaults.standard.bool(forKey: "DaybookFakeCharger") { return true }
        return ["charging", "full"].contains(batterySnapshot().power)
    }


    private func startBatteryTimer() {
        stopBatteryTimer()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 300, repeating: 300, leeway: .seconds(30))
        t.setEventHandler { [weak self] in
            Task { @MainActor in self?.batteryTick() }
        }
        batteryTimer = t
        t.resume()
    }

    private func stopBatteryTimer() {
        batteryTimer?.cancel()
        batteryTimer = nil
    }

    private func batteryTick() {
        let b = batterySnapshot()
        battery = b.level
        lowPower = b.lowPower
        log.add(LogEvent(kind: .battery, battery: b.level, power: b.power, lowPower: b.lowPower,
                         mode: settings.mode.rawValue, engine: settings.engine.rawValue))
        if onCharger { WatchSync.shared.sendAll(reason: "on charger") }
        checkSchedule()
    }

    // MARK: - Charger

    /// Reading the battery state is cheap, but watchOS has no notification for the
    /// charger, so while recording this looks every 10 seconds and stops within about
    /// that long of the watch going on its charger.
    private var chargerTimer: DispatchSourceTimer?

    private func startChargerWatch() {
        stopChargerWatch()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(2))
        t.setEventHandler { [weak self] in
            Task { @MainActor in self?.checkSchedule() }
        }
        chargerTimer = t
        t.resume()
    }

    private func stopChargerWatch() {
        chargerTimer?.cancel()
        chargerTimer = nil
    }

    /// Whether the off-charger reminder already went out since the watch was last seen on
    /// the charger. Saved, because the app may be relaunched between background checks.
    private var remindedSinceCharger: Bool {
        get { UserDefaults.standard.bool(forKey: "remindedSinceCharger") }
        set { UserDefaults.standard.set(newValue, forKey: "remindedSinceCharger") }
    }

    static let offChargerReminderID = "off-charger"

    /// A background check (watchOS decides when; see DECISIONS.md). On the charger it only
    /// notes that; off it, not recording and not turned off by hand, it reminds once.
    func backgroundCheck() {
        let b = batterySnapshot()
        battery = b.level
        let charging = onCharger
        log.add(LogEvent(kind: .note, battery: b.level, power: b.power, lowPower: b.lowPower, detail: "background check"))
        if charging {
            remindedSinceCharger = false
            if status == .recording { checkSchedule() }
            WatchSync.shared.sendAll(reason: "background check on charger")
        } else if AutoRecording.shouldRemindOffCharger(hours: hours, now: Date(), onCharger: false,
                                                        recording: status == .recording, offByUser: offByUser,
                                                        remindedSinceCharger: remindedSinceCharger) {
            remindedSinceCharger = true
            log.add(LogEvent(kind: .note, detail: "reminded: off the charger, not recording"))
            let content = UNMutableNotificationContent()
            content.title = "Daybook isn't recording"
            content.body = "Your watch is off the charger. Tap here to start."
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.offChargerReminderID, content: content, trigger: nil))
        }
    }

    /// Stops when the watch goes on its charger (checked every 10 seconds) or the optional
    /// recording hours end.
    private func checkSchedule() {
        charging = onCharger
        guard status == .recording else { return }
        let inside = hours.contains(Date())
        let charging = onCharger
        defer { wasInsideHours = inside; wasOnCharger = charging }
        guard let why = AutoRecording.shouldStop(hours: hours, wasInside: wasInsideHours, isInside: inside,
                                                 wasOnCharger: wasOnCharger, isOnCharger: charging,
                                                 runningTest: autoTest != nil) else { return }
        log.add(LogEvent(kind: .note, detail: "stopped: \(why.rawValue)"))
        if autoTest != nil { stopAutoTest() } else { pause() }
        if why == .charger {
            remindedSinceCharger = false
            WatchSync.shared.sendAll(reason: "on charger")
            show("On the charger: mic off. It starts again when you open Daybook off the charger.")
        } else {
            show("Recording hours are over. See you tomorrow.")
        }
    }

    /// A daily reminder at the start of the recording hours. watchOS won't let the app turn
    /// the microphone on by itself, so tapping this (or opening the app) starts recording.
    func scheduleDailyReminder() {
        guard !synthetic else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.dailyReminderID])
        guard hours.enabled else { return }
        requestNotificationsOnce()
        let content = UNMutableNotificationContent()
        content.title = "Start Daybook"
        content.body = "Tap to start recording for the day."
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hours.startHour, minute: 0), repeats: true)
        center.add(UNNotificationRequest(identifier: Self.dailyReminderID, content: content, trigger: trigger))
    }

    static let dailyReminderID = "daily-start"

    // MARK: - Settings, deleting, report

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: "settings") }
    }

    private func logSettings(detail: String?) {
        if let step { UserDefaults.standard.set(step.rawValue, forKey: "step") }
        log.add(LogEvent(kind: .settings, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                         mode: settings.mode.rawValue, engine: settings.engine.rawValue,
                         batchSeconds: settings.batchSeconds, detail: detail))
    }

    /// Settings take effect at once while recording. A change of what's saved (the mode)
    /// with the engine already running only reconfigures the speech gate and batching, so
    /// the microphone never stops: watchOS won't let it start again in the background,
    /// which the automatic battery test relies on. Anything else restarts capture.
    private func applyWhileRecording(from old: RecorderSettings) {
        guard status == .recording else { return }
        let needsRecorder = settings.engine == .recorder && settings.mode == .all && !synthetic
        if capture != nil, !needsRecorder, settings.batchSeconds == old.batchSeconds {
            pipeline.finish(keep: true)
            pipeline.configure(mode: settings.mode, batchSeconds: settings.batchSeconds)
            return
        }
        endCapture(keepPending: true)
        do { try beginCapture() } catch {
            status = .failed(error.localizedDescription)
            log.add(LogEvent(kind: .captureStopped, battery: batterySnapshot().level,
                             detail: "restart after settings change failed: \(error.localizedDescription)"))
        }
    }

    // MARK: - Automatic battery test

    struct AutoTest: Equatable {
        var steps: [TestStep]
        var index: Int
        var stepStarted: Date
        var stepSeconds: TimeInterval
        var current: TestStep { steps[index] }
        var stepEnds: Date { stepStarted.addingTimeInterval(stepSeconds) }
        var finishes: Date { stepStarted.addingTimeInterval(stepSeconds * Double(steps.count - index)) }
    }

    @Published private(set) var autoTest: AutoTest?
    private var autoTimer: DispatchSourceTimer?

    /// What recording looked like before the test, saved to disk so a test cut short by the
    /// app closing still puts normal recording back on the next launch.
    private struct BeforeTest: Codable { var engine: RecorderSettings.Engine; var mode: RecorderSettings.Mode; var step: String? }
    private static let beforeTestKey = "beforeAutoTest"

    /// Steps the app can run by itself. If Low Power Mode is on when it starts, the whole run
    /// is a Low Power run: every reading records it, and the report labels it.
    static let autoSteps: [TestStep] = [.b, .c, .d, .e]

    /// One tap: records with the engine and moves through steps B to E on its own, about
    /// 35 minutes each, without ever stopping the microphone, then pauses, tells the wearer
    /// and keeps the log for the iPhone.
    func startAutoTest() {
        if !synthetic, AVAudioApplication.shared.recordPermission == .undetermined {
            // Ask first, and start the test only once the answer is in.
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in
                    if granted { self.startAutoTest() } else { self.status = .failed(Self.micOff) }
                }
            }
            return
        }
        let seconds = UserDefaults.standard.double(forKey: "DaybookAutoStepSeconds")
        let stepSeconds = seconds > 0 ? seconds : 35 * 60
        if status == .recording { pause() }
        let before = BeforeTest(engine: settings.engine, mode: settings.mode, step: step?.rawValue)
        UserDefaults.standard.set(try? JSONEncoder().encode(before), forKey: Self.beforeTestKey)
        if settings.engine != .engine { settings.engine = .engine }
        step = Self.autoSteps[0]
        settings.mode = Self.autoSteps[0].mode  // even if B was already picked with another mode
        let lp = ProcessInfo.processInfo.isLowPowerModeEnabled
        log.add(LogEvent(kind: .note, lowPower: lp,
                         detail: "auto test started: \(Self.autoSteps.count) steps of \(Int(stepSeconds)) s\(lp ? ", Low Power Mode on" : "")"))
        start(reason: "auto test")
        guard status == .recording else {
            show(warning: "Couldn't start the test. Check the microphone, then try again.")
            restoreEngine()
            return
        }
        autoTest = AutoTest(steps: Self.autoSteps, index: 0, stepStarted: Date(), stepSeconds: stepSeconds)
        scheduleNextStep(after: stepSeconds)
    }

    func stopAutoTest(finished: Bool = false) {
        autoTimer?.cancel()
        autoTimer = nil
        guard autoTest != nil else { return }
        autoTest = nil
        log.add(LogEvent(kind: .note, detail: finished ? "auto test finished" : "auto test stopped early"))
        if status == .recording || status == .interrupted { pause() }
        restoreEngine()
        refreshReport()
        if finished {
            WKInterfaceDevice.current().play(.success)
            let content = UNMutableNotificationContent()
            content.title = "Battery test finished"
            content.body = "Put the watch on its charger near your iPhone and open Daybook: the results go to your iPhone."
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "autotest", content: content, trigger: nil))
            show("Battery test finished. Put the watch on its charger and open Daybook to send the results to your iPhone.")
        }
    }

    /// Puts back the engine, mode and step from before the test, so normal recording saves
    /// audio again (steps B and C save nothing).
    private func restoreEngine() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: Self.beforeTestKey),
              let before = try? JSONDecoder().decode(BeforeTest.self, from: data) else { return }
        defaults.removeObject(forKey: Self.beforeTestKey)
        step = nil
        defaults.removeObject(forKey: "step")
        if settings.engine != before.engine { settings.engine = before.engine }
        // Never leave a save-nothing test mode behind as the everyday setting.
        let mode = [.listen, .gateOnly].contains(before.mode) ? RecorderSettings.Mode.speech : before.mode
        if settings.mode != mode { settings.mode = mode }
    }

    private func scheduleNextStep(after seconds: TimeInterval) {
        autoTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + seconds, leeway: .seconds(5))
        t.setEventHandler { [weak self] in
            Task { @MainActor in self?.advanceAutoTest() }
        }
        autoTimer = t
        t.resume()
    }

    private func advanceAutoTest() {
        guard autoTest != nil else { return }
        // Log a battery reading at each boundary so every step has a clean start and end.
        batteryTick()
        guard var test = autoTest else { return }  // the reading saw the charger and stopped the test
        guard test.index + 1 < test.steps.count else {
            stopAutoTest(finished: true)
            return
        }
        test.index += 1
        test.stepStarted = Date()
        autoTest = test
        step = test.current  // switches what's saved without stopping the microphone
        batteryTick()
        scheduleNextStep(after: test.stepSeconds)
    }

    /// Deletes the last ten minutes: what's still in memory and any chunk that overlaps them.
    func deleteLastTenMinutes() {
        pipeline.finish(keep: false)
        recorder?.discardCurrentFile()
        let now = Date()
        // Picks the files and records the deletion in one step on the write queue, so a
        // batch still waiting to be written that overlaps these 10 minutes is dropped too.
        let names = store.deleteRecent(from: now.addingTimeInterval(-600), now: now) { names in
            RecentDeletion.files(names, lastMinutes: 10, now: now) { self.store.duration(of: $0) }
        }
        chunkCount = store.chunkNames().count
        log.add(LogEvent(kind: .note, detail: "deleted the last 10 minutes (\(names.count) chunks)"))
        show("Deleted the last 10 minutes.")
    }

    func deleteEverything() {
        pipeline.finish(keep: false)
        recorder?.discardCurrentFile()
        _ = store.deleteRecent(from: .distantPast, now: Date()) { $0 }
        chunkCount = store.chunkNames().count
        log.add(LogEvent(kind: .note, detail: "deleted all audio on the watch"))
        show("Deleted all audio on the watch.")
    }

    /// "Keep this conversation": marks 15 minutes before and after now so the PC keeps
    /// those recordings past its 30-day delete. Works whether or not it's recording.
    func keepThisConversation() {
        let now = Date()
        do {
            try store.writeKeepMark(from: now.addingTimeInterval(-15 * 60), to: now.addingTimeInterval(15 * 60), now: now)
            log.add(LogEvent(kind: .note, detail: "keep mark: 15 minutes either side"))
            show("Keeping 15 minutes before and after now. It won't be deleted after 30 days.")
            WKInterfaceDevice.current().play(.success)
        } catch {
            show(warning: "Couldn't save the keep mark: \(error.localizedDescription)")
        }
    }

    func refreshReport() {
        report = BatteryReport(events: log.events())
    }

    func say(_ message: String) { show(message) }

    private func show(_ message: String) { lastMessage = message; lastMessageWarns = false }
    private func show(warning message: String) { lastMessage = message; lastMessageWarns = true }
}
