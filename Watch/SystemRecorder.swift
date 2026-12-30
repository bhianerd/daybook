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
    private var current: URL?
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
        let url = store.newChunkURL(start: start)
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
        startedAt = start
    }

    @discardableResult
    private func finishFile() -> (URL, Double)? {
        guard let r = recorder, let url = current, let s = startedAt else { return nil }
        r.stop()
        recorder = nil
        current = nil
        startedAt = nil
        return (url, Date().timeIntervalSince(s))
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
