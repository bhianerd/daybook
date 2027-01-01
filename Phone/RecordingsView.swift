import AVFoundation
import SwiftUI

/// Plays the recordings still on this iPhone, so you can hear how the watch sounds.
/// Playback runs on from one clip to the next, through the speaker even with the
/// ringer switch off. Recordings already moved to the NAS aren't listed yet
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
