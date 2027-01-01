import MediaPlayer

/// A sound on the lock screen and in Control Center, where it can be paused without opening the app.
@MainActor
enum NowPlaying {
    struct Sound {
        let title: String
        let seconds: Double
        var at: Double
        /// 0 while it is paused.
        var rate: Float
    }
    /// What the buttons there do.
    struct Actions {
        let play: @MainActor () -> Void
        let pause: @MainActor () -> Void
        let seek: @MainActor (_ seconds: Double) -> Void
    }

    private static var targets: [(MPRemoteCommand, Any)] = []

    static func show(_ sound: Sound, _ actions: Actions) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: sound.title, MPMediaItemPropertyPlaybackDuration: sound.seconds, MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: sound.at, MPNowPlayingInfoPropertyPlaybackRate: sound.rate,
        ]
        guard targets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ act: @escaping @MainActor @Sendable (_ seconds: Double?) -> Void) {
            targets.append((command, command.addTarget { @Sendable event in
                let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
                onMain { act(seconds) }
                return .success
            }))
        }
        on(center.playCommand) { _ in actions.play() }
        on(center.pauseCommand) { _ in actions.pause() }
        on(center.changePlaybackPositionCommand) { if let at = $0 { actions.seek(at) } }
    }

    static func clear() {
        guard !targets.isEmpty else { return }
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
