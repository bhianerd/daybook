import AVFoundation
import Foundation

/// Where chunk files and the test log live on the watch, and how chunks get
/// encoded (AAC, 16 kHz mono) and written. Writing happens on a low-priority
/// queue, a whole batch at a time.
final class ChunkStore {
    static let shared = ChunkStore()

    let chunksDir: URL
    let logURL: URL
    private let writeQueue = DispatchQueue(label: "daybook.write", qos: .utility)
    private var nextIndex = 0

    init(root: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
        chunksDir = root.appendingPathComponent("Chunks", isDirectory: true)
        logURL = root.appendingPathComponent("Logs", isDirectory: true).appendingPathComponent("test-log.jsonl")
        try? FileManager.default.createDirectory(at: chunksDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        nextIndex = (chunkNames().compactMap { ChunkName.parse($0)?.index }.max() ?? -1) + 1
        // Leftovers from a write that a crash cut short.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: chunksDir.path)) ?? [] where name.hasPrefix("tmp-") {
            try? FileManager.default.removeItem(at: chunksDir.appendingPathComponent(name))
        }
    }

    func chunkNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: chunksDir.path)) ?? [])
            .filter { ChunkName.parse($0) != nil }
            .sorted()
    }

    func url(for name: String) -> URL { chunksDir.appendingPathComponent(name) }

    func newChunkURL(start: Date) -> URL {
        defer { nextIndex += 1 }
        return url(for: ChunkName.make(start: start, index: nextIndex))
    }

    /// Encodes and writes one batch. Calls back with the file's size, or an error.
    func write(_ batch: AudioWindow, bitRate: Int, completion: @escaping (Result<(URL, Int), Error>) -> Void) {
        let final = newChunkURL(start: batch.start)
        writeQueue.async {
            let temp = self.chunksDir.appendingPathComponent("tmp-" + final.lastPathComponent)
            do {
                try Self.encode(batch, to: temp, bitRate: bitRate)
                try FileManager.default.moveItem(at: temp, to: final)
                let size = (try? FileManager.default.attributesOfItem(atPath: final.path)[.size] as? Int) ?? 0
                completion(.success((final, size)))
            } catch {
                try? FileManager.default.removeItem(at: temp)
                completion(.failure(error))
            }
        }
    }

    private static func encode(_ batch: AudioWindow, to url: URL, bitRate: Int) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: batch.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: false)
        let count = AVAudioFrameCount(batch.samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
              let channel = buffer.int16ChannelData?[0] else { throw CaptureError.converter }
        batch.samples.withUnsafeBufferPointer { src in
            channel.update(from: src.baseAddress!, count: src.count)
        }
        buffer.frameLength = count
        try file.write(from: buffer)
        // The file is finished when `file` goes away at the end of this function.
    }

    func duration(of name: String) -> TimeInterval? {
        guard let f = try? AVAudioFile(forReading: url(for: name)) else { return nil }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    func delete(_ names: [String]) {
        for n in names { try? FileManager.default.removeItem(at: url(for: n)) }
    }

    /// Deletes chunks older than `days` (only ones that never reached the iPhone are still here).
    func prune(olderThanDays days: Int, now: Date = Date()) -> Int {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let old = chunkNames().filter { (ChunkName.parse($0)?.start ?? now) < cutoff }
        delete(old)
        return old.count
    }

    func totalBytes() -> Int {
        chunkNames().reduce(0) { sum, n in
            sum + ((try? FileManager.default.attributesOfItem(atPath: url(for: n).path)[.size] as? Int) ?? 0)
        }
    }
}

/// Appends to the JSON Lines test log. Cheap: one short line per event.
final class EventLog {
    static let shared = EventLog()
    private let queue = DispatchQueue(label: "daybook.log", qos: .utility)
    private let url: URL

    init(url: URL = ChunkStore.shared.logURL) { self.url = url }

    func add(_ event: LogEvent) {
        queue.async {
            let line = Data((event.jsonLine() + "\n").utf8)
            if let handle = try? FileHandle(forWritingTo: self.url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: self.url)
            }
        }
    }

    func events() -> [LogEvent] {
        queue.sync {
            guard let data = try? Data(contentsOf: url) else { return [] }
            return LogEvent.parse(lines: String(decoding: data, as: UTF8.self))
        }
    }

    func clear() {
        queue.async { try? FileManager.default.removeItem(at: self.url) }
    }

    var fileURL: URL { url }
}
