import AVFoundation
import EraCore
import Observation

/// Says one sentence in a voice, so that it can be chosen by ear.
@MainActor @Observable
final class VoiceSample: NSObject {
    /// Id of the voice that is heard now.
    private(set) var playing: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private lazy var synthesizer: AVSpeechSynthesizer = {
        let s = AVSpeechSynthesizer()
        // Its own session, so that a running call is not disturbed.
        s.usesApplicationAudioSession = false
        s.delegate = self
        return s
    }()

    private static let text = "Merhaba, form hazır. Göndermeden önce onayını almak istedim."

    func play(_ id: String, rate: Double) {
        stop()
        if id.hasPrefix(Voices.macPrefix) {
            guard playRecording(String(id.dropFirst(Voices.macPrefix.count)), rate: rate) else { return }
        } else {
            let u = AVSpeechUtterance(string: Self.text)
            u.voice = AVSpeechSynthesisVoice(identifier: id)
            u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
            synthesizer.speak(u)
        }
        playing = id
    }

    private func playRecording(_ voice: String, rate: Double) -> Bool {
        guard let d = Voices.recording(Self.text, voice: voice), let b = VoiceDecoder()?.decode(d), let samples = b.floatChannelData?[0] else { return false }
        let session = AVAudioSession.sharedInstance()
        // A running call keeps its session. Otherwise the sample is heard with the silent switch on, like every sample here.
        if session.category != .playAndRecord { try? session.setCategory(.playback, options: .duckOthers) }
        let pcm = (0..<Int(b.frameLength)).map { Int16(max(-1, min(1, samples[$0])) * 32767) }
        player = try? AVAudioPlayer(data: Wav.encode(pcm[...], rate: Int(VoiceCodec.rate)))
        player?.delegate = self
        player?.enableRate = true
        player?.rate = Float(rate)
        return player?.play() == true
    }

    func stop() {
        playing = nil
        synthesizer.stopSpeaking(at: .immediate)
        guard let player else { return }
        player.stop()
        self.player = nil
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// The next one may have begun meanwhile.
    private func finished() { if !synthesizer.isSpeaking, player?.isPlaying != true { stop() } }

    #if DEBUG
    func show(_ id: String?) { playing = id }
    #endif
}

extension VoiceSample: AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in finished() } }
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) { Task { @MainActor in finished() } }
}
