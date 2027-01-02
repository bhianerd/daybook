import SwiftUI
import UIKit

/// First-run setup on the iPhone, one thing per screen. Steps already done are skipped,
/// so an update only shows what's left. Settings > Run setup again starts it over.
enum Onboarding {
    static let doneKey = "onboarding.done"

    enum Step: Int, CaseIterable { case welcome, permissions, nas, watch }

    /// Where to start: at the first step not done yet. Someone who used Daybook before
    /// (a NAS address, permissions asked or recordings) skips the welcome.
    @MainActor
    static func steps(inbox: PhoneInbox, nas: NASUploader, places: PlaceLogger, context: DayContext,
                      fromScratch: Bool) -> [Step] {
        if fromScratch { return Step.allCases }
        let usedBefore = !nas.settings.baseURL.isEmpty || context.asked || inbox.chunkCount > 0
        var out: [Step] = usedBefore ? [] : [.welcome]
        if !context.asked { out.append(.permissions) }  // Allow asks for location and the rest together
        if !(nas.isSetUp && nas.state.signIn == .ok) { out.append(.nas) }
        out.append(.watch)
        return out
    }
}

struct OnboardingView: View {
    @EnvironmentObject private var inbox: PhoneInbox
    @EnvironmentObject private var nas: NASUploader
    @EnvironmentObject private var places: PlaceLogger
    @EnvironmentObject private var context: DayContext
    let done: () -> Void

    @State private var steps: [Onboarding.Step] = []
    @State private var index = 0

    var body: some View {
        NavigationStack {
            Group {
                if steps.indices.contains(index) {
                    switch steps[index] {
                    case .welcome: WelcomeStep(next: next)
                    case .permissions: PermissionsStep(next: next)
                    case .nas: NASStep(next: next)
                    case .watch: WatchStep(next: next)
                    }
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal, 24)
            .toolbar {
                if steps.count > 1 {
                    ToolbarItem(placement: .principal) {
                        Text("Step \(index + 1) of \(steps.count)").font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("onboardingStep")
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .onAppear {
            guard steps.isEmpty else { return }
            let fromScratch = UserDefaults.standard.bool(forKey: "onboarding.fromScratch")
            UserDefaults.standard.removeObject(forKey: "onboarding.fromScratch")
            steps = Onboarding.steps(inbox: inbox, nas: nas, places: places, context: context, fromScratch: fromScratch)
        }
    }

    private func next() {
        if index + 1 < steps.count { withAnimation { index += 1 } } else { done() }
    }
}

// MARK: - Steps

/// The shared layout: a symbol, a title, a few lines, then the buttons at the bottom.
private struct StepPage<Content: View, Buttons: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(.tint)
                        .padding(.top, 24)
                    Text(title).font(.largeTitle.bold())
                        .accessibilityIdentifier("onboardingTitle")
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 10) { buttons }
                .padding(.vertical, 16)
        }
    }
}

private struct WelcomeStep: View {
    let next: () -> Void

    var body: some View {
        StepPage(symbol: "applewatch.radiowaves.left.and.right", title: "Your day, remembered") {
            Text("Your Apple Watch records your conversations while you wear it. The recordings are locked so only you can open them, and saved to your NAS. Later, your PC turns them into notes under your journal.")
            Label("Tell people you're recording. In California, everyone in a private conversation has to agree.",
                  systemImage: "person.2.wave.2")
                .font(.callout).foregroundStyle(.secondary)
        } buttons: {
            Button("Continue", action: next).buttonStyle(.borderedProminent).controlSize(.large)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("onboardingNext")
        }
    }
}

private struct PermissionsStep: View {
    @EnvironmentObject private var places: PlaceLogger
    @EnvironmentObject private var context: DayContext
    let next: () -> Void

    var body: some View {
        StepPage(symbol: "checklist", title: "Add context to your day") {
            Text("Daybook can add a little context to each day. iOS asks for each one next; say yes to the ones you want.")
            reason("location", "Places you visit", "Where you spent time. Choose Always Allow so it works with the app closed.")
            reason("calendar", "Calendar", "Which event each conversation was part of.")
            reason("figure.run", "Workouts", "Your workouts from Health. Daybook never writes to Health.")
            reason("photo", "Photo times", "When you took photos. Never the photos themselves.")
        } buttons: {
            Button("Allow") {
                places.askIfNeeded()
                Task { await context.askAllOnce(); next() }
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .accessibilityIdentifier("onboardingNext")
            Button("Not now", action: next).accessibilityIdentifier("onboardingSkip")
        }
    }

    private func reason(_ symbol: String, _ title: String, _ why: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(why).font(.callout).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).frame(width: 28)
        }
    }
}

