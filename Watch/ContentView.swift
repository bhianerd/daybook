import SwiftUI
import WatchKit

struct ContentView: View {
    @EnvironmentObject private var c: RecorderController

    private var recording: Bool { c.status == .recording }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    RecordButton()
                    StatusLine()
                    if let m = c.lastMessage {
                        Label(m, systemImage: c.lastMessageWarns ? "exclamationmark.triangle.fill" : "checkmark.circle")
                            .font(Theme.body())
                            .foregroundStyle(c.lastMessageWarns ? Theme.warning : .secondary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("lastMessage")
                    }
                    Stats()
                    SendButton()
                    Button(action: c.keepThisConversation) {
                        Label("Keep this conversation", systemImage: "bookmark.fill")
                            .font(Theme.body(.footnote).weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .tint(Theme.warning)
                    .accessibilityIdentifier("keepButton")
                    VStack(spacing: 6) {
                        NavigationLink { TestView() } label: { MenuRow(title: "Battery test", symbol: "battery.75percent", tint: Theme.paused) }
                        NavigationLink { SettingsView() } label: { MenuRow(title: "Settings", symbol: "slider.horizontal.3", tint: .blue) }
                        NavigationLink { DeleteView() } label: { MenuRow(title: "Delete", symbol: "trash.fill", tint: Theme.recording) }
                    }
                    Label("Tell people you're recording. In California, everyone in a private conversation has to agree.",
                          systemImage: "person.2.wave.2")
                        .font(Theme.body(.caption2))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 4)
            }
            .navigationTitle("Daybook")
            .containerBackground(Theme.tint(recording: recording).gradient, for: .navigation)
        }
    }
}

/// One row of the menu: a tinted round icon and a title, like Apple's own watch apps.
private struct MenuRow: View {
    let title: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(tint.gradient, in: Circle())
            Text(title).font(Theme.body(.body))
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
        }
    }
}

/// The big Start / Pause button: coral while recording, mint while paused.
private struct RecordButton: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        let recording = c.status == .recording
        let tint = Theme.tint(recording: recording)
        Button(action: c.toggle) {
            ZStack {
                Circle()
                    .stroke(tint.opacity(0.35), lineWidth: 6)
                Circle()
                    .fill(tint.gradient)
                    .padding(9)
                    .shadow(color: tint.opacity(0.6), radius: recording ? 10 : 4)
                VStack(spacing: 3) {
                    Image(systemName: recording ? "pause.fill" : "mic.fill")
                        .font(.system(size: 26, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(recording ? "Pause" : (c.status == .interrupted ? "Resume" : "Start"))
                        .font(Theme.title(.headline))
                }
                .foregroundStyle(recording ? .white : .black)
            }
            .frame(width: 108, height: 108)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact, trigger: recording)
        .accessibilityIdentifier("recordButton")
        .accessibilityLabel(recording ? "Pause recording" : "Start recording")
    }
}

/// "Send to iPhone": saves the audio still in memory and copies everything over, any time.
private struct SendButton: View {
    @EnvironmentObject private var c: RecorderController
    @ObservedObject private var progress = SyncProgress.shared

    var body: some View {
        VStack(spacing: 4) {
            Button { c.sendToIPhone() } label: {
                Label("Send to iPhone", systemImage: "iphone.and.arrow.forward")
                    .font(Theme.body(.footnote).weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .tint(.blue)
            .accessibilityIdentifier("sendToIPhone")
            if let t = progress.text {
                Text(t)
                    .font(Theme.body(.caption2))
                    .foregroundStyle(progress.reachable || progress.done >= progress.total ? Color.secondary : Theme.warning)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("sendProgress")
            }
        }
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
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                if c.status == .recording {
                    Image(systemName: "waveform")
                        .foregroundStyle(Theme.recording)
                        .symbolEffect(.variableColor.iterative, isActive: c.hearingSpeech)
                }
                Text(c.status == .recording ? "REC" : (c.status == .idle && c.charging ? "On charger" : c.status.label))
                    .font(Theme.title(.headline))
                    .accessibilityIdentifier("statusLabel")
                if c.status == .recording, let start = c.startedAt {
                    Text(start, style: .timer).font(Theme.title(.headline).monospacedDigit())
                }
            }
            if c.status == .recording {
                Text(modeLine)
                    .font(Theme.body())
                    .foregroundStyle(.secondary)
            } else if c.status == .idle && c.charging {
                Text("Mic off. Recording starts when you open Daybook off the charger.")
                    .font(Theme.body()).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if c.status == .idle && c.offByUser {
                Text("Off until you turn it on.")
                    .font(Theme.body()).foregroundStyle(.secondary)
            }
            if c.notSaving {
                Label("Not saving audio right now", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.body())
                    .foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("notSavingLabel")
            }
            if case .failed(let why) = c.status {
                Text(why).font(Theme.body()).foregroundStyle(Theme.recording).multilineTextAlignment(.center)
            }
        }
    }
}

/// Battery and saved chunks as two small capsules.
private struct Stats: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        HStack(spacing: 6) {
            if let b = c.battery {
                Pill(symbol: c.lowPower ? "battery.25percent" : "battery.100percent",
                     text: "\(Int((b * 100).rounded()))%\(c.lowPower ? " LP" : "")",
                     tint: c.lowPower ? Theme.warning : Theme.paused)
            }
            Pill(symbol: "square.stack.fill", text: "\(c.chunkCount)", tint: .blue)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("chunkCount")
                .accessibilityLabel("Chunks: \(c.chunkCount)")
        }
    }
}

