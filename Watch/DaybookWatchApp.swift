import SwiftUI
import UserNotifications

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
    }

    // Show the "stopped recording" alert even while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.identifier == RecorderController.dailyReminderID {
            // The app is open: start right here instead of showing "tap to start".
            completionHandler([])
            Task { @MainActor in RecorderController.shared.becameActive() }
            return
        }
        completionHandler([.banner, .sound])
    }
}
