import CryptoKit
import Foundation

/// Lists and plays the recordings on the NAS. Each file is fetched, opened with the
/// iPhone's recording key (the reverse of NASUploader.seal) and cached for a week.
@MainActor
final class NASLibrary: ObservableObject {
    static let shared = NASLibrary()
    nonisolated static let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NAS", isDirectory: true)

    struct RemoteClip: Equatable {
        var name: String   // daybook-…m4a
        var day: String    // the NAS folder, yyyy-MM-dd
        var bytes: Int     // sealed size; about seconds * 3,000 at 24 kbps
        /// A length estimate from the size, good enough to group and label stretches.
        var seconds: TimeInterval { max(1, Double(bytes - 64) * 8 / 24_000) }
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
            var found: [RemoteClip] = []
            for day in days {
                for e in try await nas.list(day + "/") where e.name.hasSuffix(".m4a.dbk2") {
                    let name = String(e.name.dropLast(".dbk2".count))
                    if ChunkName.parse(name) != nil { found.append(RemoteClip(name: name, day: day, bytes: e.bytes)) }
                }
            }
            clips = found
            problem = nil
            await nas.checkPairing()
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
        guard let key = RecordingKey.existing() else { throw LibraryError.noKey }
        let blob = try await nas.fetch("\(clip.day)/\(clip.name).dbk2")
        let audio = try Self.open(blob, name: clip.name, with: key)
        try audio.write(to: out, options: .atomic)
        return out
    }

    enum LibraryError: LocalizedError {
        case noKey, notSealed
        var errorDescription: String? {
            switch self {
            case .noKey: return "this iPhone doesn't have the recording key"
            case .notSealed: return "the file on the NAS isn't a Daybook recording"
            }
        }
    }

    /// Opens a ".dbk2" file: DBK2, the sender's one-time public key (32), nonce (12),
    /// ciphertext and tag (16). Matches NASUploader.seal and daybook/vault.py open_sealed.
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
