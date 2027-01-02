import SwiftUI

/// Everything behind the gear: where recordings go, what goes in the day log, deleting,
/// running setup again, and the testing tools at the bottom.
struct SettingsScreen: View {
    @EnvironmentObject private var inbox: PhoneInbox
    @EnvironmentObject private var nas: NASUploader
    @EnvironmentObject private var places: PlaceLogger
    @EnvironmentObject private var context: DayContext
    @AppStorage(Onboarding.doneKey) private var onboardingDone = false
    @State private var confirmDelete = false

    var body: some View {
        List {
            Section {
                NavigationLink { NASSettingsView() } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NAS")
                        Text(nas.state.headline).font(.footnote)
                            .foregroundStyle(nas.state.isProblem ? Color.orange : Color.secondary)
                    }
                }
                .accessibilityIdentifier("nasSettings")
                Text(NASStatus.audioLine(onIPhone: inbox.chunkCount, sentToNAS: nas.sentCount))
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("nasAudioLine")
                Text("Copies already on your NAS stay on this iPhone for \(PhoneInbox.keepDays) days so they play right away, then they're deleted here. Now: \(String(format: "%.1f", inbox.uploadedMB)) MB.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Where recordings go")
            }
            Section {
                Toggle("Places I visit", isOn: $places.enabled)
                Toggle("Calendar, workouts and photo times", isOn: $context.enabled)
            } header: {
                Text("Day log")
            } footer: {
                Text("Adds where you were, your events and workouts, and when you took photos (never the photos) to your diary. Locked with the audio's key.")
            }
            Section {
                Button("Delete all recordings on this iPhone", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Recordings already on your NAS stay there and are deleted after 30 days unless you kept them.")
            }
            Section {
                Button("Run setup again") {
                    UserDefaults.standard.set(true, forKey: "onboarding.fromScratch")
                    onboardingDone = false
                }
                    .accessibilityIdentifier("runSetupAgain")
            }
            Section {
                NavigationLink("Battery test results") { BatteryResultsView() }
            } header: {
                Text("Advanced")
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Delete all recordings on this iPhone?", isPresented: $confirmDelete) {
            Button("Delete all", role: .destructive) { inbox.deleteAllAudio() }
        }
    }
}

/// The watch's battery test summary and its log, for testing.
struct BatteryResultsView: View {
    @EnvironmentObject private var inbox: PhoneInbox

    var body: some View {
        List {
            Section {
                Text(inbox.report.summary).font(.callout)
            }
            Section {
                if inbox.hasLog {
                    ShareLink("Share the test log", item: inbox.logURL)
                } else {
                    Text("Tap Send to iPhone on the watch, and the log arrives here with the recordings.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("The log has battery levels, times and settings only: no audio and no words.")
            }
        }
        .navigationTitle("Battery test")
        .refreshable { inbox.refresh() }
    }
}
