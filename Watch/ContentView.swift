import SwiftUI
import WatchKit

struct ContentView: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    RecordButton()
                    StatusLine()
                    if let m = c.lastMessage {
                        Text(m).font(.footnote).foregroundStyle(.yellow).multilineTextAlignment(.center)
                    }
                    Stats()
                    NavigationLink("Battery test") { TestView() }
                    NavigationLink("Settings") { SettingsView() }
                    NavigationLink("Delete") { DeleteView() }
                    Text("Tell people you're recording. In California, everyone in a private conversation has to agree.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 4)
            }
            .navigationTitle("Daybook")
        }
    }
}

/// The big Start / Pause button. Red while recording.
private struct RecordButton: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        let recording = c.status == .recording
        Button(action: c.toggle) {
            ZStack {
                Circle().fill(recording ? Color.red : Color.green.opacity(0.85))
                VStack(spacing: 2) {
                    Image(systemName: recording ? "pause.fill" : "mic.fill").font(.title2)
                    Text(recording ? "Pause" : (c.status == .interrupted ? "Resume" : "Start"))
                        .font(.headline)
                }
                .foregroundStyle(.white)
            }
            .frame(width: 96, height: 96)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("recordButton")
        .accessibilityLabel(recording ? "Pause recording" : "Start recording")
    }
}

/// The app's own recording indicator (watchOS adds its orange mic icon too).
private struct StatusLine: View {
    @EnvironmentObject private var c: RecorderController

    private var modeLine: String {
        switch c.settings.mode {
        case .speech: return c.hearingSpeech ? "Speech only: saving" : "Speech only: listening"
        case .all: return "Saving all audio"
        case .listen: return "Test: mic on, saving nothing"
        case .gateOnly: return c.hearingSpeech ? "Test: speech heard, saving nothing" : "Test: listening, saving nothing"
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(c.status == .recording ? Color.red : Color.gray)
                    .frame(width: 10, height: 10)
                Text(c.status == .recording ? "REC" : c.status.label)
                    .font(.headline)
                    .accessibilityIdentifier("statusLabel")
                if c.status == .recording, let start = c.startedAt {
                    Text(start, style: .timer).font(.headline.monospacedDigit())
                }
            }
            if c.status == .recording {
                Text(modeLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if c.notSaving {
                Text("Not saving audio. Check the message above.")
                    .font(.footnote)
                    .foregroundStyle(.yellow)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("notSavingLabel")
            }
            if case .failed(let why) = c.status {
                Text(why).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
        }
    }
}

private struct Stats: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        VStack(spacing: 2) {
            if let b = c.battery {
                Text("Battery \(Int((b * 100).rounded()))%\(c.lowPower ? " · Low Power" : "")")
            }
            Text("Chunks: \(c.chunkCount)").accessibilityIdentifier("chunkCount")
        }
        .font(.footnote)
    }
}

/// The 3-hour battery test: pick a step, see drain per hour so far.
private struct TestView: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Do each step for about 35 minutes, wrist down, off the charger.")
                    .font(.footnote)
                ForEach(TestStep.allCases, id: \.self) { s in
                    Button {
                        c.step = s
                    } label: {
                        HStack {
                            Image(systemName: c.step == s ? "checkmark.circle.fill" : "circle")
                            Text(s.rawValue).font(.footnote)
                        }
                    }
                }
                if let s = c.step, s.expectsLowPower != c.lowPower {
                    Text(s.expectsLowPower ? "Turn Low Power Mode on in Control Center for this step."
                                           : "Turn Low Power Mode off for this step.")
                        .font(.footnote)
                        .foregroundStyle(.yellow)
                }
                Divider()
                Text(c.report.summary).font(.footnote)
                Button("Refresh") { c.refreshReport() }
            }
        }
        .navigationTitle("Battery test")
        .onAppear { c.refreshReport() }
    }
}

private struct SettingsView: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        Form {
            Picker("Save", selection: $c.settings.mode) {
                Text("Speech only").tag(RecorderSettings.Mode.speech)
                Text("All audio").tag(RecorderSettings.Mode.all)
            }
            Picker("Engine", selection: $c.settings.engine) {
                Text("Engine (default)").tag(RecorderSettings.Engine.engine)
                Text("System recorder").tag(RecorderSettings.Engine.recorder)
            }
            Picker("Write every", selection: $c.settings.batchSeconds) {
                ForEach(RecorderSettings.batchChoices, id: \.self) { s in
                    Text("\(Int(s)) s").tag(s)
                }
            }
            Section {
                Button("Send to iPhone now") {
                    if c.onCharger {
                        WatchSync.shared.sendAll(reason: "tap")
                        c.say("Sending to your iPhone.")
                    } else {
                        c.say("Put the watch on its charger first.")
                    }
                }
            } footer: {
                Text("Audio goes to your iPhone only while the watch is charging. System recorder can't do speech only.")
            }
        }
        .navigationTitle("Settings")
    }
}

private struct DeleteView: View {
    @EnvironmentObject private var c: RecorderController
    @State private var confirmAll = false

    var body: some View {
        VStack(spacing: 10) {
            Button("Delete last 10 minutes", role: .destructive) { c.deleteLastTenMinutes() }
            Button("Delete all audio on watch", role: .destructive) { confirmAll = true }
        }
        .confirmationDialog("Delete all audio on this watch?", isPresented: $confirmAll) {
            Button("Delete all", role: .destructive) { c.deleteEverything() }
        }
        .navigationTitle("Delete")
    }
}
