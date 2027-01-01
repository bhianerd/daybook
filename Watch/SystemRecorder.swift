import AVFoundation
import Foundation

/// The comparison engine: AVAudioRecorder with the system's AAC encoder, a new
/// file every batch. It can't skip silence, and starting each new file means
/// calling record() again, which watchOS may refuse in the background. The
/// log records every attempt, so the battery test shows whether it holds up.
final class SystemRecorder: NSObject, AVAudioRecorderDelegate {
    var onRotate: ((_ finished: URL?, _ seconds: Double, _ ok: Bool, _ error: String?) -> Void)?

    private let store: ChunkStore
    private let queue = DispatchQueue(label: "daybook.recorder", qos: .utility)
    private var recorder: AVAudioRecorder?
    /// The open file (a "rec-" name) and the chunk name it gets once closed.
    private var current: URL?
    private var final: URL?
    private var startedAt: Date?
    private var timer: DispatchSourceTimer?
    private var bitRate = 24_000

    init(store: ChunkStore) { self.store = store }

    func start(batchSeconds: Double, bitRate: Int) throws {
        self.bitRate = bitRate
        try queue.sync { try beginFile() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + batchSeconds, repeating: batchSeconds, leeway: .seconds(2))
        t.setEventHandler { [weak self] in self?.rotate() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.sync { _ = finishFile() }
    }

    private func beginFile() throws {
        let start = Date()
        let finalURL = store.newChunkURL(start: start)
        let url = store.recordingURL(for: finalURL)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        let r = try AVAudioRecorder(url: url, settings: settings)
        r.delegate = self
        guard r.record() else { throw CaptureError.noInput }
        recorder = r
        current = url
        final = finalURL
        startedAt = start
    }

    /// Closes the open file and gives it its chunk name, so only finished files are
    /// ever listed or sent to the iPhone.
    @discardableResult
    private func finishFile(keep: Bool = true) -> (URL, Double)? {
        guard let r = recorder, let url = current, let finalURL = final, let s = startedAt else { return nil }
        r.stop()
        recorder = nil
        current = nil
        final = nil
        startedAt = nil
        guard keep else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        store.publish(recording: url, as: finalURL)
        return (finalURL, Date().timeIntervalSince(s))
    }

    /// For "delete the last 10 minutes" and "delete all": throws away the open file
    /// and starts a fresh one, so the deleted minutes don't come back when it closes.
    func discardCurrentFile() {
        queue.sync {
            guard recorder != nil else { return }
            finishFile(keep: false)
            do { try beginFile() } catch {
                timer?.cancel()
                timer = nil
                onRotate?(nil, 0, false, error.localizedDescription)
            }
        }
    }

    /// Closes the current file now and starts the next one (for "Send to iPhone").
    func rotateNow() {
        queue.sync { rotate() }
    }

    private func rotate() {
        let finished = finishFile()
        do {
            try beginFile()
            onRotate?(finished?.0, finished?.1 ?? 0, true, nil)
        } catch {
            onRotate?(finished?.0, finished?.1 ?? 0, false, error.localizedDescription)
            timer?.cancel()
            timer = nil
        }
    }
}
