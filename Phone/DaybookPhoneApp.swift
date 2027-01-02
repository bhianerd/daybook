import SwiftUI
import WatchConnectivity

@main
struct DaybookPhoneApp: App {
    @StateObject private var inbox = PhoneInbox.shared
    @StateObject private var nas = NASUploader.shared
    @StateObject private var places = PlaceLogger.shared
    @StateObject private var context = DayContext.shared
    @Environment(\.scenePhase) private var phase

    init() {
        // UI tests: -DaybookSkipOnboarding YES goes straight home; -DaybookResetOnboarding YES
        // shows onboarding as after an update (only the steps not done yet).
        let d = UserDefaults.standard
        if d.bool(forKey: "DaybookSkipOnboarding") { d.set(true, forKey: Onboarding.doneKey) }
        if d.bool(forKey: "DaybookResetOnboarding") { d.removeObject(forKey: Onboarding.doneKey) }
        if d.bool(forKey: "DaybookPermissionsAsked") { d.set(true, forKey: "context.asked") }
        if d.bool(forKey: "DaybookFreshInstall") { d.removeObject(forKey: "context.asked") }
        if d.bool(forKey: "DaybookNoKeptCopies") {  // the NAS test: play from the NAS, not the kept copies
            for dir in [PhoneInbox.uploadedDir, NASLibrary.cacheDir] { try? FileManager.default.removeItem(at: dir) }
        }
        // Has to be registered before launch finishes.
        NASUploader.registerBackgroundTask(folder: PhoneInbox.shared.audioDir)
        // Set up at launch so a visit that relaunches the app in the background is caught.
        PlaceLogger.shared.start(folder: PhoneInbox.shared.audioDir)
    }

    var body: some Scene {
        WindowGroup {
            HomeView().environmentObject(inbox).environmentObject(nas).environmentObject(places).environmentObject(context)
        }
        .onChange(of: phase) { _, newPhase in
            switch newPhase {
            case .active:
                // Permissions are asked together in onboarding; this only catches anything
                // still unasked once onboarding is done (never during UI tests).
                let prompts = !UserDefaults.standard.bool(forKey: "DaybookNoPrompts")
                    && UserDefaults.standard.bool(forKey: Onboarding.doneKey)
                if prompts { places.askIfNeeded() }
                Task {
                    if prompts { await context.askAllOnce() }
                    await context.write(to: inbox.audioDir)
                    // Not set up yet: check the sign-in again so the screen shows where it stands.
                    if !nas.isSetUp && nas.hasPassword { await nas.checkSignIn() }
                    await nas.uploadAll(from: inbox.audioDir)
                    inbox.refresh()
                }
            case .background:
                NASUploader.scheduleBackgroundTask()
            default:
                break
            }
        }
    }
}

/// Receives chunks and the test log from the watch and keeps them in this
/// app's Documents folder until NASUploader has moved them to the NAS.
@MainActor
final class PhoneInbox: NSObject, ObservableObject {
    static let shared = PhoneInbox()

    @Published private(set) var chunkCount = 0
    @Published private(set) var totalMB: Double = 0
    @Published private(set) var report = BatteryReport()
    @Published private(set) var lastReceived: Date?
    /// The watch's copy progress, from its application context.
    @Published private(set) var copyTotal = 0
    @Published private(set) var copyDone = 0
    @Published private(set) var copyNote: String?

    nonisolated let audioDir: URL
    nonisolated let logURL: URL
    /// Recordings already on the NAS, kept here for `keepDays` so they play instantly.
    nonisolated static let uploadedDir: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Uploaded", isDirectory: true)
    nonisolated static let keepDays = 7
    @Published private(set) var uploadedMB: Double = 0

