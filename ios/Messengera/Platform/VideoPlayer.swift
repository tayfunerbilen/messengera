import AVFoundation
import EraCore
import SwiftUI

/// Plays one video at a time, for the whole app. Its sound is heard in silent mode too.
@MainActor @Observable
final class VideoPlayer {
    /// The one on the screen, also while it is loading.
    private(set) var current: String?
    /// Nil while it is loading.
    private(set) var player: AVPlayer?
    private(set) var isPlaying = false
    /// In seconds.
    private(set) var length = 0.0
    /// Why the last one could not be shown.
    private(set) var failed: (id: String, why: ImageStore.Failure)?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var watched: [NSKeyValueObservation] = []
    /// It goes on when the finger is lifted.
    @ObservationIgnored private var isHeld = false
    /// Where each one was left.
    @ObservationIgnored private var places: [String: CMTime] = [:]

    var seconds: Double { player?.currentTime().seconds ?? 0 }
    func isLoading(_ id: String) -> Bool { current == id && player == nil }

    /// Does nothing during a call, whose sound it would take away.
    func start(_ id: String, load: @escaping @Sendable () async throws -> URL) {
        guard !SoundSession.isInCall(), current != id else { return }
        stop()
        current = id
        failed = nil
        loading = Task {
            do {
                let item = AVPlayerItem(url: try await load()), length = (try? await item.asset.load(.duration).seconds) ?? 0
                guard !Task.isCancelled else { return }
                let isOpen = (try? await SoundSession.activated(.playback, for: self)) != nil
                // It was closed, or a call came while it was loading.
                guard !Task.isCancelled else { return }
                guard isOpen else { return stop() }
                self.length = length
                await play(item, id)
            } catch {
                guard !Task.isCancelled else { return }
                fail(error as? ImageStore.Failure ?? .offline)
            }
        }
    }

    private func play(_ item: AVPlayerItem, _ id: String) async {
        let p = AVPlayer(playerItem: item)
        if let at = places[id] { await p.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero) }
        guard !Task.isCancelled else { return }
        player = p
        observers = [NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stop()
                self?.places[id] = nil
            }
        }]
        watched = [
            // The system pauses it too: for an alarm, or when the headphones are taken off.
            p.observe(\.timeControlStatus) { [weak self] p, _ in onMain { if self?.player === p { self?.isPlaying = p.timeControlStatus != .paused } } },
            item.observe(\.status) { [weak self] item, _ in onMain { if item.status == .failed, self?.player?.currentItem === item { self?.fail(.unreadable) } } },
        ]
        p.play()
        isPlaying = true
    }

    private func fail(_ why: ImageStore.Failure) {
        let id = current
        stop()
        if let id { failed = (id, why) }
    }

    func toggle() { if isPlaying { player?.pause() } else { player?.play() } }

    /// While a finger looks for another place.
    func hold() {
        isHeld = isPlaying
        player?.pause()
    }

    func seek(to seconds: Double) async {
        await player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func letGo() {
        if isHeld { player?.play() }
        isHeld = false
    }

    /// Goes on from here the next time.
    func stop() {
        loading?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        watched = []
        if let current, let player {
            player.pause()
            places[current] = player.currentTime()
        }
        SoundSession.release(by: self)
        player = nil
        current = nil
        isPlaying = false
        isHeld = false
    }
}

extension VideoPlayer: SoundUser {
    func giveWay() { stop() }
}

/// The moving picture without any controls. Those of AVKit bring a second button to close and others of their own, which cannot be taken away.
struct VideoScreen: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> Screen { Screen() }
    func updateUIView(_ view: Screen, context: Context) { (view.layer as? AVPlayerLayer)?.player = player }
    static func dismantleUIView(_ view: Screen, coordinator: ()) { (view.layer as? AVPlayerLayer)?.player = nil }

    final class Screen: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
}
