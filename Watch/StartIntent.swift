import AppIntents

/// "Start Daybook" for the Shortcuts app and Siri: opens Daybook and starts recording,
/// also after recording was turned off by hand. watchOS only lets an app start the
/// microphone while it's on screen, so this opens the app.
struct StartDaybookIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Daybook"
    static let description = IntentDescription("Opens Daybook and starts recording.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let c = RecorderController.shared
        if c.status != .recording { c.start(reason: "shortcut") }
        return .result()
    }
}

/// Puts "Start Daybook" in Shortcuts without the wearer having to build anything.
struct DaybookShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartDaybookIntent(),
                    phrases: ["Start \(.applicationName)", "Start recording with \(.applicationName)"],
                    shortTitle: "Start Daybook",
                    systemImageName: "book.pages.fill")
    }
}