    override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        audioDir = docs.appendingPathComponent("Audio", isDirectory: true)
        logURL = docs.appendingPathComponent("watch-test-log.jsonl")
        super.init()
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: Self.uploadedDir, withIntermediateDirectories: true)
        SampleClips.writeIfAsked(to: audioDir)
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        refresh()
    }

    func refresh() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: audioDir.path)) ?? [])
            .filter { ChunkName.parse($0) != nil }
        chunkCount = names.count
        let bytes = names.reduce(0) { sum, n in
            sum + ((try? FileManager.default.attributesOfItem(atPath: audioDir.appendingPathComponent(n).path)[.size] as? Int) ?? 0)
        }
        totalMB = Double(bytes) / 1_000_000
        uploadedMB = Double(Self.pruneUploaded()) / 1_000_000
        if let data = try? Data(contentsOf: logURL) {
            report = BatteryReport(events: LogEvent.parse(lines: String(decoding: data, as: UTF8.self)))
        }
    }

    func deleteAllAudio() {
        for dir in [audioDir, Self.uploadedDir, NASLibrary.cacheDir] {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(n))
            }
        }
        refresh()
    }

    var hasLog: Bool { FileManager.default.fileExists(atPath: logURL.path) }

    /// "Send to iPhone now": asks the watch to save what it's holding and send everything.
    /// The watch can only answer while Daybook runs there (open, or recording in the
    /// background); otherwise the ask waits until Daybook next runs on the watch.
    func askWatchToSend() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else {
            copyNote = "Daybook isn't on a paired watch, so there's nothing to ask."
            return
        }
        if session.isReachable {
            copyNote = "Asked the watch. Copying starts in a moment."
            session.sendMessage(["send": "all"], replyHandler: nil) { _ in
                session.transferUserInfo(["send": "all"])
            }
        } else {
            session.transferUserInfo(["send": "all"])
            copyNote = "Your watch isn't answering right now. Open Daybook on the watch (or keep it recording) with the iPhone nearby, and copying starts then."
        }
    }

    var copyLine: String? {
        guard copyTotal > 0 else { return nil }
        return copyDone >= copyTotal ? "All copied (\(copyTotal) clips)." : "\(copyDone) of \(copyTotal) copied."
    }
}

extension PhoneInbox {
    /// Moves an uploaded recording into Uploaded/, stamped now, instead of deleting it.
    nonisolated static func keepAfterUpload(_ local: URL, name: String) throws {
        let fm = FileManager.default
        try? fm.createDirectory(at: uploadedDir, withIntermediateDirectories: true)
        let dest = uploadedDir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: local, to: dest)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
    }

    /// Deletes kept copies older than `keepDays` (by when they were uploaded). Returns the
    /// bytes still kept.
    @discardableResult
    nonisolated static func pruneUploaded(now: Date = Date()) -> Int {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        var kept = 0
        for n in (try? fm.contentsOfDirectory(atPath: uploadedDir.path)) ?? [] {
            let url = uploadedDir.appendingPathComponent(n)
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            if let d = attrs?[.modificationDate] as? Date, d < cutoff {
                try? fm.removeItem(at: url)
            } else {
                kept += (attrs?[.size] as? Int) ?? 0
            }
        }
        return kept
    }

    /// Moves a received file into place. An existing copy is replaced only once the new
    /// one is safely there, so a failed save never loses the copy already saved.
    nonisolated static func save(_ source: URL, to dest: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: source)
        } else {
            try fm.moveItem(at: source, to: dest)
        }
    }
}

extension PhoneInbox: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let total = context["copyTotal"] as? Int ?? 0
        let done = context["copyDone"] as? Int ?? 0
        Task { @MainActor in
            self.copyTotal = total
            self.copyDone = done
            if total > 0 { self.copyNote = nil }
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file is deleted when this returns, so move it now (synchronously).
        let kind = file.metadata?["kind"] as? String
        if kind == "chunk", let name = file.metadata?["name"] as? String, ChunkName.parse(name) != nil {
            do {
                try Self.save(file.fileURL, to: audioDir.appendingPathComponent(name))
                // Only now may the watch delete its copy.
                session.transferUserInfo(["saved": [name]])
            } catch {
                // No confirmation: the watch keeps the chunk and sends it again next time.
                NSLog("Daybook: couldn't save \(name): \(error.localizedDescription)")
            }
        } else if kind == "keep", let name = file.metadata?["name"] as? String,
                  name.range(of: #"^keep-\d{8}T\d{6}Z\.json$"#, options: .regularExpression) != nil {
            // A "keep this conversation" mark: it travels with the audio to the PC.
            do {
                try Self.save(file.fileURL, to: audioDir.appendingPathComponent(name))
                session.transferUserInfo(["saved": [name]])
            } catch {
                NSLog("Daybook: couldn't save \(name): \(error.localizedDescription)")
            }
        } else if kind == "log" {
            try? Self.save(file.fileURL, to: logURL)
        }
        Task { @MainActor in
            self.lastReceived = Date()
            self.refresh()
            // The watch only sends while it charges; if the iPhone is charging too, go now.
            await NASUploader.shared.uploadAll(from: self.audioDir)
            self.refresh()
        }
    }
}

