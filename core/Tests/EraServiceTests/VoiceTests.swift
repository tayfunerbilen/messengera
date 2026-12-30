import EraCore
import Foundation
import Testing
@testable import EraService

/// Makes a sound only when the test says so.
private final class FakeEngine: SoundEngine, @unchecked Sendable {
    let q = DispatchQueue(label: "test.voice")
    var isInstalled = true, isAwake = false
    var received: ((UInt32, UInt8, Data) -> Void)?
    var ended: (() -> Void)?
    private var orders: [(id: UInt32, text: String)] = []
    func wake() -> Bool { isAwake = isInstalled; return isAwake }
    func rest() { isAwake = false }
    func make(id: UInt32, voice: String, text: String) { orders.append((id, text)) }

    /// What the worker was told, in order; "" is a stop.
    var texts: [String] { q.sync { orders.map(\.text) } }
    func give(_ seconds: Double) { q.sync { received?(orders.last!.id, VoiceWorkerScript.audio, Data(count: Int(seconds * 24_000) * 2)) } }
    func end() { q.sync { received?(orders.last!.id, VoiceWorkerScript.end, Data()) } }
    func fail() { q.sync { received?(orders.last!.id, VoiceWorkerScript.failed, Data()) } }
    func finish(_ seconds: Double = 0.5) { give(seconds); end() }
    func die() { q.sync { isAwake = false; ended?() } }
}

struct VoiceTests {
    private let engine = FakeEngine()
    private let worker: VoiceWorker
    init() { worker = VoiceWorker(engine: engine, queue: engine.q) }

    private func collect(_ s: AsyncThrowingStream<SpeechPiece, Error>) -> Task<[SpeechPiece], Error> {
        Task { var all: [SpeechPiece] = []; for try await p in s { all.append(p) }; return all }
    }

    private func seconds(_ p: [SpeechPiece]) -> Double {
        let d = VoiceDecoder()!
        return p.reduce(0) { $0 + Double(d.decode($1.audio)?.frameLength ?? 0) / VoiceCodec.rate }
    }

    @Test func sentences() {
        func texts(_ t: String) -> [String] { SpeechPart.split(t).map(\.text) }
        #expect(texts("Tamam. Başka bir şey var mı?") == ["Tamam.", "Başka bir şey var mı?"])
        #expect(texts("Dr. Ahmet aradı. 3.5 lira tuttu, 1. seçenek kaldı! Bakalım… Olur mu?") == ["Dr. Ahmet aradı.", "3.5 lira tuttu, 1. seçenek kaldı!", "Bakalım…", "Olur mu?"])
        #expect(texts("Toplam 15. Devam edeyim mi?") == ["Toplam 15.", "Devam edeyim mi?"])
        #expect(texts("“Sil.” dedin.  “Gönder.” Onaylıyor\nmusun") == ["“Sil.” dedin.", "“Gönder.”", "Onaylıyor musun."])
        #expect(texts(" … ").isEmpty && texts("").isEmpty)
        // The ends are places in the text as it was sent.
        let t = "Şişli'ye 👨‍👩‍👧 gidiyor.  Olur mu? "
        let ends = SpeechPart.split(t).map(\.end)
        #expect(ends.count == 2 && String(t.prefix(ends[0])) == "Şişli'ye 👨‍👩‍👧 gidiyor." && ends[1] == t.count)
        // What was made ahead fits the text that begins with it.
        #expect(SpeechPart.split("Başlığı büyütüyorum. Başka bir şey var mı?").first?.text == SpeechPart.split("Başlığı büyütüyorum").first?.text)
    }

