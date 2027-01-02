import CryptoKit
import Foundation

/// Lists and plays the recordings on the NAS: plain audio files, plus any an older build
/// locked that haven't been converted yet (opened with the key still on this iPhone).
/// Each is fetched when first played and cached for a week.
@MainActor
final class NASLibrary: ObservableObject {
    static let shared = NASLibrary()
    nonisolated static let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NAS", isDirectory: true)

    struct RemoteClip: Equatable {
        var path: String   // on the NAS, e.g. 2027-01-01/14-05-32_UTC-0600.m4a
        var start: Date
        var bytes: Int     // about seconds * 3,000 at 24 kbps
        var locked: Bool   // a ".dbk2" file from builds 13 to 15
        /// A length estimate from the size, good enough to group and label stretches.
        var seconds: TimeInterval { max(1, Double(bytes - (locked ? 64 : 0)) * 8 / 24_000) }
        /// The name the iPhone uses for it (and its cached copy).
        var name: String { ChunkName.make(start: start, index: 0) }
    }

    @Published private(set) var clips: [RemoteClip] = []
    @Published private(set) var loading = false
    @Published private(set) var problem: String?

    private var nas: NASUploader { NASUploader.shared }

    /// Reads the day folders of the last 30 days (the NAS deletes older audio anyway).
    func refresh() async {
        guard nas.isSetUp, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let days = try await nas.list("").compactMap { entry -> String? in
                let name = entry.name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return name.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? name : nil
            }.sorted().suffix(31)
            var found: [Int: RemoteClip] = [:]  // by start second; a plain copy wins over a locked one
            for day in days {
                for e in try await nas.list(day + "/") {
                    if let start = NASName.parse(day: day, file: e.name) {
                        found[Int(start.timeIntervalSince1970)] = RemoteClip(path: day + "/" + e.name, start: start,
                                                                             bytes: e.bytes, locked: false)
                    } else if e.name.hasSuffix(".m4a.dbk2"), let chunk = ChunkName.parse(String(e.name.dropLast(5))) {
                        let k = Int(chunk.start.timeIntervalSince1970)
                        if found[k] == nil {
                            found[k] = RemoteClip(path: day + "/" + e.name, start: chunk.start, bytes: e.bytes, locked: true)
                        }
                    }
                }
            }
            clips = found.values.sorted { $0.start < $1.start }
            problem = nil
        } catch {
            problem = "Couldn't list the recordings on your NAS: \(error.localizedDescription)"
        }
        pruneCache()
    }

    /// A playable file for a NAS clip: from the cache, or fetched and opened now.
    func localFile(for clip: RemoteClip) async throws -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.cacheDir, withIntermediateDirectories: true)
        let out = Self.cacheDir.appendingPathComponent(clip.name)
        if fm.fileExists(atPath: out.path) { return out }
        var audio = try await nas.fetch(clip.path)
        if clip.locked {
            guard let key = RecordingKey.existing() else { throw LibraryError.noKey }
            let lockedName = String(clip.path.split(separator: "/").last ?? "").replacingOccurrences(of: ".dbk2", with: "")
            audio = try Self.open(audio, name: lockedName, with: key)
        }
        try audio.write(to: out, options: .atomic)
        return out
    }

    enum LibraryError: LocalizedError {
        case noKey, notSealed
        var errorDescription: String? {
            switch self {
            case .noKey: return "it was locked by an older build and this iPhone no longer has its key"
            case .notSealed: return "the file on the NAS isn't a Daybook recording"
            }
        }
    }

    /// Opens a ".dbk2" file: DBK2, the sender's one-time public key (32), nonce (12),
    /// ciphertext and tag (16). Matches LockedConverter.seal and daybook/vault.py open_sealed.
    nonisolated static func open(_ blob: Data, name: String, with key: Curve25519.KeyAgreement.PrivateKey) throws -> Data {
        guard blob.count >= 4 + 32 + 12 + 16, blob.prefix(4) == Data("DBK2".utf8) else { throw LibraryError.notSealed }
        let b = [UInt8](blob)
        let ephPub = Data(b[4..<36])
        let nonce = try AES.GCM.Nonce(data: Data(b[36..<48]))
        let ct = Data(b[48..<(b.count - 16)]), tag = Data(b[(b.count - 16)...])
        let recipient = key.publicKey.rawRepresentation
        let shared = try key.sharedSecretFromKeyAgreement(with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephPub))
        let sym = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephPub + recipient,
                                                 sharedInfo: Data("daybook-audio-v1|\(name)".utf8), outputByteCount: 32)
        return try AES.GCM.open(AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag), using: sym,
                                authenticating: Data(name.utf8))
    }

    /// Opened copies are kept a week, like the iPhone's own copies.
    private func pruneCache() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        for n in (try? fm.contentsOfDirectory(atPath: Self.cacheDir.path)) ?? [] {
            let url = Self.cacheDir.appendingPathComponent(n)
            if let d = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, d < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}

/// Reads a WebDAV PROPFIND answer: each entry's last path part and size.
final class PropfindParser: NSObject, XMLParserDelegate {
    struct Entry { var name: String; var bytes: Int }
    private(set) var entries: [Entry] = []
    private var href = "", length = "", text = "", inResponse = false

    static func parse(_ data: Data) -> [Entry] {
        let p = PropfindParser()
        let x = XMLParser(data: data)
        x.shouldProcessNamespaces = true
        x.delegate = p
        x.parse()
        return p.entries
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        text = ""
        if name == "response" { inResponse = true; href = ""; length = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "href": href = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "getcontentlength": length = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "response":
            let path = href.removingPercentEncoding ?? href
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            let last = trimmed.split(separator: "/").last.map(String.init) ?? ""
            entries.append(Entry(name: path.hasSuffix("/") ? last + "/" : last, bytes: Int(length) ?? 0))
            inResponse = false
        default: break
        }
    }
}
