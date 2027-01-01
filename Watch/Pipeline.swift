import Foundation

/// Speech gate plus batching, on one serial queue. Windows go in; finished
/// batches come out to `onBatch`, ready to encode and write.
final class Pipeline: @unchecked Sendable {
    var onBatch: ((AudioWindow) -> Void)?
    /// Called when the gate opens or closes (speech mode only).
    var onSpeechChange: ((Bool) -> Void)?

    private let queue = DispatchQueue(label: "daybook.pipeline", qos: .userInitiated)
    private var gate = SpeechGate<AudioWindow>()
    private var batches = BatchBuffer(batchSeconds: 90)
    private var mode = RecorderSettings.Mode.speech
    private var wasOpen = false

    func configure(mode: RecorderSettings.Mode, batchSeconds: Double) {
        queue.sync {
            self.mode = mode
            gate = SpeechGate<AudioWindow>()
            batches = BatchBuffer(batchSeconds: batchSeconds)
            wasOpen = false
        }
    }

    func feed(_ window: AudioWindow, rms: Float) {
        queue.async { self.process(window, rms: rms) }
    }

    /// Hands back the batch held in memory right now, without stopping anything: the
    /// speech gate keeps its state and the next window starts a new batch, so there's no
    /// gap. For "Send to iPhone", which saves the latest audio before sending.
    func flushNow() -> AudioWindow? {
        queue.sync { batches.flush() }
    }

    /// Hands back what's held in memory as a final batch (on pause), or drops it.
    func finish(keep: Bool) {
        queue.sync {
            gate.reset()
            if let last = batches.flush(), keep { onBatch?(last) }
            if wasOpen { wasOpen = false; onSpeechChange?(false) }
        }
    }

    private func process(_ window: AudioWindow, rms: Float) {
        let keep: [AudioWindow]
        switch mode {
        case .listen:
            return
        case .gateOnly:
            _ = gate.feed(rms: rms, payload: window)
            if gate.isOpen != wasOpen {
                wasOpen = gate.isOpen
                onSpeechChange?(wasOpen)
            }
            return
        case .all, .speech:
            break
        }
        if mode == .speech {
            keep = gate.feed(rms: rms, payload: window)
            if gate.isOpen != wasOpen {
                wasOpen = gate.isOpen
                onSpeechChange?(wasOpen)
            }
        } else {
            keep = [window]
        }
        for w in keep {
            for batch in batches.append(w) { onBatch?(batch) }
        }
        // A stretch of speech just ended: write it now rather than waiting.
        if mode == .speech, !gate.isOpen, let last = batches.flush() {
            onBatch?(last)
        }
    }
}
