import CryptoKit
import Foundation

/// Turns the recordings that builds 13 to 15 locked (".dbk2" files on the NAS) into plain
/// files with readable names, using the key still on this iPhone.
///
/// One file at a time: fetch, open, upload the plain copy, check the NAS has all of it,
/// and only then remove the locked one. So a run that stops partway (unplugged, NAS away,
/// app closed) leaves every recording readable and simply carries on next time. A locked
/// file that won't open is left where it is. The key is deleted only after a full pass
/// finds nothing locked and nothing that failed to open.
@MainActor
final class LockedConverter: ObservableObject {
    static let shared = LockedConverter()

    @Published private(set) var running = false
    /// Files converted and found in this run; the home screen shows these only for a long run.
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    /// Locked files that couldn't be opened, so they were left as they are.
    @Published private(set) var unreadable = 0

    private var nas: NASUploader { NASUploader.shared }

    /// Every locked file on the NAS: day folders, context/ and places/<day>/.
    func lockedFiles(_ dest: NASUploader.Destination) async throws -> [String] {
        var out: [String] = []
        for entry in try await nas.list("") where entry.name.hasSuffix("/") {
            let folder = entry.name
            if folder == "places/" {
                for day in try await nas.list(folder) where day.name.hasSuffix("/") && day.name != folder {
                    out += try await nas.list(folder + day.name).filter { $0.name.hasSuffix(".dbk2") }
                        .map { folder + day.name + $0.name }
                }
            } else if folder == "context/" || folder.range(of: #"^\d{4}-\d{2}-\d{2}/$"#, options: .regularExpression) != nil {
                out += try await nas.list(folder).filter { $0.name.hasSuffix(".dbk2") }.map { folder + $0.name }
            }
        }
        return out.sorted()
    }

    /// Converts what it can. Returns true when nothing locked is left.
    @discardableResult
    func run(_ dest: NASUploader.Destination) async -> Bool {
        guard !running else { return false }
        running = true
        defer { running = false }
        let locked: [String]
        do { locked = try await lockedFiles(dest) } catch { return false }
        done = 0
        total = locked.count
        unreadable = 0
        if locked.isEmpty {
            RecordingKey.delete()  // nothing is locked to it any more
            return true
        }
        guard let key = RecordingKey.existing() else {
            unreadable = locked.count
            return false
        }
        for path in locked {
            let name = String(path.split(separator: "/").last ?? "").replacingOccurrences(of: ".dbk2", with: "")
            let blob: Data
            do {
                blob = try await nas.fetch(path)
            } catch {
                nas.status = "Converting older recordings stopped: \(error.localizedDescription)"
                return false
            }
            guard let plain = try? NASLibrary.open(blob, name: name, with: key) else {
                unreadable += 1  // won't open: leave it exactly as it is
                continue
            }
            guard let target = NASName.plainPath(forLocked: path) else { continue }
            do {
                var folder = ""
                for part in target.split(separator: "/").dropLast() {
                    folder += (folder.isEmpty ? "" : "/") + part
                    try await nas.makeFolder(folder, dest)
                }
                try await nas.put(plain, path: target, dest)  // checks the NAS has every byte
                try await nas.delete(path, dest)
                done += 1
            } catch {
                nas.status = "Converting older recordings stopped: \(error.localizedDescription)"
                return false
            }
        }
        if unreadable == 0 {
            RecordingKey.delete()
            nas.status = "Older recordings on your NAS are now normal audio files"
            return true
        }
        nas.status = "\(unreadable) older locked file(s) on your NAS couldn't be opened, so they were left as they are"
        return false
    }

    // MARK: the update test only

    /// Locks a file the way builds 13 to 15 did (X25519 + HKDF-SHA256 + AES-256-GCM).
    nonisolated static func seal(_ data: Data, name: String, to recipient: Data) throws -> Data {
        let pub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipient)
        let eph = Curve25519.KeyAgreement.PrivateKey()
        let ephPub = eph.publicKey.rawRepresentation
        let shared = try eph.sharedSecretFromKeyAgreement(with: pub)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephPub + recipient,
                                                 sharedInfo: Data("daybook-audio-v1|\(name)".utf8),
                                                 outputByteCount: 32)
        let box = try AES.GCM.seal(data, using: key, nonce: AES.GCM.Nonce(), authenticating: Data(name.utf8))
        return Data("DBK2".utf8) + ephPub + box.nonce.withUnsafeBytes { Data($0) } + box.ciphertext + box.tag
    }

    /// The update test (-DaybookSeedLocked): puts the waiting recordings and day context on
    /// the stand-in NAS locked, as build 15 would have, plus one file that won't open.
    func seedLockedForTest(from folder: URL) async throws {
        let key = try RecordingKey.loadOrCreate()
        let dest = try nas.destination()
        let fm = FileManager.default
        for name in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
            guard let chunk = ChunkName.parse(name) else { continue }
            let utcDay = ISO8601DateFormatter.string(from: chunk.start, timeZone: TimeZone(identifier: "UTC")!,
                                                     formatOptions: [.withFullDate])
            let sealed = try Self.seal(try Data(contentsOf: folder.appendingPathComponent(name)), name: name,
                                       to: key.publicKey.rawRepresentation)
            try await nas.makeFolder(utcDay, dest)
            try await nas.put(sealed, path: "\(utcDay)/\(name).dbk2", dest)
            try fm.removeItem(at: folder.appendingPathComponent(name))
        }
        let ctx = "context-2027-01-14.json"
        try await nas.makeFolder("context", dest)
        try await nas.put(try Self.seal(Data(#"{"calendar":[],"workouts":[],"photos":[]}"#.utf8), name: ctx,
                                        to: key.publicKey.rawRepresentation), path: "context/\(ctx).dbk2", dest)
        // Locked to some other key: it can never open here, so it must be left alone.
        let stray = "daybook-20270114T120000Z-0099.m4a"
        try await nas.makeFolder("2027-01-14", dest)
        try await nas.put(try Self.seal(Data("not audio".utf8), name: stray,
                                        to: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation),
                          path: "2027-01-14/\(stray).dbk2", dest)
    }
}