    @Test func everySentenceSaysWhereItEnds() async throws {
        let text = "Tamam, büyütüyorum. Başka bir şey var mı?"
        let got = collect(worker.speak(text, voice: "female-01"))
        engine.finish(2.5)
        engine.finish(1)
        let pieces = try await got.value
        #expect(pieces.compactMap(\.textEnd) == [19, text.count])
        #expect(pieces.last?.textEnd == text.count)
        #expect(abs(seconds(pieces) - 3.85) < 0.1)
        for p in pieces { #expect(seconds([p]) < 1.1) }
    }

    @Test func aSecondTimeNeedsNoEngine() async throws {
        let first = collect(worker.speak("Merhaba, seni dinliyorum.", voice: "female-01"))
        engine.finish()
        let a = try await first.value
        engine.die()
        engine.isInstalled = false
        let b = try await collect(worker.speak("Merhaba, seni dinliyorum.", voice: "female-01")).value
        #expect(a.map(\.audio).reduce(Data(), +) == b.map(\.audio).reduce(Data(), +))
        // Another voice is another sound.
        await #expect(throws: VoiceWorker.Failure.self) { try await collect(worker.speak("Merhaba, seni dinliyorum.", voice: "male-01")).value }
    }

    @Test func speechUsesWhatIsStillBeingMadeAhead() async throws {
        worker.makeAhead("Başlığı büyütüyorum.", voice: "female-01")
        engine.give(0.3)
        let got = collect(worker.speak("Başlığı büyütüyorum. Rengi de değiştiriyorum.", voice: "female-01"))
        engine.finish(0.7)
        engine.finish(1)
        #expect(abs(seconds(try await got.value) - 2.35) < 0.1)
        // Each was asked for once.
        #expect(engine.texts.prefix(2) == ["Başlığı büyütüyorum.", "Rengi de değiştiriyorum."])
    }

    @Test func speechComesFirst() async throws {
        worker.makeAhead("Bunu belki söylerim. Bunu da.", voice: "female-01")
        engine.give(0.3)
        let got = collect(worker.speak("Bunu şimdi söylüyorum. Bitti.", voice: "female-01"))
        #expect(engine.texts == ["Bunu belki söylerim.", "Bunu şimdi söylüyorum."])
        // Nothing gets between the sentences of a running text.
        worker.makeAhead("En yenisi bu.", voice: "female-01")
        engine.finish()
        #expect(engine.texts.last == "Bitti.")
        engine.finish()
        #expect(abs(seconds(try await got.value) - 1.35) < 0.1)
        // Then the newest wish, then the older ones from their beginning, then the usual sentences.
        for _ in 0..<3 { engine.finish() }
        #expect(engine.texts.dropFirst(3) == ["En yenisi bu.", "Bunu belki söylerim.", "Bunu da.", VoiceWorker.usual[0]])
        for _ in VoiceWorker.usual { engine.finish() }
        #expect(engine.texts.count == 6 + VoiceWorker.usual.count)
    }

    @Test func aNewTextEndsTheOldOne() async throws {
        let old = collect(worker.speak("Eski cümle. Devamı var.", voice: "female-01"))
        engine.give(0.5)
        let new = collect(worker.speak("Yeni cümle.", voice: "female-01"))
        engine.finish()
        #expect(abs(seconds(try await new.value) - 0.5) < 0.1)
        await #expect(throws: VoiceWorker.Failure.self) { try await old.value }
    }

    @Test func aCancelledTextIsNotMadeToTheEnd() async throws {
        let got = collect(worker.speak("Uzun bir cümle. İkincisi de var.", voice: "female-01"))
        engine.give(0.5)
        got.cancel()
        _ = try? await got.value
        for _ in 0..<200 where engine.texts.last != VoiceWorker.usual[0] { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.texts == ["Uzun bir cümle.", VoiceWorker.usual[0]])
    }

    @Test func failuresEndTheTextAndNothingElse() async throws {
        let a = collect(worker.speak("Olmayacak.", voice: "female-01"))
        engine.fail()
        await #expect(throws: VoiceWorker.Failure.self) { try await a.value }
        // A failed sentence made ahead harms nobody.
        worker.makeAhead("Bu da olmayacak.", voice: "female-01")
        engine.fail()
        let b = collect(worker.speak("Bu olacak.", voice: "female-01"))
        engine.finish()
        #expect(try await b.value.last?.textEnd == 10)
        let c = collect(worker.speak("Yarıda kalacak.", voice: "female-01"))
        engine.give(0.4)
        engine.die()
        await #expect(throws: VoiceWorker.Failure.self) { try await c.value }
        // And the next one starts the engine again.
        let d = collect(worker.speak("Yarıda kalacak.", voice: "female-01"))
        engine.finish(1)
        #expect(abs(seconds(try await d.value) - 1) < 0.1)
    }

    @Test func theCacheForgetsTheOldest() {
        var c = SoundCache(limit: 250)
        func add(_ t: String) { let s = c.sound(.init(voice: "v", text: t)); s.samples = Data(count: 100); s.isDone = true; c.trim() }
        add("a"); add("b")
        _ = c.sound(.init(voice: "v", text: "a"))
        add("c")
        #expect(c.has(.init(voice: "v", text: "a")) && !c.has(.init(voice: "v", text: "b")) && c.has(.init(voice: "v", text: "c")))
    }
}

/// The real model. Runs only with ERA_VOICE_HOME set to a home whose `voice` folder is an installed copy.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_VOICE_HOME"] != nil))
struct RealVoiceTests {
    @Test func firstSoundAndGaps() async throws {
        let home = EraHome(root: URL(fileURLWithPath: ProcessInfo.processInfo.environment["ERA_VOICE_HOME"]!))
        let worker = VoiceWorker(home: home, log: EraLog(url: home.log))
        /// Seconds to the first sound, longest wait of a listener who starts at once, seconds of sound.
        func measure(_ text: String) async throws -> (first: Double, gap: Double, length: Double) {
            let start = Date(), d = VoiceDecoder()!
            var first = 0.0, gap = 0.0, until = 0.0, length = 0.0
            for try await p in worker.speak(text, voice: "female-01") {
                let n = Double(d.decode(p.audio)?.frameLength ?? 0) / VoiceCodec.rate, t = Date().timeIntervalSince(start)
                if length == 0 { first = t; until = t }
                gap = max(gap, t - until)
                until = max(until, t) + n
                length += n
            }
            return (first, gap, length)
        }
        _ = try await measure("Merhaba.")
        for text in ["Tamam, yazıyı büyütüyorum. Başka bir şey var mı?", "Testlerin hepsi geçti ama ödeme sayfasında küçük bir hata buldum, düzeltmemi ister misin?",
                     "Veritabanı yedeğini aldım, sonra eski sunucuyu kapattım, en son da alan adını yeni adrese yönlendirdim. Kontrol eder misin?"] {
            let a = try await measure(text), b = try await measure(text)
            print(String(format: "first sound %.2f s, again %.3f s, longest gap %.2f s, sound %.2f s", a.first, b.first, a.gap, a.length))
            #expect(a.gap < 0.25 && b.gap < 0.05 && abs(a.length - b.length) < 0.05)
        }
        worker.makeAhead("Bunu önceden hazırladım, hemen söyleyebilirim.", voice: "female-01")
        try await Task.sleep(for: .seconds(0.4))
        let ahead = try await measure("Bunu önceden hazırladım, hemen söyleyebilirim. Başka bir şey var mı?")
        print(String(format: "made ahead: first sound %.3f s", ahead.first))
        #expect(ahead.first < 0.1)
    }
}
