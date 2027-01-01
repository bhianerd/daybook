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
                    if let m = c.lastMessage, c.lastMessageWarns {
                        Label(m, systemImage: "exclamationmark.triangle.fill")
                            .font(Theme.body())
                            .foregroundStyle(Theme.warning)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("lastMessage")
                    }
                    SendButton()
                    if recording {
                        Button(action: c.keepThisConversation) {
                            Label("Keep this conversation", systemImage: "bookmark.fill")
                                .font(Theme.body(.footnote).weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .tint(Theme.warning)
                        .accessibilityIdentifier("keepButton")
                    }
                    NavigationLink { SettingsView() } label: {
                        MenuRow(title: "Settings", symbol: "gearshape.fill", tint: .gray)
                    }
                    .accessibilityIdentifier("settings")
                    // For the UI tests only: how many clips are waiting on the watch.
                    Color.clear.frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityIdentifier("chunkCount")
                        .accessibilityLabel("Chunks: \(c.chunkCount)")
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
                    Image(systemName: recording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 26, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(recording ? "Stop" : (c.status == .interrupted ? "Resume" : "Start"))
                        .font(Theme.title(.headline))
                }
                .foregroundStyle(recording ? .white : .black)
            }
            .frame(width: 108, height: 108)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact, trigger: recording)
        .accessibilityIdentifier("recordButton")
        .accessibilityLabel(recording ? "Stop recording" : "Start recording")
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

/// What Daybook is doing, in a word, and one plain line under it.
private struct StatusLine: View {
    @EnvironmentObject private var c: RecorderController

    private var title: String {
        switch c.status {
        case .recording: return "Recording"
        case .interrupted: return "Stopped"
        case .failed: return "Can't record"
        case .idle: return c.charging ? "On charger" : "Off"
        }
    }

    private var detail: String? {
        switch c.status {
        case .recording:
            switch c.settings.mode {
            case .speech: return c.hearingSpeech ? "Saving: someone's talking" : "Listening for voices"
            case .all: return "Saving everything"
            case .listen, .gateOnly: return "Battery test: saving nothing"
            }
        case .interrupted: return "A call or Siri stopped the mic. Tap Resume."
        case .failed(let why): return why
        case .idle:
            if c.charging { return "Mic off while charging. It starts when you open Daybook off the charger." }
            return c.offByUser ? "You turned it off. Tap Start to record." : "Tap Start to record."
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
                Text(title)
                    .font(Theme.title(.headline))
                    .accessibilityIdentifier("statusLabel")
                if c.status == .recording, let start = c.startedAt {
                    Text(start, style: .timer).font(Theme.title(.headline).monospacedDigit())
                }
            }
            if let detail {
                Text(detail)
                    .font(Theme.body())
                    .foregroundStyle(c.status == .interrupted || isFailed ? Theme.warning : .secondary)
                    .multilineTextAlignment(.center)
            }
            if c.notSaving {
                Label("Not saving audio: storage may be full. Open Daybook on your iPhone and copy it over.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.body())
                    .foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("notSavingLabel")
            }
        }
    }

    private var isFailed: Bool { if case .failed = c.status { return true } else { return false } }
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
            Section {
                Picker("Save", selection: $c.settings.mode) {
                    Text("When people talk").tag(RecorderSettings.Mode.speech)
                    Text("Everything").tag(RecorderSettings.Mode.all)
                }
                .disabled(c.autoTest != nil)
                Toggle("Only during set hours", isOn: $c.hours.enabled)
                    .accessibilityIdentifier("hoursToggle")
                if c.hours.enabled {
                    Picker("From", selection: $c.hours.startHour) {
                        ForEach(0..<24, id: \.self) { h in Text(AutoRecording.label(hour: h)).tag(h) }
                    }
                    Picker("Until", selection: $c.hours.endHour) {
                        ForEach(0..<24, id: \.self) { h in Text(AutoRecording.label(hour: h)).tag(h) }
                    }
                }
            } header: {
                Text("Recording")
            } footer: {
                Text("Daybook records whenever the watch is off its charger, and the mic is off on the charger. watchOS only lets the mic start while Daybook is open, so open it (or tap the widget) after charging. If you turn it off, it stays off until you tap Start.")
            }
            Section {
                NavigationLink("Delete recordings") { DeleteView() }
            } footer: {
                Text("Tell people you're recording. In California, everyone in a private conversation has to agree.")
            }
            Section {
                NavigationLink("Battery test") { TestView() }
                    .accessibilityIdentifier("batteryTest")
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
            } header: {
                Text("Testing")
            } footer: {
                Text(c.autoTest != nil ? "The battery test is running, so these are locked until it ends."
                                       : "For trying things out. The defaults are best for every day. System recorder can't save only when people talk.")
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
