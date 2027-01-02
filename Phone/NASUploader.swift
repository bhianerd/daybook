import BackgroundTasks
import CryptoKit
import Foundation
import Security
import UIKit

/// Moves recordings from this iPhone straight to the NAS, while it's charging.
///
/// Each file is sealed to the iPhone's own recording key before it leaves the phone
/// (X25519 + HKDF-SHA256 + AES-256-GCM, the ".dbk2" format the PC pipeline opens), so
/// the NAS and the network only ever hold ciphertext. The NAS needs nothing from the PC:
/// the PC gets the key later, once, with a pairing code (RecordingKey).
/// Upload is WebDAV (Synology's WebDAV Server), normally over Tailscale. A local copy
/// is deleted only after the NAS reports the uploaded file at its full size.
@MainActor
final class NASUploader: ObservableObject {
    static let shared = NASUploader()
    static let taskID = "com.abhikamboji.daybook.nasupload"

    struct Settings: Codable, Equatable {
        var baseURL: String = ""  // e.g. http://my-nas.tailnet-name.ts.net:5005/daybook
        var username: String = ""
    }

    @Published var settings: Settings {
        didSet {
            save()
            // A new address or user name hasn't been checked yet.
            if settings != oldValue { signIn = nil; credentialRevision += 1 }
            refreshState()
        }
    }
    /// The recording key's code, for checking the PC got the same key when paired.
    @Published private(set) var fingerprint: String?
    @Published private(set) var keyError: String?
    /// Whether the PC took its copy of the key (the pairing file was written, then deleted by
    /// `daybook pair`): a second copy that survives losing the iPhone.
    @Published private(set) var pcPaired = UserDefaults.standard.bool(forKey: "nas.pcPaired")
    /// Shown once after "Pair your PC": the one-time code to type on the PC.
    @Published private(set) var pairingCode: String?
    /// What the last upload or pairing did; empty until one has run.
    @Published private(set) var status = ""
    /// Bumped whenever the address, user name or password changes, so an answer that
    /// comes back for the old ones isn't shown as the result for the new ones.
    private var credentialRevision = 0
    @Published private(set) var lastUpload: Date?
    @Published private(set) var busy = false
    /// The headline state for the main screen. Only sign-in checks and setup steps change
    /// it, never an automatic upload attempt.
    @Published private(set) var state = NASStatus()
    /// Recordings this iPhone has sent to the NAS (the NAS confirmed each one), all time.
    @Published private(set) var sentCount = UserDefaults.standard.integer(forKey: "nas.sentCount")

