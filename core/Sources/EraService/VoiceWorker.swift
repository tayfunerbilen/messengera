import EraCore
import Foundation

/// Makes speech on the Mac.
public protocol SpeechMaker: Sendable {
    /// Those of the current language. Empty while no model for it is installed.
    var voices: [MacVoice] { get }
    /// Loads the model, so that the first sentence is not the slow one.
    func prepare(voice: String)
    /// A new text stops the one before.
    func speak(_ text: String, voice: String) -> AsyncThrowingStream<SpeechPiece, Error>
    /// Makes and keeps the sound of a text that may be spoken soon. `speak` uses it for a text that begins with it, also while it is
    /// still being made. It never holds up what is being spoken; of several texts the newest is made first.
    func makeAhead(_ text: String, voice: String)
}

public extension SpeechMaker {
    func makeAhead(_ text: String, voice: String) {}
}

/// At most a second of sound.
public struct SpeechPiece: Sendable, Equatable {
    /// `VoiceCodec` packets.
    public var audio: Data
    /// So many Characters of the text have been said at the end of this piece. Only on a piece that ends a sentence.
    public var textEnd: Int?
    public init(audio: Data, textEnd: Int? = nil) { self.audio = audio; self.textEnd = textEnd }
}

/// Decides which sentence is made next: first what is being spoken, then what may be spoken soon, then what is said in most calls.
/// The model stays loaded for some minutes after the last call, because the Turkish one takes over 1 GB of memory and some seconds.
final class VoiceWorker: SpeechMaker, @unchecked Sendable {
    enum Failure: Error { case notInstalled, ended, refused }

    private let q: DispatchQueue
    private let engine: any SoundEngine
    // Everything below is touched on `q` only.
    private var cache = SoundCache()
    private var lastId: UInt32 = 0
    private var speech: Speech?
    private var making: (id: UInt32, sound: SpokenSound)?
    /// The last one is next.
    private var ahead: [SpokenSound] = []
    /// The voice in which the usual sentences are kept ready.
    private var usualVoice: String?
    private var restTimer: DispatchWorkItem?

    private struct Speech {
        let id: UInt32
        let parts: [(sound: SpokenSound, end: Int)]
        let encoder: VoiceEncoder
        let out: AsyncThrowingStream<SpeechPiece, Error>.Continuation
        var part = 0
        /// Bytes of this part that are on their way.
        var sent = 0
    }

    private static let restAfter = 600.0
    private static let second = 48_000
    /// Between two sentences; the model leaves a little silence of its own.
    private static let pause = Data(count: second * 35 / 100 / 2 * 2)
    private static let maxAhead = 40

    /// Said in most calls. The words of `RequestConversation` and `Calls`; one that is missing here is only a little later.
    static func usual(_ l: Language) -> [String] { l == .tr ? usualTurkish : usualEnglish }
    private static let usualTurkish = ["Başka bir şey var mı?", "Görüşmek üzere.", "Onayını aldım, devam ediyorum.", "Tamam, bunu yapmıyorum.",
                                       "Onaylıyor musun?", "Cevabını aldım, devam ediyorum.", "Notunu aldım, ona göre devam ediyorum.", "Merhaba, seni dinliyorum.",
                                       "Bir konu daha var.", "Tamam, hepsini aldım.", "Tamam, söylediklerini ilettim.", "Seni duyamadım.", "Söylediğini duyamadım.",
                                       "Bunu tam anlayamadım.", "Ne yapmamı istersin?", "Tamam, ilettim.", "Hemen bakıyorum.", "Hâlâ bakıyorum.", "Cevabını sohbetten de yazabilirsin."]
    private static let usualEnglish = ["Anything else?", "Talk to you soon.", "Got your approval, I'm going ahead.", "Okay, I won't do that.", "Do you approve?",
                                       "Got your answer, I'll keep going.", "Got your note, I'll go on from there.", "Hi, I'm listening.", "There's one more thing.",
                                       "Okay, I got all of that.", "Okay, I passed on what you said.", "Okay, I passed it on.", "I didn't hear you.", "I couldn't make that out.",
                                       "I didn't quite get that.", "What would you like me to do?", "Let me check.", "Still looking.", "You can also answer in the chat."]

    convenience init(home: EraHome, log: EraLog) {
        let q = DispatchQueue(label: "era.voice", qos: .userInteractive)
        self.init(engine: VoiceProcess(home: home, log: log, queue: q), queue: q)
    }

    init(engine: any SoundEngine, queue: DispatchQueue) {
        self.engine = engine
        q = queue
        engine.received = { [weak self] id, kind, data in self?.received(id, kind, data) }
        engine.ended = { [weak self] in self?.engineEnded() }
    }

    var voices: [MacVoice] { engine.voices.filter { ($0.language ?? .tr) == .current } }

    func prepare(voice: String) {
        q.async {
            guard !self.wouldInterrupt(voice) else { return }
            _ = self.wake(voice)
            self.makeNext()
        }
    }