private struct Pill: View {
    let symbol: String
    let text: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(Theme.body(.caption).weight(.medium).monospacedDigit())
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.18), in: Capsule())
    }
}

/// The 3-hour battery test: pick a step, see drain per hour so far.
private struct TestView: View {
    @EnvironmentObject private var c: RecorderController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let t = c.autoTest {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Step \(t.index + 1) of \(t.steps.count)").font(Theme.title(.headline))
                        Text(t.current.rawValue).font(Theme.body())
                        Text("Next step in \(t.stepEnds, style: .timer)").font(Theme.body().monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("Done around \(t.finishes.formatted(date: .omitted, time: .shortened))")
                            .font(Theme.body()).foregroundStyle(.secondary)
                            .accessibilityIdentifier("autoTestStatus")
                        if c.lowPower {
                            Text("Low Power Mode is on, so this is a Low Power run.")
                                .font(Theme.body(.caption2)).foregroundStyle(Theme.warning)
                        }
                    }
                    Button("Stop the test", role: .destructive) { c.stopAutoTest() }
                        .accessibilityIdentifier("stopAutoTest")
                } else {
                    Button {
                        c.startAutoTest()
                    } label: {
                        Label("Run the whole test", systemImage: "play.circle.fill")
                            .font(Theme.body(.body).weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .tint(Theme.paused)
                    .accessibilityIdentifier("runAutoTest")
                    if let m = c.lastMessage, m.hasPrefix("Battery test") {
                        Text(m).font(Theme.body(.caption2)).foregroundStyle(.secondary)
                            .accessibilityIdentifier("testResult")
                    }
                    Button {
                        c.sendToIPhone(reason: "test screen")
                        c.say("Sending the results to your iPhone. Open Daybook on the iPhone to see them.")
                    } label: {
                        Label("Send results to iPhone", systemImage: "iphone.and.arrow.forward")
                            .font(Theme.body(.footnote))
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("sendResults")
                    Text("Runs steps B to E by itself, about 35 minutes each (about 2 hours 20 minutes), then stops and tells you. Keep the watch off the charger and on your wrist. If Low Power Mode is on, the whole run counts as a Low Power run.")
                        .font(Theme.body(.caption2)).foregroundStyle(.secondary)
                }
                Divider()
                Text("Or pick a step yourself:").font(.footnote)
                ForEach(TestStep.allCases, id: \.self) { s in
                    Button {
                        c.step = s
                    } label: {
                        HStack {
                            Image(systemName: c.step == s ? "checkmark.circle.fill" : "circle")
                            Text(s.rawValue).font(.footnote)
                        }
                    }
                    .disabled(c.autoTest != nil)  // the running test owns the step
                }
                if c.autoTest == nil, let s = c.step, s.expectsLowPower != c.lowPower {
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
            if c.autoTest != nil {
                Text("The battery test is running, so these settings are locked until it ends.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Picker("Save", selection: $c.settings.mode) {
                Text("Speech only").tag(RecorderSettings.Mode.speech)
                Text("All audio").tag(RecorderSettings.Mode.all)
            }
            .disabled(c.autoTest != nil)
            Picker("Engine", selection: $c.settings.engine) {
                Text("Engine (default)").tag(RecorderSettings.Engine.engine)
                Text("System recorder").tag(RecorderSettings.Engine.recorder)
            }
            .disabled(c.autoTest != nil)
            Picker("Write every", selection: $c.settings.batchSeconds) {
                ForEach(RecorderSettings.batchChoices, id: \.self) { s in
                    Text("\(Int(s)) s").tag(s)
                }
            }
            .disabled(c.autoTest != nil)
            Section {
                Toggle("Only during set hours", isOn: $c.hours.enabled)
                    .accessibilityIdentifier("hoursToggle")
                if c.hours.enabled {
                    Picker("Start", selection: $c.hours.startHour) {
                        ForEach(0..<24, id: \.self) { h in Text(AutoRecording.label(hour: h)).tag(h) }
                    }
                    Picker("Stop", selection: $c.hours.endHour) {
                        ForEach(0..<24, id: \.self) { h in Text(AutoRecording.label(hour: h)).tag(h) }
                    }
                }
                Toggle("Stop on the charger", isOn: $c.hours.stopOnCharger)
            } header: {
                Text("Recording hours")
            } footer: {
                Text("Off by default: Daybook records whenever the watch is off its charger and turns the mic off on the charger. With set hours on, it only records inside them, and you get a tap-to-start reminder at the start time. watchOS won't let it turn the mic on by itself, so it starts when you open Daybook, and reminds you if the watch is off the charger and not recording. If you turn it off, it stays off until you turn it on.")
            }
            Section {
                Button("Send to iPhone now") { c.sendToIPhone() }
            } footer: {
                Text("Audio goes to your iPhone by itself while the watch charges, or any time you tap Send to iPhone. Sending off the charger uses some battery. System recorder can't do speech only.")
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
