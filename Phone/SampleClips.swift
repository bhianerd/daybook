import AVFoundation
import Foundation

/// For the iPhone UI test only (-DaybookSampleClips YES): writes two 3-second test tones,
/// named like watch chunks, so the Listen screen has something to play. No real audio.
enum SampleClips {
    static func writeIfAsked(to folder: URL) {
        guard UserDefaults.standard.bool(forKey: "DaybookSampleClips") else { return }
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for (i, hz) in [440.0, 660.0].enumerated() {
            let name = ChunkName.make(start: base.addingTimeInterval(Double(i) * 3), index: i)
            let url = folder.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            try? tone(hz: hz, seconds: 3, to: url)
        }
    }

    private static func tone(hz: Double, seconds: Double, to url: URL) throws {
        let rate = 16_000.0
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 24_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let count = AVAudioFrameCount(rate * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
              let ch = buffer.floatChannelData?[0] else { return }
        for n in 0..<Int(count) { ch[n] = Float(0.3 * sin(2 * .pi * hz * Double(n) / rate)) }
        buffer.frameLength = count
        try file.write(from: buffer)
    }
}
