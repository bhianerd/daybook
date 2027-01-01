import EventKit
import Foundation
import HealthKit
import Photos

/// Extra context for the day log, read on this iPhone: calendar events, workouts and
/// when photos were taken (times only, never the photos). Written once per day as
/// `context-YYYY-MM-DD.json` in the upload folder; NASUploader seals it to the recording key
/// like the audio. Today's file is rewritten as the day goes on.
@MainActor
final class DayContext: ObservableObject {
    static let shared = DayContext()
    static let pattern = #"^context-\d{4}-\d{2}-\d{2}\.json$"#

    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "context.enabled") } }
    @Published private(set) var lastWritten: String?

    private let events = EKEventStore()
    private let health = HKHealthStore()

    private init() {
        enabled = UserDefaults.standard.object(forKey: "context.enabled") as? Bool ?? true
        lastWritten = UserDefaults.standard.string(forKey: "context.last")
    }

    /// Asks for calendar, Health (workouts) and photos together, once, with location.
    /// Whether calendar, Health and photos have been asked for (the answers don't matter).
    var asked: Bool { UserDefaults.standard.bool(forKey: "context.asked") }

    func askAllOnce() async {
        guard enabled, !UserDefaults.standard.bool(forKey: "context.asked") else { return }
        UserDefaults.standard.set(true, forKey: "context.asked")
        _ = try? await events.requestFullAccessToEvents()
        if HKHealthStore.isHealthDataAvailable() {
            try? await health.requestAuthorization(toShare: [], read: [HKObjectType.workoutType()])
        }
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    /// Writes yesterday's and today's context files into `folder`.
    func write(to folder: URL, now: Date = Date()) async {
        guard enabled else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        for offset in [-1, 0] {
            guard let start = cal.date(byAdding: .day, value: offset, to: today),
                  let end = cal.date(byAdding: .day, value: 1, to: start) else { continue }
            let day = Self.dayString(start)
            // Yesterday's file only needs writing once.
            if offset < 0, UserDefaults.standard.string(forKey: "context.done") == day { continue }
            let ctx: [String: Any] = [
                "day": day,
                "timezone": TimeZone.current.identifier,
                "calendar": calendarEvents(start, end),
                "workouts": await workouts(start, end),
                "photos": photoTimes(start, end),
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: ctx, options: [.sortedKeys]) else { continue }
            let file = folder.appendingPathComponent("context-\(day).json")
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if offset < 0 { UserDefaults.standard.set(day, forKey: "context.done") }
            lastWritten = day
            UserDefaults.standard.set(day, forKey: "context.last")
        }
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static let iso = ISO8601DateFormatter()

    private func calendarEvents(_ start: Date, _ end: Date) -> [[String: Any]] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let pred = events.predicateForEvents(withStart: start, end: end, calendars: nil)
        return events.events(matching: pred).prefix(100).map { e in
            var d: [String: Any] = ["title": e.title ?? "", "start": Self.iso.string(from: e.startDate),
                                    "end": Self.iso.string(from: e.endDate), "all_day": e.isAllDay]
            if let loc = e.location, !loc.isEmpty { d["location"] = loc }
            return d
        }
    }

    private func workouts(_ start: Date, _ end: Date) async -> [[String: Any]] {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        let pred = HKQuery.predicateForSamples(withStart: start, end: end)
        let samples: [HKSample] = await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: pred, limit: 50,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, s, _ in
                cont.resume(returning: s ?? [])
            }
            health.execute(q)
        }
        return samples.compactMap { $0 as? HKWorkout }.map { w in
            ["type": Self.workoutName(w.workoutActivityType), "start": Self.iso.string(from: w.startDate),
             "end": Self.iso.string(from: w.endDate), "minutes": Int((w.duration / 60).rounded())]
        }
    }

    private func photoTimes(_ start: Date, _ end: Date) -> [String] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return [] }
        let opts = PHFetchOptions()
        opts.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        var out: [String] = []
        PHAsset.fetchAssets(with: opts).enumerateObjects { a, _, stop in
            if let d = a.creationDate { out.append(Self.iso.string(from: d)) }
            if out.count >= 500 { stop.pointee = true }
        }
        return out
    }

    static func workoutName(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .running: return "Run"
        case .walking: return "Walk"
        case .cycling: return "Ride"
        case .tennis: return "Tennis"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength training"
        case .swimming: return "Swim"
        case .hiking: return "Hike"
        case .yoga: return "Yoga"
        case .highIntensityIntervalTraining: return "HIIT"
        case .basketball: return "Basketball"
        case .soccer: return "Soccer"
        case .elliptical: return "Elliptical"
        case .rowing: return "Rowing"
        case .pickleball: return "Pickleball"
        default: return "Workout"
        }
    }
}
