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

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Queues every chunk that isn't already on its way, plus a copy of the log.
    func sendAll(reason: String) {
        queue.async {
            let session = WCSession.default
            guard session.activationState == .activated else { return }
            let store = ChunkStore.shared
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
            // The log is small: send a fresh copy each time.
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("test-log-\(Int(Date().timeIntervalSince1970)).jsonl")
            if (try? FileManager.default.copyItem(at: EventLog.shared.fileURL, to: copy)) != nil {
                session.transferFile(copy, metadata: ["kind": "log"])
            }
            EventLog.shared.add(LogEvent(kind: .sync, detail: "\(reason): queued \(sent) chunks"))
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}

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
        guard let saved = userInfo["saved"] as? [String] else { return }
        let names = saved.filter { ChunkName.parse($0) != nil }
        let keeps = saved.filter(ChunkStore.isKeepName)
        queue.async {
            ChunkStore.shared.delete(names)
            ChunkStore.shared.markKeepsSent(keeps)  // still protects its audio until that's sent too
            EventLog.shared.add(LogEvent(kind: .sync, detail: "iPhone saved \(names.count) chunks"))
        }
    }
}
