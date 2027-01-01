import AVFoundation
import SwiftUI

/// The iPhone's home screen: one status line, then the recordings on this iPhone by day,
/// in stretches of time. Settings sit behind the gear.
struct HomeView: View {
    @EnvironmentObject private var inbox: PhoneInbox
    @EnvironmentObject private var nas: NASUploader
    @StateObject private var player = ClipPlayer()
    @AppStorage(Onboarding.doneKey) private var onboardingDone = false
    @State private var stretches: [Stretch] = []
    @State private var showNAS = false

    private var waitingSeconds: TimeInterval { stretches.reduce(0) { $0 + $1.seconds } }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if stretches.isEmpty {
                    Section {
                        Text(nas.isSetUp
                             ? "Nothing waiting on this iPhone. Recordings already on your NAS will show here in a later update."
                             : "No recordings yet. On your watch, open Daybook, then tap Send to iPhone.")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(days, id: \.self) { day in
                    Section(day.formatted(.dateTime.weekday(.wide).month().day())) {
                        ForEach(stretches.filter { Calendar.current.isDate($0.start, inSameDayAs: day) }.reversed(), id: \.id) { s in
                            stretchRow(s)
                        }
                    }
                }
            }
            .navigationTitle("Daybook")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsScreen() } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                        .accessibilityIdentifier("settings")
                }
            }
            .navigationDestination(isPresented: $showNAS) { NASSettingsView() }
            .refreshable { load() }
            .onAppear(perform: load)
            .onChange(of: inbox.chunkCount) { _, _ in load() }
            .onDisappear { player.stop() }
        }
        .fullScreenCover(isPresented: Binding(get: { !onboardingDone }, set: { if !$0 { onboardingDone = true } })) {
            OnboardingView { onboardingDone = true; load() }
        }
    }

    private var days: [Date] {
        Array(Set(stretches.map { Calendar.current.startOfDay(for: $0.start) })).sorted(by: >)
    }

    @ViewBuilder private var statusSection: some View {
        let line = HomeStatus.line(nas: nas.state, waitingSeconds: waitingSeconds, waitingClips: inbox.chunkCount)
        Section {
            Button {
                if line.needsYou || !nas.isSetUp { showNAS = true }
            } label: {
                Label(line.text, systemImage: line.needsYou ? "exclamationmark.triangle.fill"
                                                            : (inbox.chunkCount == 0 ? "checkmark.icloud" : "arrow.up.circle"))
                    .foregroundStyle(line.needsYou ? Color.orange : Color.primary)
            }
            .accessibilityIdentifier("homeStatus")
            if nas.isSetUp && inbox.chunkCount > 0 {
                Button("Send to the NAS now") {
                    Task { await nas.uploadAll(from: inbox.audioDir, manual: true); inbox.refresh() }
                }
                .disabled(nas.busy)
            }
            Button {
                inbox.askWatchToSend()
            } label: {
                Label("Get recordings from the watch", systemImage: "applewatch.and.arrow.forward")
            }
            .accessibilityIdentifier("askWatchToSend")
            if let line = inbox.copyLine ?? inbox.copyNote {
                Text(line).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func stretchRow(_ s: Stretch) -> some View {
        let playing = player.playing.map { name in s.clips.contains { $0.name == name } } ?? false
        return Button {
            if playing { player.stop() } else {
                let urls = s.clips.map { inbox.audioDir.appendingPathComponent($0.name) }
                player.play(urls[0], then: Array(urls.dropFirst()))
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(s.start.formatted(date: .omitted, time: .shortened)) to \(s.end.formatted(date: .omitted, time: .shortened))")
                    Text(Stretch.length(s.seconds)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("stretch-\(s.id)")
        .accessibilityValue(playing ? "playing" : "stopped")
    }

    private func load() {
        inbox.refresh()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: inbox.audioDir.path)) ?? []
        let clips: [Stretch.Clip] = names.compactMap { n in
            guard let parsed = ChunkName.parse(n) else { return nil }
            let url = inbox.audioDir.appendingPathComponent(n)
            let seconds = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
            return Stretch.Clip(name: n, start: parsed.start, seconds: seconds)
        }
        stretches = Stretch.group(clips)
    }
}
