import Foundation
import WatchConnectivity

/// Sends chunk files and the test log to the iPhone, only while the watch is
/// on its charger, so no radio time is spent during the day. A chunk is
/// deleted from the watch only when the iPhone says it saved it (a "saved"
/// message), not when the transfer finishes: a failed save keeps the watch copy.
final class WatchSync: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchSync()

    private let queue = DispatchQueue(label: "daybook.sync", qos: .utility)
    private var inFlight: Set<String> = []
    /// A send asked for before the session finished activating (e.g. right at launch).
    private var pendingReason: String?

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Clips in the current copy, for the progress line on both screens.
    private var tracking: Set<String> = []
    private var trackedDone: Set<String> = []

    /// Queues a copy of the log first (it's small and it's what the battery test needs),
    /// then every chunk and keep mark that isn't already on its way. Safe to call twice:
    /// a clip already queued (by this run of the app or an earlier one) isn't queued again.
    func sendAll(reason: String, manual: Bool = false) {
        queue.async {
            let session = WCSession.default
            let store = ChunkStore.shared
            let everything = Set(store.chunkNames())
            if self.tracking.isEmpty || self.trackedDone.isSuperset(of: self.tracking) {
                self.tracking = everything
                self.trackedDone = []
            } else {
                self.tracking.formUnion(everything)
            }
            guard session.activationState == .activated else {
                self.pendingReason = reason  // sent as soon as activation completes
                if manual { self.publish(session: nil, starting: true) }
                return
            }
            // Transfers the system still holds from before the app last closed.
            for t in session.outstandingFileTransfers {
                if let name = t.file.metadata?["name"] as? String { self.inFlight.insert(name) }
            }
            // The log goes first so it isn't stuck behind hours of audio.
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("test-log-\(Int(Date().timeIntervalSince1970)).jsonl")
            if (try? FileManager.default.copyItem(at: EventLog.shared.fileURL, to: copy)) != nil {
                session.transferFile(copy, metadata: ["kind": "log"])
            }
            var sent = 0
            for name in store.chunkNames() where !self.inFlight.contains(name) {
                self.inFlight.insert(name)
                session.transferFile(store.url(for: name), metadata: ["kind": "chunk", "name": name])
                sent += 1
            }
            for name in store.keepNames() where !self.inFlight.contains(name) {
                self.inFlight.insert(name)
                session.transferFile(store.keepURL(for: name), metadata: ["kind": "keep", "name": name])
            }
            EventLog.shared.add(LogEvent(kind: .sync, detail: "\(reason): queued \(sent) chunks"))
            self.publish(session: session, starting: manual)
        }
    }

    /// Shows how far the copy has got, on the watch and (through the application context)
    /// on the iPhone. Runs on `queue`.
    private func publish(session: WCSession?, starting: Bool) {
        let total = tracking.count
        let done = trackedDone.intersection(tracking).count
        let reachable = session?.isReachable ?? false
        Task { @MainActor in
            SyncProgress.shared.update(total: total, done: done, reachable: reachable, starting: starting)
        }
        if let session, session.activationState == .activated {
            try? session.updateApplicationContext(["copyTotal": total, "copyDone": done,
                                                   "copyAt": Date().timeIntervalSince1970])
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        queue.async { self.publish(session: session, starting: false) }
    }

    /// The iPhone's "Send to iPhone now" button.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if message["send"] != nil {
            Task { @MainActor in RecorderController.shared.sendToIPhone(reason: "iPhone asked") }
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        queue.async {
            guard activationState == .activated, let reason = self.pendingReason else { return }
            self.pendingReason = nil
            self.sendAll(reason: reason)
        }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let meta = fileTransfer.file.metadata ?? [:]
        queue.async {
            if ["chunk", "keep"].contains(meta["kind"] as? String), let name = meta["name"] as? String {
                // Free to send again next time unless the iPhone confirms it saved it.
                self.inFlight.remove(name)
            } else {
                try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
            }
            if let error {
                EventLog.shared.add(LogEvent(kind: .sync, ok: false, detail: error.localizedDescription))
            }
        }
    }

    /// The iPhone's confirmation that it saved these chunks. Only then is the watch copy deleted.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if userInfo["send"] != nil {  // asked from the iPhone while the watch wasn't reachable
            Task { @MainActor in RecorderController.shared.sendToIPhone(reason: "iPhone asked") }
        }
        guard let saved = userInfo["saved"] as? [String] else { return }
        let names = saved.filter { ChunkName.parse($0) != nil }
        let keeps = saved.filter(ChunkStore.isKeepName)
        queue.async {
            ChunkStore.shared.delete(names)
            ChunkStore.shared.markKeepsSent(keeps)  // still protects its audio until that's sent too
            EventLog.shared.add(LogEvent(kind: .sync, detail: "iPhone saved \(names.count) chunks"))
            self.trackedDone.formUnion(names)
            self.publish(session: session, starting: false)
        }
    }
}

/// The copy's progress for the watch screen.
@MainActor
final class SyncProgress: ObservableObject {
    static let shared = SyncProgress()
    @Published private(set) var total = 0
    @Published private(set) var done = 0
    @Published private(set) var reachable = true
    /// Only shown once the wearer has tapped Send (the charger copy runs quietly).
    @Published private(set) var shown = false

    func update(total: Int, done: Int, reachable: Bool, starting: Bool) {
        self.total = total
        self.done = done
        self.reachable = reachable
        if starting { shown = true }
    }

    var text: String? {
        guard shown else { return nil }
        if total == 0 { return "Nothing new to copy." }
        if done >= total { return "All copied." }
        let line = "\(done) of \(total) copied"
        return reachable ? line + "." : line + ". Your iPhone isn't in range: it carries on when the iPhone is back."
    }
}
