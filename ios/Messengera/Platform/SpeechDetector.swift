import AVFoundation
import EraCore
import SoundAnalysis

/// Tells a voice from a door, steps, music or a cough, which are all loud. Uses the sound classifier of iOS, so nothing leaves the phone.
protocol SpeechDetecting: AnyObject {
    /// `end`: number of the last sample that was looked at, counted over everything added. On any thread.
    var onResult: @Sendable (_ isVoice: Bool, _ end: Int) -> Void { get set }
    /// 16 kHz.
    func add(_ samples: [Int16])
}

final class SpeechDetector: NSObject, SpeechDetecting, SNResultsObserving, @unchecked Sendable {
    /// Set once, before the first sample.
    var onResult: @Sendable (Bool, Int) -> Void = { _, _ in }
    let q = DispatchQueue(label: "era.voice-detector", qos: .userInitiated)
    private let analyzer: SNAudioStreamAnalyzer
    private var position = 0
    private static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Wav.rate), channels: 1, interleaved: true)!
    /// Of 519 noises 2 reach it, of 86 beginnings of sentences and short words 85.
    static let confidence = 0.55

    override init() {
        analyzer = SNAudioStreamAnalyzer(format: Self.format)
        super.init()
        do {
            let r = try SNClassifySoundRequest(classifierIdentifier: .version1)
            // The shortest it takes, ten times a second.
            r.windowDuration = CMTime(value: CMTimeValue(Wav.rate / 2), timescale: CMTimeScale(Wav.rate))
            r.overlapFactor = 0.8
            try analyzer.add(r, withObserver: self)
        } catch { Log.call.error("voice detector: \(error.localizedDescription, privacy: .public)") }
    }

    func add(_ samples: [Int16]) {
        q.async { [self] in
            guard let b = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            b.frameLength = b.frameCapacity
            samples.withUnsafeBufferPointer { b.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            analyzer.analyze(b, atAudioFramePosition: AVAudioFramePosition(position))
            position += samples.count
        }
    }

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        onResult((r.classification(forIdentifier: "speech")?.confidence ?? 0) >= Self.confidence, Int((r.timeRange.end.seconds * Double(Wav.rate)).rounded()))
    }

    func request(_ request: any SNRequest, didFailWithError error: any Error) {
        Log.call.error("voice detector: \(error.localizedDescription, privacy: .public)")
    }
}
