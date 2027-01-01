import Foundation

/// Optional hours for recording, off by default: the charger decides on its own (off the
/// charger it records, on the charger the mic is off). With hours on, recording also
/// only starts inside them and stops when they end. watchOS only lets an app start the
/// microphone while it's on screen, so "start" means: recording starts as soon as the
/// app opens. Stopping can happen in the background.
public struct RecordingHours: Codable, Equatable, Sendable {
    public var enabled: Bool = false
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
    /// Whether opening the app should start recording: off the charger, at any hour (or
    /// inside the hours if they're on), unless the wearer turned recording off. That stays
    /// off until they turn it on again.
    public static func shouldStartOnOpen(hours: RecordingHours, now: Date, onCharger: Bool,
                                         offByUser: Bool, calendar: Calendar = .current) -> Bool {
        guard !offByUser else { return false }
        if hours.stopOnCharger && onCharger { return false }
        if hours.enabled { return hours.contains(now, calendar: calendar) }
        return true
    }

    /// Whether to remind the wearer that the watch is off the charger and not recording.
    /// Once per time off the charger, never if they turned recording off, and only inside
    /// the hours if those are on.
    public static func shouldRemindOffCharger(hours: RecordingHours, now: Date, onCharger: Bool,
                                              recording: Bool, offByUser: Bool,
                                              remindedSinceCharger: Bool,
                                              calendar: Calendar = .current) -> Bool {
        guard !onCharger, !recording, !offByUser, !remindedSinceCharger else { return false }
        if hours.enabled { return hours.contains(now, calendar: calendar) }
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
