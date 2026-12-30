import Foundation

/// Chunk files are named `daybook-YYYYMMDDTHHMMSSZ-NNNN.m4a`: the UTC time the
/// audio starts, then a running number. The PC pipeline reads the start time
/// from this name, so keep the two in step.
public enum ChunkName {
    public static let prefix = "daybook-"

    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }

    public static func make(start: Date, index: Int, ext: String = "m4a") -> String {
        "\(prefix)\(formatter().string(from: start))-\(String(format: "%04d", index % 10_000)).\(ext)"
    }

    /// The start time and running number in a chunk name, or nil if it isn't one.
    public static func parse(_ name: String) -> (start: Date, index: Int)? {
        guard name.hasPrefix(prefix) else { return nil }
        let base = name.dropFirst(prefix.count).split(separator: ".").first.map(String.init) ?? ""
        let parts = base.split(separator: "-")
        guard parts.count == 2, let index = Int(parts[1]),
              let date = formatter().date(from: String(parts[0])) else { return nil }
        return (date, index)
    }
}
