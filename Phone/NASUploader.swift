import BackgroundTasks
import CryptoKit
import Foundation
import Security
import UIKit

/// Moves recordings from this iPhone straight to the NAS, while it's charging.
///
/// Each file is sealed to the PC's public key before it leaves the phone (X25519 +
/// HKDF-SHA256 + AES-256-GCM, the ".dbk2" format the PC pipeline opens), so the NAS
/// and the network only ever hold ciphertext and only the PC can open the audio.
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
            if settings != oldValue { signIn = nil }
            refreshState()
        }
    }
    @Published private(set) var fingerprint: String?
    @Published private(set) var status = "Not set up"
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
        s.codeWaiting = pendingFingerprint != nil
        s.keyConfirmed = isSetUp
        state = s
    }

    private var publicKey: Data? {
        get { UserDefaults.standard.data(forKey: "nas.publicKey") }
        set { UserDefaults.standard.set(newValue, forKey: "nas.publicKey") }
    }

    private init() {
        // iPhone UI test: start from a clean NAS setup (-DaybookResetNAS YES).
        if UserDefaults.standard.bool(forKey: "DaybookResetNAS") {
            for k in ["nas.settings", "nas.publicKey", "nas.keyURL", "nas.signIn", "nas.checkedAt", "nas.sentCount", "nas.lastUpload"] {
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
        if let pk = UserDefaults.standard.data(forKey: "nas.publicKey") {
            fingerprint = Self.fingerprint(of: pk)
            status = "Ready"
        }
        lastUpload = UserDefaults.standard.object(forKey: "nas.lastUpload") as? Date
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshState()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "nas.settings")
    }

    /// The NAS folder the confirmed key came from. A key only counts for that folder, so
    /// changing the address means connecting (and checking the code) again.
    private var keyURL: String? {
        get { UserDefaults.standard.string(forKey: "nas.keyURL") }
        set { UserDefaults.standard.set(newValue, forKey: "nas.keyURL") }
    }
    private var trimmedURL: String { settings.baseURL.trimmingCharacters(in: .whitespaces) }

    var isSetUp: Bool { publicKey != nil && !trimmedURL.isEmpty && keyURL == trimmedURL }

    /// A key fetched from the NAS but not yet checked against the code the PC printed.
    @Published private(set) var pendingFingerprint: String?
    private var pendingKey: Data?
    private var pendingURL: String?

    var onCharger: Bool { [.charging, .full].contains(UIDevice.current.batteryState) }

    // MARK: password (Keychain, this device only)

    func setPassword(_ password: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "daybook.nas", kSecAttrAccount as String: "webdav"]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(password.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
        signIn = nil
        refreshState()
    }

    /// Checks the address, user name and password by themselves: asks the NAS for the
    /// daybook folder (WebDAV PROPFIND), then whether the PC's key file is there yet. The
    /// result stays on the main screen until the next check.
    func checkSignIn() async {
        guard !trimmedURL.isEmpty, hasPassword else { refreshState(); return }
        do {
            let (_, resp) = try await request("PROPFIND", path: "", headers: ["Depth": "0"])
            guard [200, 207].contains(resp.statusCode) else {
                signIn = .failed(NASStatus.reason(httpStatus: resp.statusCode))
                refreshState()
                return
            }
            let (_, key) = try await request("HEAD", path: "daybook-public-key.txt")
            signIn = .ok(keyOnNAS: key.statusCode == 200)
        } catch NASError.auth {
            signIn = .failed(NASStatus.reason(httpStatus: 401))
        } catch NASError.badURL {
            signIn = .failed("the NAS address doesn't look right")
        } catch {
            signIn = .failed(NASStatus.reason(httpStatus: nil, networkError: error.localizedDescription))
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

    // MARK: setup

    /// Fetches the PC's public key (daybook-public-key.txt, written by `daybook keys`) from the
    /// vault on the NAS, and checks its fingerprint matches the one written next to it.
    func connect() async {
        busy = true
        defer { busy = false }
        do {
            let (data, resp) = try await request("GET", path: "daybook-public-key.txt")
            if resp.statusCode == 404 {
                // Sign-in worked; the PC just hasn't put its key there yet.
                signIn = .ok(keyOnNAS: false)
                refreshState()
                status = "Signed in to the NAS. Waiting for your PC's key: run `daybook keys` on your PC, then tap Connect again."
                return
            }
            signIn = .ok(keyOnNAS: resp.statusCode == 200)
            guard resp.statusCode == 200 else { throw NASError.http(resp.statusCode, "fetching the PC's key") }
            let parts = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 3, parts[0] == "daybook-x25519", let pk = Data(base64Encoded: parts[1]), pk.count == 32,
                  Self.fingerprint(of: pk) == parts[2] else { throw NASError.badKeyFile }
            _ = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: pk)
            // Not used until you confirm the code: a file on the NAS alone doesn't prove it's your PC's.
            pendingKey = pk
            pendingURL = trimmedURL
            pendingFingerprint = parts[2]
            refreshState()
            status = "Check this code matches the one your PC printed, then tap The codes match."
        } catch {
            if case NASError.auth = error { signIn = .failed(NASStatus.reason(httpStatus: 401)) }
            else if (error as? URLError) != nil { signIn = .failed(NASStatus.reason(httpStatus: nil)) }
            refreshState()
            status = "Couldn't connect: \(error.localizedDescription)"
        }
    }

    static func fingerprint(of key: Data) -> String {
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

    /// The wearer checked the code against the PC: from now on recordings are sealed to this key.
    func confirmKey() {
        guard let pk = pendingKey, let url = pendingURL, url == trimmedURL else {
            status = "The NAS address changed. Connect again."
            return
        }
        publicKey = pk
        keyURL = url
        fingerprint = pendingFingerprint
        pendingKey = nil; pendingURL = nil; pendingFingerprint = nil
        refreshState()
        status = "Ready"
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
        guard isSetUp, let recipient = publicKey, let dest = try? destination(recipient: recipient) else { return 0 }
        guard manual || onCharger else { status = "Waiting for the charger"; return 0 }
        guard !busy else { return 0 }
        busy = true
        defer { busy = false }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        var sent = 0, failed = 0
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
                    try fm.removeItem(at: local)
                    sent += 1
                    sentCount += 1
                    UserDefaults.standard.set(sentCount, forKey: "nas.sentCount")
                } else if name.range(of: DayContext.pattern, options: .regularExpression) != nil {
                    let sealed = try Self.seal(try Data(contentsOf: local), name: name, to: dest.recipient)
                    try await makeFolder("context", dest)
                    try await put(sealed, path: "context/\(name).dbk2", dest)
                    try fm.removeItem(at: local)
                } else if let arrived = PlaceFile.arrival(name) {
                    let sealed = try Self.seal(try Data(contentsOf: local), name: name, to: dest.recipient)
                    let day = dayFormat.string(from: arrived)
                    try await makeFolder("places", dest)
                    try await makeFolder("places/\(day)", dest)
                    try await put(sealed, path: "places/\(day)/\(name).dbk2", dest)
                    try fm.removeItem(at: local)
                } else if name.range(of: #"^keep-\d{8}T\d{6}Z\.json$"#, options: .regularExpression) != nil {
                    try await makeFolder("keeps", dest)
                    try await put(try Data(contentsOf: local), path: "keeps/\(name)", dest)
                    try fm.removeItem(at: local)
                }
            } catch {
                failed += 1
                status = "Upload stopped: \(error.localizedDescription)"
                break  // try again next time rather than hammering a NAS that's away
            }
        }
        if failed == 0 {
            lastUpload = Date()
            UserDefaults.standard.set(lastUpload, forKey: "nas.lastUpload")
            status = sent > 0 ? "Sent \(sent) recording(s) to the NAS" : "Nothing waiting"
        }
        return sent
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
        guard let url = URL(string: path, relativeTo: d.base) else { throw NASError.badURL }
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
        case badURL, auth, badKeyFile, incomplete, http(Int, String)
        var errorDescription: String? {
            switch self {
            case .badURL: return "the NAS address doesn't look right"
            case .auth: return "the NAS didn't accept the user name or password"
            case .badKeyFile: return "the key file on the NAS isn't from Daybook; run `daybook keys` on your PC"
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
