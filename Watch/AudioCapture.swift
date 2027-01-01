import AVFoundation
import Foundation

/// Something that produces half-second windows of 16 kHz mono audio.
protocol AudioCapture: AnyObject {
    /// Called on the capture's own queue with each window and its loudness.
    var onWindow: ((AudioWindow, Float) -> Void)? { get set }
    /// Called when audio stopped arriving for a while.
    var onGap: ((TimeInterval) -> Void)? { get set }
    func start() throws
    func stop()
}

enum CaptureError: LocalizedError {
    case noInput
    case converter

    var errorDescription: String? {
        switch self {
        case .noInput: return "The microphone isn't available."
        case .converter: return "Couldn't set up audio conversion."
        }
    }
}

/// AVAudioEngine tap. The engine runs without stopping for as long as we
/// record: watchOS won't let a backgrounded app start the mic again, so
/// chunking happens in memory (BatchBuffer), never by restarting the mic.
final class EngineCapture: AudioCapture {
    var onWindow: ((AudioWindow, Float) -> Void)?
    var onGap: ((TimeInterval) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "daybook.capture", qos: .userInitiated)
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                          channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var pending: [Int16] = []
    private var clock: Date?
    private var gaps = GapDetector(tolerance: 2)
    private let windowFrames = 8_000   // 0.5 s at 16 kHz

    func start() throws {
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw CaptureError.noInput }
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw CaptureError.converter }
        self.converter = converter
        queue.sync { pending.removeAll(); clock = nil; gaps.reset() }
        // A large buffer means fewer wake-ups. The system may hand us smaller ones.
        let frames = AVAudioFrameCount(inFormat.sampleRate * 0.5)
        input.installTap(onBus: 0, bufferSize: frames, format: inFormat) { [weak self] buffer, _ in
            let arrived = Date()
            guard let self else { return }
            self.queue.async { self.handle(buffer, arrived: arrived) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        queue.sync { pending.removeAll(); clock = nil }
    }

    var isRunning: Bool { engine.isRunning }

    private func handle(_ buffer: AVAudioPCMBuffer, arrived: Date) {
        guard let converter, buffer.frameLength > 0 else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let bufferStart = arrived.addingTimeInterval(-duration)
        if let gap = gaps.observe(start: bufferStart, duration: duration) {
            onGap?(gap)
            // Audio before and after a gap isn't continuous: restart the clock.
            pending.removeAll()
            clock = nil
        }
        if clock == nil { clock = bufferStart }

        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * outFormat.sampleRate / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        _ = converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = out.int16ChannelData?[0] else { return }
        pending.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))

        while pending.count >= windowFrames, let start = clock {
            let samples = Array(pending.prefix(windowFrames))
            pending.removeFirst(windowFrames)
            let window = AudioWindow(start: start, samples: samples)
            clock = window.end
            onWindow?(window, rootMeanSquare(int16: samples))
        }
    }
}

/// Fake microphone for the simulator and UI tests: six seconds of loud noise
/// ("talking"), then six seconds of near silence, over and over.
final class SyntheticCapture: AudioCapture {
    var onWindow: ((AudioWindow, Float) -> Void)?
    var onGap: ((TimeInterval) -> Void)?
    private let queue = DispatchQueue(label: "daybook.synthetic")
    private var timer: DispatchSourceTimer?
    private var tick = 0

    func start() throws {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.emit() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func emit() {
        // Talks 6 s, then quiet 6 s; UI tests can stretch the talking (-DaybookSyntheticTalkSeconds).
        let talkSeconds = UserDefaults.standard.double(forKey: "DaybookSyntheticTalkSeconds")
        let ticks = talkSeconds > 0 ? Int(talkSeconds * 2) : 12
        let talking = (tick / ticks) % 2 == 0
        tick += 1
        let amplitude: Int16 = talking ? 6_000 : 10
        var rng = SystemRandomNumberGenerator()
        let samples = (0..<8_000).map { _ in Int16.random(in: -amplitude...amplitude, using: &rng) }
        let window = AudioWindow(start: Date().addingTimeInterval(-0.5), samples: samples)
        onWindow?(window, rootMeanSquare(int16: samples))
    }
}