    func speak(_ text: String, voice: String) -> AsyncThrowingStream<SpeechPiece, Error> {
        AsyncThrowingStream { out in
            q.async {
                self.finish(Failure.ended)
                let parts = SpeechPart.split(text, Self.language(of: voice)).map { (sound: self.cache.sound(.init(voice: voice, text: $0.text)), end: $0.end) }
                guard !parts.isEmpty else { return out.finish() }
                guard self.wake(voice) || parts.allSatisfy(\.sound.isDone), let encoder = VoiceEncoder() else { return out.finish(throwing: Failure.notInstalled) }
                self.lastId += 1
                let id = self.lastId
                self.usualVoice = voice
                self.speech = Speech(id: id, parts: parts, encoder: encoder, out: out)
                out.onTermination = { reason in
                    guard case .cancelled = reason else { return }
                    self.q.async {
                        guard self.speech?.id == id else { return }
                        self.speech = nil
                        self.makeNext()
                    }
                }
                self.makeNext()
                self.sendReady()
            }
        }
    }

    func makeAhead(_ text: String, voice: String) {
        q.async {
            guard !self.wouldInterrupt(voice), self.wake(voice) else { return }
            self.usualVoice = voice
            let new = SpeechPart.split(text, Self.language(of: voice)).map { self.cache.sound(.init(voice: voice, text: $0.text)) }.filter { !$0.isDone }
            self.ahead.removeAll { s in new.contains { $0 === s } }
            self.ahead = Array((self.ahead + new.reversed()).suffix(Self.maxAhead))
            self.makeNext()
        }
    }

    /// Another model would end what is being said.
    private func wouldInterrupt(_ voice: String) -> Bool { speech != nil && !engine.isAwake(voice) }
    private static func language(of voice: String) -> Language { VoiceModel.of(voice: voice)?.language ?? .tr }

    // MARK: Order

    private func makeNext() {
        let wanted = speech.flatMap { s in s.parts[s.part...].first { !$0.sound.isDone }?.sound } ?? ahead.last ?? nextUsual()
        let next = wanted.flatMap { engine.isAwake($0.key.voice) ? $0 : nil }
        if let m = making {
            if m.sound === next { return }
            // It begins anew when its turn comes.
            m.sound.samples = Data()
            making = nil
            if next == nil { return engine.make(id: m.id, voice: m.sound.key.voice, text: "") }
        }
        guard let next else { return }
        lastId += 1
        making = (lastId, next)
        engine.make(id: lastId, voice: next.key.voice, text: next.key.text)
    }

    private func nextUsual() -> SpokenSound? {
        guard let v = usualVoice, let text = Self.usual(Self.language(of: v)).first(where: { !cache.has(.init(voice: v, text: $0)) }) else { return nil }
        return cache.sound(.init(voice: v, text: text))
    }

    private func received(_ id: UInt32, _ kind: UInt8, _ data: Data) {
        guard let m = making, m.id == id else { return }
        switch kind {
        case VoiceWorkerScript.audio: m.sound.samples.append(data)
        case VoiceWorkerScript.end:
            m.sound.isDone = true
            making = nil
            ahead.removeAll { $0 === m.sound }
            cache.trim()
            // The next sentence is begun before this one is packed.
            makeNext()
        default:
            making = nil
            drop(m.sound)
            if usualVoice == m.sound.key.voice, Self.usual(Self.language(of: m.sound.key.voice)).contains(m.sound.key.text) { usualVoice = nil }
            if speech?.parts.contains(where: { $0.sound === m.sound }) == true { finish(Failure.refused) }
            makeNext()
        }
        sendReady()
    }

    private func drop(_ s: SpokenSound) {
        ahead.removeAll { $0 === s }
        cache.forget(s.key)
    }

    private func engineEnded() {
        if let m = making { drop(m.sound) }
        making = nil
        ahead = []
        if speech?.parts.allSatisfy(\.sound.isDone) == false { finish(Failure.ended) }
    }

    // MARK: On its way

    private func sendReady() {
        while var s = speech {
            let (sound, end) = s.parts[s.part]
            while s.sent < sound.samples.count {
                let from = sound.samples.startIndex + s.sent
                let piece = sound.samples[from..<min(from + Self.second, sound.samples.endIndex)]
                s.sent += piece.count
                let packets = s.encoder.encode(Data(piece))
                if !packets.isEmpty { s.out.yield(SpeechPiece(audio: packets)) }
            }
            guard sound.isDone else { return speech = s }
            let isLast = s.part == s.parts.count - 1
            s.out.yield(SpeechPiece(audio: s.encoder.encode(isLast ? Data() : Self.pause, isLast: isLast), textEnd: end))
            s.part += 1
            s.sent = 0
            speech = s
            if isLast { finish(nil) }
        }
    }

    private func finish(_ error: Error?) {
        let s = speech
        speech = nil
        s?.out.finish(throwing: error)
    }

    // MARK: Rest

    /// Starts the engine unless it runs, and puts off its rest.
    private func wake(_ voice: String) -> Bool {
        restTimer?.cancel()
        let rest = DispatchWorkItem { [weak self] in self?.rest() }
        restTimer = rest
        q.asyncAfter(deadline: .now() + Self.restAfter, execute: rest)
        return engine.wake(voice)
    }

    private func rest() {
        guard speech == nil else { return }
        making?.sound.samples = Data()
        making = nil
        ahead = []
        engine.rest()
    }
}