private struct NASStep: View {
    @EnvironmentObject private var nas: NASUploader
    let next: () -> Void
    @State private var password = ""
    @State private var checking = false

    private var connected: Bool { nas.isSetUp && nas.state.signIn == .ok }

    var body: some View {
        StepPage(symbol: "externaldrive.connected.to.line.below", title: "Connect your NAS") {
            Text("Recordings move from your iPhone to your NAS while the iPhone charges. Use the address of the daybook folder, with Tailscale on.")
            VStack(spacing: 10) {
                TextField("http://your-nas.your-tailnet.ts.net:5005/daybook", text: $nas.settings.baseURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("nasAddress")
                TextField("NAS user name", text: $nas.settings.username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("nasUser")
                SecureField(nas.hasPassword ? "Password saved (type to change)" : "NAS password", text: $password)
                    .accessibilityIdentifier("nasPassword")
            }
            .textFieldStyle(.roundedBorder)
        } buttons: {
            // With the buttons, so it's never hidden under them or the keyboard.
            if checking {
                ProgressView("Checking the sign-in…")
            } else if nas.state.hasAddress && nas.state.hasPassword {
                Label(nas.state.headline, systemImage: connected ? "checkmark.circle.fill"
                                                                 : (nas.state.isProblem ? "xmark.circle.fill" : "clock"))
                    .foregroundStyle(connected ? Color.green : (nas.state.isProblem ? Color.orange : Color.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("nasResult")
            }
            if connected {
                Button("Next", action: next).buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("onboardingNext")
            } else {
                Button("Test the sign-in") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    Task {
                        checking = true
                        if !password.isEmpty, nas.setPassword(password) == nil { password = "" }
                        await nas.checkSignIn()
                        checking = false
                    }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(checking || nas.settings.baseURL.isEmpty || nas.settings.username.isEmpty
                          || (password.isEmpty && !nas.hasPassword))
                .accessibilityIdentifier("nasTest")
                Button("Not now", action: next).accessibilityIdentifier("onboardingSkip")
            }
        }
    }
}

private struct WatchStep: View {
    @EnvironmentObject private var inbox: PhoneInbox
    @StateObject private var player = ClipPlayer()
    let next: () -> Void
    @State private var startedAt = Date()

    /// The newest recording that reached the iPhone since this screen opened.
    private var newest: URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: inbox.audioDir.path)) ?? []
        guard let last = inbox.lastReceived, last >= startedAt else { return nil }
        return names.filter { ChunkName.parse($0) != nil }.max().map { inbox.audioDir.appendingPathComponent($0) }
    }

    var body: some View {
        StepPage(symbol: "applewatch", title: "Try it with your watch") {
            step(1, "Open Daybook on your watch. Off the charger, it starts recording by itself (or tap Start).")
            step(2, "Say a few words for about 10 seconds.")
            step(3, "Tap Send to iPhone on the watch, or tap Get it from the watch below.")
            if let url = newest {
                Button {
                    if player.playing == nil { player.play(url, then: []) } else { player.stop() }
                } label: {
                    Label(player.playing == nil ? "Got it. Tap to listen." : "Playing…",
                          systemImage: player.playing == nil ? "play.circle.fill" : "pause.circle.fill")
                        .font(.headline)
                }
                .accessibilityIdentifier("onboardingPlay")
            } else if let line = inbox.copyLine ?? inbox.copyNote {
                Text(line).font(.callout).foregroundStyle(.secondary)
            }
        } buttons: {
            if newest != nil {
                Button("Done", action: next).buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("onboardingNext")
            } else {
                Button("Get it from the watch") { inbox.askWatchToSend() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("getFromWatch")
                Button("Skip for now", action: next).accessibilityIdentifier("onboardingSkip")
            }
        }
        .onDisappear { player.stop() }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Text("\(n)").font(.headline).frame(width: 28, height: 28).background(.tint.opacity(0.2), in: Circle())
        }
    }
}
