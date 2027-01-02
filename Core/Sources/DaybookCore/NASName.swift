import Foundation

/// Where a recording goes on the NAS: a folder for the local day and a readable name with
/// the exact start time, such as `2027-01-01/14-05-32_UTC-0600.m4a`. The UTC offset makes
/// the time exact wherever the iPhone was, so the PC pipeline can line recordings up with
/// the journal and the 30-day delete. Plain audio: it plays on any device that can open
/// the NAS folder.
public enum NASName {
    public struct Path: Equatable, Sendable {
        public var day: String   // yyyy-MM-dd, local
        public var file: String  // HH-mm-ss_UTC±hhmm.m4a
        public var full: String { "\(day)/\(file)" }
    }

    public static func path(start: Date, timeZone: TimeZone = .current, ext: String = "m4a") -> Path {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: start)
        f.dateFormat = "HH-mm-ss"
        let secs = timeZone.secondsFromGMT(for: start)
        let sign = secs < 0 ? "-" : "+"
        let offset = String(format: "%@%02d%02d", sign, abs(secs) / 3600, (abs(secs) % 3600) / 60)
        return Path(day: day, file: "\(f.string(from: start))_UTC\(offset).\(ext)")
    }

    private static let pattern = try! NSRegularExpression(
        pattern: #"^(\d{2})-(\d{2})-(\d{2})_UTC([+-])(\d{2})(\d{2})(?:_\d+)?\.m4a$"#)

    /// The exact start of a recording from its folder and name, or nil if it isn't one.
    public static func parse(day: String, file: String) -> Date? {
        let ns = file as NSString
        guard let m = pattern.firstMatch(in: file, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String { ns.substring(with: m.range(at: i)) }
        guard let h = Int(g(1)), let mi = Int(g(2)), let s = Int(g(3)),
              let oh = Int(g(5)), let om = Int(g(6)) else { return nil }
        let offset = (oh * 3600 + om * 60) * (g(4) == "-" ? -1 : 1)
        guard let tz = TimeZone(secondsFromGMT: offset) else { return nil }
        var c = DateComponents()
        let d = day.split(separator: "-").compactMap { Int($0) }
        guard d.count == 3 else { return nil }
        c.year = d[0]; c.month = d[1]; c.day = d[2]; c.hour = h; c.minute = mi; c.second = s
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        return cal.date(from: c)
    }

    /// The NAS path for a file that used to be uploaded locked (`….dbk2`), now plain.
    /// Recordings move to the new readable name; places and day context keep theirs.
    public static func plainPath(forLocked path: String, timeZone: TimeZone = .current) -> String? {
        guard path.hasSuffix(".dbk2") else { return nil }
        let unlocked = String(path.dropLast(".dbk2".count))
        let name = unlocked.split(separator: "/").last.map(String.init) ?? unlocked
        if let chunk = ChunkName.parse(name) { return Self.path(start: chunk.start, timeZone: timeZone).full }
        return unlocked
    }
}