    /// The last sign-in check, saved so it survives the app closing.
    private var signIn: NASStatus.SignIn? {
        get {
            guard let d = UserDefaults.standard.data(forKey: "nas.signIn") else { return nil }
            return try? JSONDecoder().decode(NASStatus.SignIn.self, from: d)
        }
        set {
            if let newValue { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "nas.signIn") }
            else { UserDefaults.standard.removeObject(forKey: "nas.signIn") }
        }
    }

    func refreshState() {
        var s = NASStatus()
        s.hasAddress = !trimmedURL.isEmpty
        s.hasUser = !settings.username.trimmingCharacters(in: .whitespaces).isEmpty
        s.hasPassword = hasPassword
        s.signIn = signIn
        s.keyReady = publicKey != nil
        s.keyError = keyError
        s.keySynced = publicKey != nil && RecordingKey.isSynchronizable()
        state = s
    }

    /// The recording key's public half: all an upload needs (the private half stays in the keychain).
    private var publicKey: Data? {
        get { UserDefaults.standard.data(forKey: "nas.recordingPublicKey") }
        set { UserDefaults.standard.set(newValue, forKey: "nas.recordingPublicKey") }
    }

    private init() {
        // iPhone UI test: start from a clean NAS setup (-DaybookResetNAS YES).
        if UserDefaults.standard.bool(forKey: "DaybookResetNAS") {
            for k in ["nas.settings", "nas.publicKey", "nas.keyURL", "nas.recordingPublicKey", "nas.signIn",
                      "nas.checkedAt", "nas.sentCount", "nas.lastUpload", "nas.pcPaired", "nas.pairingPending", "key.backupChecked"] {
                UserDefaults.standard.removeObject(forKey: k)
            }
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: "daybook.nas", kSecAttrAccount as String: "webdav"] as CFDictionary)
        }
        if let d = UserDefaults.standard.data(forKey: "nas.settings"),
           let s = try? JSONDecoder().decode(Settings.self, from: d) {
            settings = s
        } else {
            settings = Settings()
        }
        // Builds before 0.10.1 waited for a key from the PC. Nothing was ever locked to one
        // on this iPhone unless it was confirmed, and the iPhone's own key replaces it.
        UserDefaults.standard.removeObject(forKey: "nas.publicKey")
        UserDefaults.standard.removeObject(forKey: "nas.keyURL")
        if let pk = publicKey { fingerprint = Self.fingerprint(of: pk) }
        lastUpload = UserDefaults.standard.object(forKey: "nas.lastUpload") as? Date
        sentCount = UserDefaults.standard.integer(forKey: "nas.sentCount")  // after the test reset above
        pcPaired = UserDefaults.standard.bool(forKey: "nas.pcPaired")
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshState()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "nas.settings")
    }

    private var trimmedURL: String { settings.baseURL.trimmingCharacters(in: .whitespaces) }

    /// Address, user name, password and the recording key saved: uploads can run.
    var isSetUp: Bool {
        publicKey != nil && !trimmedURL.isEmpty && hasPassword
            && !settings.username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Makes (or finds) the recording key and keeps its public half for uploads. Called
    /// before anything is sealed; a failure blocks uploads and shows on screen.
    @discardableResult
    func ensureKey() -> Bool {
        do {
            let key = try RecordingKey.loadOrCreate()
            let pub = key.publicKey.rawRepresentation
            if publicKey != pub { publicKey = pub }
            fingerprint = Self.fingerprint(of: pub)
            keyError = nil
            refreshState()
            return true
        } catch {
            keyError = error.localizedDescription
            refreshState()
            return false
        }
    }

    var onCharger: Bool { [.charging, .full].contains(UIDevice.current.batteryState) }

    // MARK: password (Keychain, this device only)

    /// Saves the password in this iPhone's keychain. Returns the keychain's error, or nil.
    @discardableResult
    func setPassword(_ password: String) -> OSStatus? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "daybook.nas", kSecAttrAccount as String: "webdav"]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(password.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let result = SecItemAdd(add as CFDictionary, nil)
        signIn = nil
        credentialRevision += 1
        refreshState()
        return result == errSecSuccess ? nil : result
    }

    /// Checks the address, user name and password by themselves: asks the NAS for the
    /// daybook folder (WebDAV PROPFIND). The
    /// result stays on the main screen until the next check.
    func checkSignIn() async {
        guard !trimmedURL.isEmpty, hasPassword else { refreshState(); return }
        ensureKey()
        let revision = credentialRevision
        func record(_ result: NASStatus.SignIn) {
            guard revision == credentialRevision else { return }  // the settings changed meanwhile
            signIn = result
        }
        do {
            let (_, resp) = try await request("PROPFIND", path: "", headers: ["Depth": "0"])
            guard [200, 207].contains(resp.statusCode) else {
                record(.failed(NASStatus.reason(httpStatus: resp.statusCode)))
                refreshState()
                return
            }
            record(.ok)
            await checkPairing()
        } catch NASError.auth {
            record(.failed(NASStatus.reason(httpStatus: 401)))
        } catch NASError.badURL {
            record(.failed("the NAS address doesn't look right"))
        } catch {
            record(.failed(NASStatus.reason(httpStatus: nil, networkError: error.localizedDescription)))
        }
        UserDefaults.standard.set(Date(), forKey: "nas.checkedAt")
        refreshState()
    }

    var hasPassword: Bool { password() != nil }

    private func password() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "daybook.nas", kSecAttrAccount as String: "webdav",
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    // MARK: pairing the PC

    /// Writes the recording key to the NAS locked with a new one-time code, and shows the
    /// code. On the PC, `daybook pair CODE` reads it, keeps the key and deletes the file.
    func pairPC() async {
        guard let key = RecordingKey.existing() else { status = "The recording key isn't set up yet."; return }
        busy = true
        defer { busy = false }
        let code = RecordingKey.newPairingCode()
        pairingCode = nil  // an older code stops matching once the file is replaced
        do {
            let file = try RecordingKey.pairingFile(key: key, code: code)
            try await put(file, path: RecordingKey.pairingFileName, try destination())
            pairingCode = code
            UserDefaults.standard.set(true, forKey: "nas.pairingPending")
            status = "On your PC, run: daybook pair \(code)"
        } catch {
            status = "Couldn't write the pairing file: \(error.localizedDescription)"
        }
    }

    nonisolated static func fingerprint(of key: Data) -> String {
        let hex = SHA256.hash(data: key).map { String(format: "%02X", $0) }.joined().prefix(12)
        return stride(from: 0, to: 12, by: 4).map { i in
            String(hex[hex.index(hex.startIndex, offsetBy: i)..<hex.index(hex.startIndex, offsetBy: i + 4)])
        }.joined(separator: "-")
    }

    // MARK: sealing (matches daybook/vault.py seal_bytes / open_sealed)

    static func seal(_ data: Data, name: String, to recipient: Data) throws -> Data {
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

    // MARK: upload

    /// Where one upload run goes, fixed when it starts so edits apply only to the next run.
    struct Destination { var base: URL; var auth: String; var recipient: Data }

    private func destination(recipient: Data = Data()) throws -> Destination {
        guard var base = URL(string: trimmedURL) else { throw NASError.badURL }
        if !base.path.hasSuffix("/") { base.appendPathComponent("") }
        let cred = Data("\(settings.username):\(password() ?? "")".utf8).base64EncodedString()
        return Destination(base: base, auth: "Basic \(cred)", recipient: recipient)
    }

    /// Uploads every recording and keep mark waiting in `folder`, then deletes the local
    /// copies the NAS confirmed. Returns how many recordings went up.
    @discardableResult
    func uploadAll(from folder: URL, manual: Bool = false) async -> Int {
        // Not set up yet: leave the screen as it is (the sign-in result stays on show).
        guard isSetUp, ensureKey(), let recipient = publicKey,
              let dest = try? destination(recipient: recipient) else { return 0 }
        guard manual || onCharger else { status = "Waiting for the charger"; return 0 }
        guard !busy else { return 0 }
        busy = true
        defer { busy = false }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        var sent = 0, failed = 0
        var reachedNAS = false  // only a write the NAS accepted says the sign-in works
        let revision = credentialRevision
        let dayFormat = DateFormatter()
        dayFormat.dateFormat = "yyyy-MM-dd"
        for name in names {
            // Automatic uploads are for the charger only: stop if it's unplugged mid-run.
            if !manual && !onCharger { status = "Paused: off the charger"; failed += 1; break }
            let local = folder.appendingPathComponent(name)
            do {
                if let chunk = ChunkName.parse(name) {
                    let sealed = try Self.seal(try Data(contentsOf: local), name: name, to: dest.recipient)
                    let day = dayFormat.string(from: chunk.start)
                    try await makeFolder(day, dest)
                    try await put(sealed, path: "\(day)/\(name).dbk2", dest)
                    reachedNAS = true
                    // Kept on the iPhone for a week in Uploaded/ (so it can still be played
                    // right away), then deleted; the NAS copy is the one that counts.
                    try PhoneInbox.keepAfterUpload(local, name: name)
                    sent += 1
                    sentCount += 1
                    UserDefaults.standard.set(sentCount, forKey: "nas.sentCount")
                } else if name.range(of: DayContext.pattern, options: .regularExpression) != nil {
                    let sealed = try Self.seal(try Data(contentsOf: local), name: name, to: dest.recipient)
                    try await makeFolder("context", dest)
                    try await put(sealed, path: "context/\(name).dbk2", dest)
                    reachedNAS = true
                    try fm.removeItem(at: local)
                } else if let arrived = PlaceFile.arrival(name) {
                    let sealed = try Self.seal(try Data(contentsOf: local), name: name, to: dest.recipient)
                    let day = dayFormat.string(from: arrived)
                    try await makeFolder("places", dest)
                    try await makeFolder("places/\(day)", dest)
                    try await put(sealed, path: "places/\(day)/\(name).dbk2", dest)
                    reachedNAS = true
                    try fm.removeItem(at: local)
                } else if name.range(of: #"^keep-\d{8}T\d{6}Z\.json$"#, options: .regularExpression) != nil {
                    try await makeFolder("keeps", dest)
                    try await put(try Data(contentsOf: local), path: "keeps/\(name)", dest)
                    reachedNAS = true
                    try fm.removeItem(at: local)
                }
            } catch {
                failed += 1
                status = "Upload stopped: \(error.localizedDescription)"
                if case NASError.auth = error, revision == credentialRevision { signIn = .failed(NASStatus.reason(httpStatus: 401)); refreshState() }
                break  // try again next time rather than hammering a NAS that's away
            }
        }
        if failed == 0 {
            if reachedNAS, revision == credentialRevision, signIn != .ok { signIn = .ok; refreshState() }
            lastUpload = Date()
            UserDefaults.standard.set(lastUpload, forKey: "nas.lastUpload")
            status = sent > 0 ? "Sent \(sent) recording(s) to the NAS" : "Nothing waiting"
        }
        return sent
    }

    /// After Pair your PC: once the PC has deleted the pairing file, it has the key.
    func checkPairing() async {
        guard UserDefaults.standard.bool(forKey: "nas.pairingPending"),
              let (_, resp) = try? await request("HEAD", path: RecordingKey.pairingFileName) else { return }
        if resp.statusCode == 404 {
            pcPaired = true
            UserDefaults.standard.set(true, forKey: "nas.pcPaired")
            UserDefaults.standard.removeObject(forKey: "nas.pairingPending")
        }
    }

    // MARK: reading back (for NASLibrary)

    /// The entries in a NAS folder ("" is the daybook folder). The folder itself is among
    /// them; callers pick what they want by name.
    func list(_ path: String) async throws -> [PropfindParser.Entry] {
        let (data, resp) = try await request("PROPFIND", path: path, headers: ["Depth": "1"])
        guard [200, 207].contains(resp.statusCode) else { throw NASError.http(resp.statusCode, "listing \(path)") }
        return PropfindParser.parse(data)
    }

    func fetch(_ path: String) async throws -> Data {
        let (data, resp) = try await request("GET", path: path)
        guard resp.statusCode == 200 else { throw NASError.http(resp.statusCode, "fetching a recording") }
        return data
    }

    private func makeFolder(_ path: String, _ dest: Destination) async throws {
        let (_, resp) = try await request("MKCOL", path: path, dest: dest)
        // 201 made it, 405 it's already there.
        guard [201, 405].contains(resp.statusCode) else { throw NASError.http(resp.statusCode, "making \(path)") }
    }

    private func put(_ data: Data, path: String, _ dest: Destination) async throws {
        let (_, resp) = try await request("PUT", path: path, body: data, dest: dest)
        guard [200, 201, 204].contains(resp.statusCode) else { throw NASError.http(resp.statusCode, "uploading") }
        // Only trust the upload once the NAS reports the whole file.
        let (_, head) = try await request("HEAD", path: path, dest: dest)
        let size = Int(head.value(forHTTPHeaderField: "Content-Length") ?? "") ?? -1
        guard head.statusCode == 200, size == data.count else { throw NASError.incomplete }
    }

    private func request(_ method: String, path: String, body: Data? = nil, headers: [String: String] = [:],
                         dest: Destination? = nil) async throws -> (Data, HTTPURLResponse) {
        let d = try dest ?? destination()
        // An empty path is the daybook folder itself (URL(string: "") is nil).
        guard let url = path.isEmpty ? d.base : URL(string: path, relativeTo: d.base) else { throw NASError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = method
        req.httpBody = body
        req.setValue(d.auth, forHTTPHeaderField: "Authorization")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw NASError.badURL }
        if http.statusCode == 401 { throw NASError.auth }
        return (data, http)
    }

    enum NASError: LocalizedError {
        case badURL, auth, incomplete, http(Int, String)
        var errorDescription: String? {
            switch self {
            case .badURL: return "the NAS address doesn't look right"
            case .auth: return "the NAS didn't accept the user name or password"
            case .incomplete: return "the NAS didn't get the whole file"
            case .http(let code, let what): return "the NAS answered \(code) while \(what)"
            }
        }
    }

    // MARK: background (overnight, on the charger)

    static func registerBackgroundTask(folder: URL) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            let work = Task { @MainActor in
                await DayContext.shared.write(to: folder)
                await NASUploader.shared.uploadAll(from: folder)
                task.setTaskCompleted(success: true)
                NASUploader.scheduleBackgroundTask()
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    static func scheduleBackgroundTask() {
        let req = BGProcessingTaskRequest(identifier: taskID)
        req.requiresExternalPower = true
        req.requiresNetworkConnectivity = true
        try? BGTaskScheduler.shared.submit(req)
    }
}