/// Where the NAS is and how to log in. The password is kept in this iPhone's Keychain.
struct NASSettingsView: View {
    @EnvironmentObject private var nas: NASUploader
    @EnvironmentObject private var inbox: PhoneInbox
    @State private var password = ""
    @State private var savedNote: String?

    /// Saves the password to this iPhone's keychain and says so.
    private func savePassword() {
        guard !password.isEmpty else { return }
        if let error = nas.setPassword(password) {
            savedNote = "Couldn't save the password on this iPhone (keychain error \(error))."
            return
        }
        password = ""
        savedNote = "Password saved on this iPhone. Checking the sign-in…"
        Task {
            await nas.checkSignIn()
            savedNote = "Password saved on this iPhone."
        }
    }

    var body: some View {
        Form {
            Section {
                Text(nas.state.headline)
                    .foregroundStyle(nas.state.isProblem ? Color.orange : Color.primary)
                    .accessibilityIdentifier("nasSettingsHeadline")
                Button("Check the sign-in") { Task { await nas.checkSignIn() } }
                    .disabled(nas.busy || nas.settings.baseURL.isEmpty || !nas.hasPassword)
                    .accessibilityIdentifier("checkSignIn")
            }
            Section {
                TextField("http://your-nas.your-tailnet.ts.net:5005/daybook", text: $nas.settings.baseURL)
                    .keyboardType(.URL)
                    .accessibilityIdentifier("nasAddress")
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("NAS user name", text: $nas.settings.username)
                    .accessibilityIdentifier("nasUser")
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(nas.hasPassword ? "Password saved (type to change)" : "NAS password", text: $password)
                    .accessibilityIdentifier("nasPassword")
                    .submitLabel(.done)
                    .onSubmit(savePassword)
                Button("Save") { savePassword() }
                    .accessibilityIdentifier("nasSave")
                    .disabled(password.isEmpty)
                if let savedNote { Text(savedNote).font(.footnote).foregroundStyle(.green).accessibilityIdentifier("savedNote") }
            } header: {
                Text("WebDAV folder on the NAS")
            } footer: {
                Text("Recordings are locked with this iPhone's own key before they leave it, so the NAS only stores scrambled files. Your PC isn't needed for this.")
            }
            Section {
                Button("Send to the NAS now") {
                    Task { await nas.uploadAll(from: inbox.audioDir, manual: true); inbox.refresh() }
                }
                .disabled(nas.busy || !nas.isSetUp)
                .accessibilityIdentifier("sendToNAS")
            } footer: {
                if !nas.status.isEmpty { Text(nas.status).accessibilityIdentifier("nasUploadNote") }
            }
            Section {
                if let fp = nas.fingerprint {
                    LabeledContent("Key code", value: fp)
                }
                Text(nas.state.keySynced
                     ? "Saved in your iCloud Keychain, so it reaches a new iPhone if iCloud Keychain is on (Settings > your name > iCloud > Passwords and Keychain). If it's off, the key is only on this iPhone until you pair your PC."
                     : "Saved on this iPhone only. Pair your PC to keep a second copy.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Recording key")
            }
            Section {
                Button("Pair your PC") { Task { await nas.pairPC() } }
                    .disabled(nas.busy || !nas.isSetUp)
                    .accessibilityIdentifier("pairPC")
                if let code = nas.pairingCode {
                    LabeledContent("Pairing code", value: code)
                        .accessibilityIdentifier("pairingCode")
                    Text("On your PC, run daybook pair followed by this code. The PC then shows the same key code as above. The code works once.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Your PC (for transcripts, later)")
            } footer: {
                Text("Only needed when you set up transcripts. Pairing puts a locked copy of the key on the NAS for your PC, which deletes it once paired.")
            }
        }
        .navigationTitle("NAS")
    }
}
