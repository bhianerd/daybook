import CoreLocation
import Foundation

/// Logs the places you spend time at, for context in the day log.
///
/// Uses Core Location's visit monitoring, the low-power kind iOS itself uses for
/// Significant Locations: no GPS tracking, just "arrived here at 9:12, left at 11:40".
/// Each visit becomes `place-<arrival>Z.json` in the upload folder, and NASUploader seals
/// it to the recording key like the audio before it leaves the phone. iOS relaunches the app
/// in the background for a visit, so the manager is set up at launch.
@MainActor
final class PlaceLogger: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = PlaceLogger()

    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "places.enabled"); apply() } }
    @Published private(set) var authorization: CLAuthorizationStatus
    @Published private(set) var lastVisit: String?

    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var folder: URL?

    override init() {
        enabled = UserDefaults.standard.object(forKey: "places.enabled") as? Bool ?? true
        authorization = manager.authorizationStatus
        lastVisit = UserDefaults.standard.string(forKey: "places.last")
        super.init()
        manager.delegate = self
    }

    /// Call at launch with the folder NASUploader sends from.
    func start(folder: URL) {
        self.folder = folder
        apply()
    }

    /// Asks for location once, up front, with the app's other permissions.
    /// Whether location has been asked for (whatever the answer).
    var asked: Bool { manager.authorizationStatus != .notDetermined }

    func askIfNeeded() {
        guard enabled else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestAlwaysAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()  // iOS asks the upgrade once
        default: break
        }
    }

    var statusText: String {
        guard enabled else { return "Off" }
        switch authorization {
        case .authorizedAlways: return lastVisit.map { "Last place: \($0)" } ?? "On, waiting for your first visit"
        case .authorizedWhenInUse: return "Needs Always: Settings > Daybook > Location > Always"
        case .denied, .restricted: return "Location is off for Daybook in Settings"
        default: return "Not asked yet"
        }
    }

    private func apply() {
        if enabled && [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) {
            manager.startMonitoringVisits()
        } else {
            manager.stopMonitoringVisits()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            self.apply()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        let arrived = visit.arrivalDate
        let left = visit.departureDate
        let coord = visit.coordinate
        Task { @MainActor in await self.record(arrived: arrived, left: left, coord: coord) }
    }

    private func record(arrived: Date, left: Date, coord: CLLocationCoordinate2D) async {
        guard enabled, let folder, arrived != .distantPast else { return }
        var name: String?
        var address: String?
        if let mark = try? await geocoder.reverseGeocodeLocation(CLLocation(latitude: coord.latitude, longitude: coord.longitude)).first {
            name = mark.areasOfInterest?.first ?? mark.name
            address = [mark.subThoroughfare.map { "\($0) " }.map { $0 + (mark.thoroughfare ?? "") } ?? mark.thoroughfare,
                       mark.locality].compactMap { $0 }.joined(separator: ", ")
        }
        let iso = ISO8601DateFormatter()
        var visit: [String: Any] = ["arrived": iso.string(from: arrived),
                                    "lat": (coord.latitude * 10_000).rounded() / 10_000,
                                    "lon": (coord.longitude * 10_000).rounded() / 10_000]
        if left != .distantFuture { visit["left"] = iso.string(from: left) }
        if let name { visit["name"] = name }
        if let address, !address.isEmpty { visit["address"] = address }
        // Named by arrival, so the "left" update for the same visit replaces the first file.
        let file = folder.appendingPathComponent(PlaceFile.name(arrived: arrived))
        guard let data = try? JSONSerialization.data(withJSONObject: visit, options: [.sortedKeys]) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        lastVisit = name ?? "a place"
        UserDefaults.standard.set(lastVisit, forKey: "places.last")
    }
}

enum PlaceFile {
    static let pattern = #"^place-\d{8}T\d{6}Z\.json$"#

    static func name(arrived: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return "place-\(f.string(from: arrived))Z.json"
    }

    /// The arrival time back out of a file name.
    static func arrival(_ name: String) -> Date? {
        guard name.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f.date(from: String(name.dropFirst(6).prefix(15)))
    }
}
