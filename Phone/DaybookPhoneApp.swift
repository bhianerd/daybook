import SwiftUI
import WatchConnectivity

@main
struct DaybookPhoneApp: App {
    @StateObject private var inbox = PhoneInbox.shared

    var body: some Scene {
        WindowGroup {
            PhoneView().environmentObject(inbox)
        }
    }
}

/// Receives chunks and the test log from the watch and keeps them in this
/// app's Documents folder. (Phase 4 moves them on to the NAS.)
@MainActor
final class PhoneInbox: NSObject, ObservableObject {
    static let shared = PhoneInbox()

    @Published private(set) var chunkCount = 0
    @Published private(set) var totalMB: Double = 0
    @Published private(set) var report = BatteryReport()
    @Published private(set) var lastReceived: Date?

    nonisolated let audioDir: URL
    nonisolated let logURL: URL

    override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        audioDir = docs.appendingPathComponent("Audio", isDirectory: true)
        logURL = docs.appendingPathComponent("watch-test-log.jsonl")
        super.init()
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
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
        if let data = try? Data(contentsOf: logURL) {
            report = BatteryReport(events: LogEvent.parse(lines: String(decoding: data, as: UTF8.self)))
        }
    }

    func deleteAllAudio() {
        for n in (try? FileManager.default.contentsOfDirectory(atPath: audioDir.path)) ?? [] {
            try? FileManager.default.removeItem(at: audioDir.appendingPathComponent(n))
        }
        refresh()
    }

    var hasLog: Bool { FileManager.default.fileExists(atPath: logURL.path) }
}

extension PhoneInbox: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file is deleted when this returns, so move it now.
        let kind = file.metadata?["kind"] as? String
        let fm = FileManager.default
        if kind == "chunk", let name = file.metadata?["name"] as? String, ChunkName.parse(name) != nil {
            let dest = audioDir.appendingPathComponent(name)
            try? fm.removeItem(at: dest)
            try? fm.moveItem(at: file.fileURL, to: dest)
        } else if kind == "log" {
            try? fm.removeItem(at: logURL)
            try? fm.moveItem(at: file.fileURL, to: logURL)
        }
        Task { @MainActor in
            self.lastReceived = Date()
            self.refresh()
        }
    }
}

struct PhoneView: View {
    @EnvironmentObject private var inbox: PhoneInbox
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                Section("Battery test") {
                    Text(inbox.report.summary).font(.callout)
                    if inbox.hasLog {
                        ShareLink("Share the test log", item: inbox.logURL)
                    } else {
                        Text("Put the watch on its charger with Daybook open, and the log arrives here.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Audio from the watch") {
                    Text("\(inbox.chunkCount) chunks, \(String(format: "%.1f", inbox.totalMB)) MB")
                    if let t = inbox.lastReceived {
                        Text("Last received \(t.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                    }
                    Button("Delete all audio on iPhone", role: .destructive) { confirmDelete = true }
                }
                Section {
                    Text("The log has battery levels, times and settings only: no audio and no words.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Daybook")
            .refreshable { inbox.refresh() }
            .confirmationDialog("Delete all audio on this iPhone?", isPresented: $confirmDelete) {
                Button("Delete all", role: .destructive) { inbox.deleteAllAudio() }
            }
        }
    }
}
