import Foundation

/// When the watch records by itself. watchOS only lets an app start the microphone while
/// it's on screen, so "start" means: a reminder at the start time, and recording starts
/// as soon as the app opens inside the window. Stopping can happen in the background.
public struct RecordingHours: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    /// Hour of day, 0 to 23.
    public var startHour: Int = 8
    /// Hour of day, 0 to 23. Earlier than `startHour` means the window runs past midnight.
    public var endHour: Int = 23
    /// Stop when the watch goes on its charger (it's off your wrist then).
    public var stopOnCharger: Bool = true

    public init() {}

    public init(enabled: Bool = true, startHour: Int, endHour: Int, stopOnCharger: Bool = true) {
        self.enabled = enabled
        self.startHour = startHour
        self.endHour = endHour
        self.stopOnCharger = stopOnCharger
    }

    /// Whether `date` falls inside the window. A window with the same start and end hour
    /// covers the whole day.
    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let h = calendar.component(.hour, from: date)
        if startHour == endHour { return true }
        if startHour < endHour { return h >= startHour && h < endHour }
        return h >= startHour || h < endHour
    }

    /// The day a window belongs to: a window past midnight counts as the day it started.
    public func windowDay(for date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: date)
        if startHour > endHour, calendar.component(.hour, from: date) < endHour {
            return calendar.date(byAdding: .day, value: -1, to: day) ?? day
        }
        return day
    }
}

/// Decisions about starting and stopping on the schedule, kept apart from watchOS so they
/// can be tested.
public enum AutoRecording {
    /// Whether opening the app should start recording.
    /// - Parameter pausedByUser: when the wearer last paused by hand.
    public static func shouldStartOnOpen(hours: RecordingHours, now: Date, onCharger: Bool,
                                         pausedByUser: Date?, calendar: Calendar = .current) -> Bool {
        guard hours.enabled, hours.contains(now, calendar: calendar) else { return false }
        if hours.stopOnCharger && onCharger { return false }
        if let paused = pausedByUser,
           hours.windowDay(for: paused, calendar: calendar) == hours.windowDay(for: now, calendar: calendar),
           hours.contains(paused, calendar: calendar) {
            return false  // they paused by hand in this window: leave it off until the next one
        }
        return true
    }

    public enum StopReason: String, Sendable { case endOfHours = "end of recording hours", charger = "on the charger" }

    /// Whether a periodic check should stop recording. Stops only on a change (leaving the
    /// window, going onto the charger), so a recording started by hand outside the hours
    /// or on the charger keeps going.
    public static func shouldStop(hours: RecordingHours, wasInside: Bool, isInside: Bool,
                                  wasOnCharger: Bool, isOnCharger: Bool,
                                  runningTest: Bool) -> StopReason? {
        if hours.stopOnCharger && !wasOnCharger && isOnCharger { return .charger }
        if hours.enabled && !runningTest && wasInside && !isInside { return .endOfHours }
        return nil
    }

    /// "8 AM" style label for an hour of day.
    public static func label(hour: Int) -> String {
        switch hour {
        case 0: return "12 AM"
        case 12: return "12 PM"
        case 1..<12: return "\(hour) AM"
        default: return "\(hour - 12) PM"
        }
    }
}
