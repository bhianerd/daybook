import SwiftUI
import UserNotifications
import WatchKit

@main
struct DaybookWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase
    @StateObject private var controller = RecorderController.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(controller)
        }
        .onChange(of: phase) { _, newPhase in
            switch newPhase {
            case .active: controller.becameActive()
            case .inactive: controller.phaseChanged("inactive")
            case .background: controller.phaseChanged("background")
            @unknown default: break
            }
        }
    }
}

final class AppDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
        WatchSync.shared.activate()
        Task { @MainActor in RecorderController.shared.scheduleDailyReminder() }
        Self.scheduleRefresh()
    }

    /// Asks watchOS to wake the app in about 15 minutes to look at the charger. watchOS
    /// decides when it really runs: about every 15 to 30 minutes with a Daybook widget on
    /// the current watch face, less often without one or in Low Power Mode.
    static func scheduleRefresh() {
        WKApplication.shared().scheduleBackgroundRefresh(withPreferredDate: Date(timeIntervalSinceNow: 15 * 60),
                                                         userInfo: nil) { _ in }
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            if let refresh = task as? WKApplicationRefreshBackgroundTask {
                Task { @MainActor in
                    RecorderController.shared.backgroundCheck()
                    Self.scheduleRefresh()
                    refresh.setTaskCompletedWithSnapshot(false)
                }
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }

    // Show the "stopped recording" alert even while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let id = notification.request.identifier
        if id == RecorderController.dailyReminderID || id == RecorderController.offChargerReminderID {
            // The app is open: start right here instead of showing "tap to start".
            completionHandler([])
            Task { @MainActor in RecorderController.shared.becameActive() }
            return
        }
        completionHandler([.banner, .sound])
    }
}
