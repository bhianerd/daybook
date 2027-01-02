import AVFoundation
import SwiftUI

/// The iPhone's home screen: one status line, then the recordings on this iPhone by day,
/// in stretches of time. Settings sit behind the gear.
struct HomeView: View {
    @EnvironmentObject private var inbox: PhoneInbox
    @EnvironmentObject private var nas: NASUploader
    @StateObject private var player = ClipPlayer()
    @StateObject private var library = NASLibrary.shared
    @AppStorage(Onboarding.doneKey) private var onboardingDone = false
    @AppStorage("key.backupChecked") private var backupChecked = false
    @State private var stretches: [Stretch] = []
    @State private var sources: [String: Source] = [:]
    @State private var preparing: String?
    @State private var playError: String?
    @State private var showNAS = false

    /// Where a clip can be played from, best first.
    enum Source { case waiting, kept, nas(NASLibrary.RemoteClip) }

    private var waitingSeconds: TimeInterval {
        stretches.flatMap(\.clips).filter { if case .waiting = sources[$0.name] { return true } else { return false } }
            .reduce(0) { $0 + $1.seconds }
    }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                keyWarningSection
                if stretches.isEmpty {
                    Section {
                        Text(library.loading ? "Loading your recordings from the NAS…"
                             : "No recordings yet. On your watch, open Daybook, then tap Send to iPhone.")
                            .foregroundStyle(.secondary)
                    }
                }
                if let p = library.problem ?? playError {
                    Section { Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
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
            .refreshable { await library.refresh(); load() }
            .onAppear { load(); Task { await library.refresh(); load() } }
            .onChange(of: library.clips) { _, _ in load() }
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

    @ViewBuilder private var keyWarningSection: some View {
        if let warning = HomeStatus.keyWarning(keyReady: nas.state.keyReady, synced: nas.state.keySynced,
                                               pcPaired: nas.pcPaired, acknowledged: backupChecked) {
            Section {
                Label(warning, systemImage: "key.fill").foregroundStyle(.orange)
                    .accessibilityIdentifier("keyWarning")
                if nas.state.keySynced {
                    Button("iCloud Keychain is on") { backupChecked = true }
                        .accessibilityIdentifier("keyBackupChecked")
                }
                Button("Pair my PC") { showNAS = true }
            } footer: {
                Text("iCloud Keychain is in Settings > your name > iCloud > Passwords and Keychain. Daybook can't see that setting itself.")
            }
        }
    }

    private func stretchRow(_ s: Stretch) -> some View {
        let playing = player.playing.map { name in s.clips.contains { $0.name == name } } ?? false
        let waiting = s.clips.contains { if case .waiting = sources[$0.name] { return true } else { return false } }
        return Button {
            if playing || preparing == s.id { player.stop(); preparing = nil } else { play(s) }
        } label: {
            HStack(spacing: 12) {
                if preparing == s.id {
                    ProgressView().frame(width: 28)
                } else {
                    Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.title2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.timeRange { $0.formatted(date: .omitted, time: .shortened) })
                    Text(Stretch.length(s.seconds) + (waiting ? " · waiting to upload" : ""))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("stretch-\(s.id)")
        .accessibilityValue(playing ? "playing" : (preparing == s.id ? "loading" : "stopped"))
    }

    /// Plays a stretch: files on the iPhone right away, NAS files fetched and opened first.
    private func play(_ s: Stretch) {
        player.stop()
        playError = nil
        preparing = s.id
        Task {
            var urls: [URL] = []
            do {
                for c in s.clips {
                    guard preparing == s.id else { return }  // tapped again to cancel
                    urls.append(try await file(for: c.name))
                }
            } catch {
                playError = "Couldn't play that recording: \(error.localizedDescription)"
            }
            guard preparing == s.id else { return }
            preparing = nil
            if let first = urls.first { player.play(first, then: Array(urls.dropFirst())) }
        }
    }

    private func file(for name: String) async throws -> URL {
        switch sources[name] {
        case .waiting?: return inbox.audioDir.appendingPathComponent(name)
        case .kept?: return PhoneInbox.uploadedDir.appendingPathComponent(name)
        case .nas(let clip)?: return try await library.localFile(for: clip)
        case nil: throw NASLibrary.LibraryError.notSealed
        }
    }

    /// Everything playable: waiting on the iPhone, kept after upload, and on the NAS.
    private func load() {
        inbox.refresh()
        var src: [String: Source] = [:]
        var clips: [String: Stretch.Clip] = [:]
        func addLocal(_ dir: URL, _ source: Source) {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where src[n] == nil {
                guard let parsed = ChunkName.parse(n) else { continue }
                let url = dir.appendingPathComponent(n)
                let seconds = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
                src[n] = source
                clips[n] = Stretch.Clip(name: n, start: parsed.start, seconds: seconds)
            }
        }
        addLocal(inbox.audioDir, .waiting)
        addLocal(PhoneInbox.uploadedDir, .kept)
        for r in library.clips where src[r.name] == nil {
            guard let parsed = ChunkName.parse(r.name) else { continue }
            src[r.name] = .nas(r)
            clips[r.name] = Stretch.Clip(name: r.name, start: parsed.start, seconds: r.seconds)
        }
        sources = src
        stretches = Stretch.group(Array(clips.values))
    }
}
