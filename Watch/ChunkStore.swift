import AVFoundation
import Foundation

/// Where chunk files and the test log live on the watch, and how chunks get
/// encoded (AAC, 16 kHz mono) and written. Writing happens on a low-priority
/// queue, a whole batch at a time.
final class ChunkStore {
    static let shared = ChunkStore()

    let chunksDir: URL
    let logURL: URL
    /// "Keep this conversation" marks waiting to go to the iPhone (keep-YYYYMMDDTHHMMSSZ.json).
    let keepsDir: URL
    private let writeQueue = DispatchQueue(label: "daybook.write", qos: .utility)
    private var nextIndex = 0
    /// Deletions the user made: audio from `from` onwards, deleted at `at`. Only touched on writeQueue.
    private var deletions: [(from: Date, at: Date)] = []

    enum WriteError: Error { case deleted }

    init(root: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
        chunksDir = root.appendingPathComponent("Chunks", isDirectory: true)
        logURL = root.appendingPathComponent("Logs", isDirectory: true).appendingPathComponent("test-log.jsonl")
        keepsDir = root.appendingPathComponent("Keeps", isDirectory: true)
        try? FileManager.default.createDirectory(at: keepsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: chunksDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        nextIndex = (chunkNames().compactMap { ChunkName.parse($0)?.index }.max() ?? -1) + 1
        // Leftovers from a write that a crash cut short.
        // ("rec-" files are the system recorder's unfinished files; they can't be played.)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: chunksDir.path)) ?? []
        where name.hasPrefix("tmp-") || name.hasPrefix("rec-") {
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

    /// Where the system recorder writes a file while it's still open. Chunk lists and
    /// transfers skip these; `publish` gives the file its chunk name once it's closed.
    func recordingURL(for final: URL) -> URL {
        chunksDir.appendingPathComponent("rec-" + final.lastPathComponent)
    }

    func publish(recording: URL, as final: URL) {
        writeQueue.sync {
            try? FileManager.default.moveItem(at: recording, to: final)
        }
    }

    /// Encodes and writes one batch. Calls back with the file's size, or an error.
    /// A batch that overlaps a deleted stretch is dropped (`WriteError.deleted`) instead of saved.
    /// `handedOff` is kept for the log only.
    func write(_ batch: AudioWindow, bitRate: Int, handedOff: Date,
               completion: @escaping (Result<(URL, Int), Error>) -> Void) {
        let final = newChunkURL(start: batch.start)
        let end = batch.start.addingTimeInterval(batch.duration)
        writeQueue.async {
            // Dropped if it holds any audio from a deleted stretch (from...at), whenever it was
            // handed off: samples still buffered in the capture at delete time count too.
            let deleted = { self.deletions.contains { $0.at > batch.start && end > $0.from } }
            guard !deleted() else { completion(.failure(WriteError.deleted)); return }
            let temp = self.chunksDir.appendingPathComponent("tmp-" + final.lastPathComponent)
            do {
                try Self.encode(batch, to: temp, bitRate: bitRate)
                // Checked again: this block is the only place files get their final name,
                // and deleteRecent runs on the same queue, so nothing slips between them.
                guard !deleted() else {
                    try? FileManager.default.removeItem(at: temp)
                    completion(.failure(WriteError.deleted))
                    return
                }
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

    /// The user's delete: picks files from the current list and removes them, and records
    /// the deletion so batches still on their way that cover `from...now` are dropped.
    /// Runs on the write queue so it can't interleave with a write. Returns what it deleted.
    func deleteRecent(from: Date, now: Date, pick: ([String]) -> [String]) -> [String] {
        writeQueue.sync {
            deletions.append((from: from, at: now))
            if deletions.count > 20 { deletions.removeFirst(deletions.count - 20) }
            let names = pick(chunkNames())
            delete(names)
            return names
        }
    }

    // MARK: keep marks

    struct KeepMark: Codable { var from: Date; var to: Date; var note: String }

    static func isKeepName(_ name: String) -> Bool {
        name.range(of: #"^keep-\d{8}T\d{6}Z\.json$"#, options: .regularExpression) != nil
    }

    /// Saves a keep mark. The PC pipeline keeps any recording it covers past the 30-day delete.
    @discardableResult
    func writeKeepMark(from: Date, to: Date, now: Date = Date()) throws -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let name = "keep-\(f.string(from: now)).json"
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(KeepMark(from: from, to: to, note: "")).write(to: keepsDir.appendingPathComponent(name), options: .atomic)
        return name
    }

    func keepNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: keepsDir.path)) ?? []).filter(Self.isKeepName).sorted()
    }

    func keepURL(for name: String) -> URL { keepsDir.appendingPathComponent(name) }

    /// Marks the iPhone already has. They stay here too, still protecting their audio from
    /// the 30-day delete, until their time is over and none of that audio is left on the watch.
    var sentKeepsDir: URL { keepsDir.appendingPathComponent("Sent", isDirectory: true) }

    private func sentKeepNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: sentKeepsDir.path)) ?? []).filter(Self.isKeepName).sorted()
    }

    /// Every mark, waiting or sent: both protect the audio they cover.
    func keepMarks() -> [KeepMark] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let urls = keepNames().map(keepURL(for:)) + sentKeepNames().map { sentKeepsDir.appendingPathComponent($0) }
        return urls.compactMap { try? dec.decode(KeepMark.self, from: Data(contentsOf: $0)) }
    }

    /// The iPhone saved these marks: stop sending them, but keep their protection.
    func markKeepsSent(_ names: [String]) {
        try? FileManager.default.createDirectory(at: sentKeepsDir, withIntermediateDirectories: true)
        for n in names where Self.isKeepName(n) {
            let dest = sentKeepsDir.appendingPathComponent(n)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: keepURL(for: n), to: dest)
        }
    }

    func deleteKeeps(_ names: [String]) {
        for n in names where Self.isKeepName(n) { try? FileManager.default.removeItem(at: keepURL(for: n)) }
    }

    /// Deletes chunks older than `days` (only ones that never reached the iPhone are still here),
    /// except ones a keep mark covers.
    func prune(olderThanDays days: Int, now: Date = Date()) -> Int {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let marks = keepMarks()
        let old = chunkNames().filter { name in
            let start = ChunkName.parse(name)?.start ?? now
            let kept = marks.contains { start < $0.to && start.addingTimeInterval(120) > $0.from }
            return start < cutoff && !kept
        }
        delete(old)
        // Drop sent marks whose time is over and whose audio has all left the watch.
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let starts = chunkNames().compactMap { ChunkName.parse($0)?.start }
        for n in sentKeepNames() {
            let url = sentKeepsDir.appendingPathComponent(n)
            guard let m = try? dec.decode(KeepMark.self, from: Data(contentsOf: url)), m.to < now else { continue }
            if !starts.contains(where: { $0 < m.to && $0.addingTimeInterval(120) > m.from }) {
                try? FileManager.default.removeItem(at: url)
            }
        }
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
