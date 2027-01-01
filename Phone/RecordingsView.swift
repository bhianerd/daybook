import AVFoundation
import SwiftUI

/// Plays the recordings still on this iPhone, so you can hear how the watch sounds.
/// Playback runs on from one chunk to the next, through the speaker even with the
/// ringer switch off. Recordings already moved to the NAS are locked to your PC's key
/// and can't be played here.
@MainActor
final class ClipPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playing: String?
    private var player: AVAudioPlayer?
    private var queue: [URL] = []

    /// Plays `url`, then each later recording in `after`, oldest first.
    func play(_ url: URL, then after: [URL]) {
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        queue = after
        start(url)
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
        queue = []
    }

    private func start(_ url: URL) {
        guard let p = try? AVAudioPlayer(contentsOf: url) else { next(); return }
        p.delegate = self
        p.play()
        player = p
        playing = url.lastPathComponent
    }

    private func next() {
        guard !queue.isEmpty else { stop(); return }
        start(queue.removeFirst())
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.next() }
    }
}

struct RecordingsView: View {
    @EnvironmentObject private var inbox: PhoneInbox
    @StateObject private var player = ClipPlayer()
    @State private var clips: [(name: String, start: Date)] = []

    var body: some View {
        List {
            if clips.isEmpty {
                Text("No recordings on this iPhone yet. Put the watch on its charger near the iPhone and open Daybook on the watch to bring them over.")
                    .foregroundStyle(.secondary)
            }
            ForEach(clips, id: \.name) { clip in
                Button {
                    if player.playing == clip.name {
                        player.stop()
                    } else {
                        // Newest first on screen, but playback carries on forward in time.
                        let later = clips.filter { $0.start > clip.start }.sorted { $0.start < $1.start }
                            .map { inbox.audioDir.appendingPathComponent($0.name) }
                        player.play(inbox.audioDir.appendingPathComponent(clip.name), then: later)
                    }
                } label: {
                    HStack {
                        Image(systemName: player.playing == clip.name ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                        Text(clip.start.formatted(date: .abbreviated, time: .standard))
                    }
                }
                .accessibilityIdentifier("clip-\(clip.name)")
                .accessibilityValue(player.playing == clip.name ? "playing" : "stopped")
            }
            Section {
                Text("Recordings already sent to your NAS are locked to your PC's key, so they can't be played on this iPhone.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Listen")
        .onAppear(perform: load)
        .onDisappear { player.stop() }
        .refreshable { load() }
    }

    private func load() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: inbox.audioDir.path)) ?? []
        clips = names.compactMap { n in ChunkName.parse(n).map { (n, $0.start) } }.sorted { $0.start > $1.start }
    }
}
