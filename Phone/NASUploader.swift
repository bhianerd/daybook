import BackgroundTasks
import Foundation
import Security
import UIKit

/// Moves recordings from this iPhone straight to the NAS, while it's charging.
///
/// Recordings go up as plain audio files in day folders with readable names
/// (NASName, e.g. 2027-01-01/14-05-32_UTC-0600.m4a), behind the NAS account's password,
/// so they play on any device that can open the folder. The NAS needs nothing from the PC.
/// Upload is WebDAV (Synology's WebDAV Server), normally over Tailscale. A local copy
/// is moved out of the waiting folder only after the NAS reports the file at its full size.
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
    /// What the last upload did; empty until one has run.
    @Published var status = ""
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
        state = s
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
        // Left over from the builds that locked recordings (the key itself stays until
        // LockedConverter has turned every locked file on the NAS into a plain one).
        for k in ["nas.publicKey", "nas.keyURL", "nas.recordingPublicKey", "nas.pcPaired",
                  "nas.pairingPending", "key.backupChecked"] {
            UserDefaults.standard.removeObject(forKey: k)
        }
        lastUpload = UserDefaults.standard.object(forKey: "nas.lastUpload") as? Date
        sentCount = UserDefaults.standard.integer(forKey: "nas.sentCount")  // after the test reset above
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshState()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "nas.settings")
    }

    private var trimmedURL: String { settings.baseURL.trimmingCharacters(in: .whitespaces) }

    /// Address, user name and password saved: uploads can run.
    var isSetUp: Bool {
        !trimmedURL.isEmpty && hasPassword && !settings.username.trimmingCharacters(in: .whitespaces).isEmpty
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

    // MARK: upload

    /// Where one upload run goes, fixed when it starts so edits apply only to the next run.
    struct Destination { var base: URL; var auth: String }

    func destination() throws -> Destination {
        guard var base = URL(string: trimmedURL) else { throw NASError.badURL }
        if !base.path.hasSuffix("/") { base.appendPathComponent("") }
        let cred = Data("\(settings.username):\(password() ?? "")".utf8).base64EncodedString()
        return Destination(base: base, auth: "Basic \(cred)")
    }

    /// Uploads every recording, day context file, place and keep mark waiting in `folder`,
    /// then moves or deletes the local copies the NAS confirmed. Afterwards it turns any
    /// recordings an older build locked into plain files (LockedConverter). Returns how
    /// many recordings went up.
    @discardableResult
    func uploadAll(from folder: URL, manual: Bool = false) async -> Int {
        // Not set up yet: leave the screen as it is (the sign-in result stays on show).
        guard isSetUp, let dest = try? destination() else { return 0 }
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
                    let target = NASName.path(start: chunk.start)
                    try await makeFolder(target.day, dest)
                    try await put(try Data(contentsOf: local), path: target.full, dest)
                    reachedNAS = true
                    // Kept on the iPhone for a week in Uploaded/ (so it can still be played
                    // right away), then deleted; the NAS copy is the one that counts.
                    try PhoneInbox.keepAfterUpload(local, name: name)
                    sent += 1
                    sentCount += 1
                    UserDefaults.standard.set(sentCount, forKey: "nas.sentCount")
                } else if name.range(of: DayContext.pattern, options: .regularExpression) != nil {
                    try await makeFolder("context", dest)
                    try await put(try Data(contentsOf: local), path: "context/\(name)", dest)
                    reachedNAS = true
                    try fm.removeItem(at: local)
                } else if let arrived = PlaceFile.arrival(name) {
                    let day = dayFormat.string(from: arrived)
                    try await makeFolder("places", dest)
                    try await makeFolder("places/\(day)", dest)
                    try await put(try Data(contentsOf: local), path: "places/\(day)/\(name)", dest)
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
            busy = false
            await LockedConverter.shared.run(dest)
        }
        return sent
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

    func makeFolder(_ path: String, _ dest: Destination) async throws {
        let (_, resp) = try await request("MKCOL", path: path, dest: dest)
        // 201 made it, 405 it's already there.
        guard [201, 405].contains(resp.statusCode) else { throw NASError.http(resp.statusCode, "making \(path)") }
    }

    func put(_ data: Data, path: String, _ dest: Destination) async throws {
        let (_, resp) = try await request("PUT", path: path, body: data, dest: dest)
        guard [200, 201, 204].contains(resp.statusCode) else { throw NASError.http(resp.statusCode, "uploading") }
        // Only trust the upload once the NAS reports the whole file.
        let (_, head) = try await request("HEAD", path: path, dest: dest)
        let size = Int(head.value(forHTTPHeaderField: "Content-Length") ?? "") ?? -1
        guard head.statusCode == 200, size == data.count else { throw NASError.incomplete }
    }

    /// Removes a file; already gone counts as done.
    func delete(_ path: String, _ dest: Destination) async throws {
        let (_, resp) = try await request("DELETE", path: path, dest: dest)
        guard [200, 204, 404].contains(resp.statusCode) else { throw NASError.http(resp.statusCode, "removing \(path)") }
    }

    func request(_ method: String, path: String, body: Data? = nil, headers: [String: String] = [:],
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
                await NASUploader.shared.uploadAll(from: folder)  // then converts older locked files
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
