import EraCore
import Foundation
import Testing
@testable import EraService

/// Makes a sound only when the test says so.
private final class FakeEngine: SoundEngine, @unchecked Sendable {
    let q = DispatchQueue(label: "test.voice")
    var isInstalled = true
    private(set) var awake: VoiceModel?
    var received: ((UInt32, UInt8, Data) -> Void)?
    var ended: (() -> Void)?
    private var orders: [(id: UInt32, text: String)] = []
    var voices: [MacVoice] { isInstalled ? VoiceModel.all.flatMap(\.voices) : [] }
    func isAwake(_ voice: String) -> Bool { awake?.id == VoiceModel.of(voice: voice)?.id && awake != nil }
    func wake(_ voice: String) -> Bool {
        guard isInstalled else { return false }
        if !isAwake(voice), awake != nil { awake = nil; ended?() }
        awake = VoiceModel.of(voice: voice)
        return true
    }
    func rest() { awake = nil }
    func make(id: UInt32, voice: String, text: String) { orders.append((id, text)) }

    /// What the worker was told, in order; "" is a stop.
    var texts: [String] { q.sync { orders.map(\.text) } }
    func give(_ seconds: Double) { q.sync { received?(orders.last!.id, VoiceWorkerScript.audio, Data(count: Int(seconds * 24_000) * 2)) } }
    func end() { q.sync { received?(orders.last!.id, VoiceWorkerScript.end, Data()) } }
    func fail() { q.sync { received?(orders.last!.id, VoiceWorkerScript.failed, Data()) } }
    func finish(_ seconds: Double = 0.5) { give(seconds); end() }
    func die() { q.sync { awake = nil; ended?() } }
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
        #expect(engine.texts.dropFirst(3) == ["En yenisi bu.", "Bunu belki söylerim.", "Bunu da.", VoiceWorker.usual(.tr)[0]])
        for _ in VoiceWorker.usual(.tr) { engine.finish() }
        #expect(engine.texts.count == 6 + VoiceWorker.usual(.tr).count)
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
        for _ in 0..<200 where engine.texts.last != VoiceWorker.usual(.tr)[0] { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.texts == ["Uzun bir cümle.", VoiceWorker.usual(.tr)[0]])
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

    @Test func englishSentences() {
        func texts(_ t: String) -> [String] { SpeechPart.split(t, .en).map(\.text) }
        #expect(texts("Mr. Smith's file, e.g. README.md, is 3.5 MB. No. Should I go on?") == ["Mr. Smith's file, e.g. README.md, is 3.5 MB.", "No.", "Should I go on?"])
    }

    @Test func voicesFollowTheLanguage() {
        func ids(_ l: Language) -> [String] { Language.$override.withValue(l) { worker.voices.map(\.id) } }
        // The old ones keep their ids and their order.
        #expect(ids(.tr) == (1...4).flatMap { ["female-0\($0)", "male-0\($0)"] })
        #expect(ids(.en).first == "en-phonon-harper" && ids(.en).allSatisfy { $0.hasPrefix("en-") })
        let all = VoiceModel.all.flatMap(\.voices)
        #expect(Set(all.map(\.id)).count == all.count && all.allSatisfy { ($0.language ?? .tr) == VoiceModel.of(voice: $0.id)?.language })
        #expect(VoiceWorker.usual(.en).count == VoiceWorker.usual(.tr).count)
        for m in VoiceModel.all { #expect(m.files.allSatisfy { $0.checksum.count == 64 && URL(string: $0.source)?.scheme == "https" }) }
        engine.isInstalled = false
        #expect(ids(.en).isEmpty)
    }

    @Test func onlyOneModelIsLoaded() async throws {
        worker.makeAhead("Bunu belki söylerim.", voice: "female-01")
        let got = collect(worker.speak("Hello there. Bye.", voice: "en-phonon-harper"))
        #expect(engine.texts == ["Bunu belki söylerim.", "Hello there."])
        #expect(engine.q.sync { engine.awake?.id } == "phonon")
        // A voice of another model does not end what is being said.
        worker.prepare(voice: "female-01")
        worker.makeAhead("Bu da olabilir.", voice: "female-01")
        engine.finish()
        #expect(engine.texts.last == "Bye.")
        engine.finish()
        #expect(try await got.value.last?.textEnd == 17)
        // Then the usual sentences in the language of the voice, and none in a voice whose model is gone.
        #expect(engine.texts.last == VoiceWorker.usual(.en)[0])
        worker.prepare(voice: "female-01")
        #expect(engine.q.sync { engine.awake?.id } == "yazgi")
        #expect(engine.texts.count == 4)
    }

    /// Removing the first model leaves the others in its folder, and the other way round.
    @Test func modelsAreRemovedOneByOne() throws {
        let home = EraHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("era-voice-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: home.root) }
        func put(_ m: VoiceModel) throws {
            for f in ["installed", "voices/x", "env/bin/python"] {
                let u = m.home(home).appendingPathComponent(f)
                try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: u)
            }
        }
        for m in VoiceModel.all { try put(m) }
        #expect(VoiceModel.installed(home).count == VoiceModel.all.count)
        try VoiceModel.yazgi.remove(home)
        #expect(VoiceModel.installed(home).map(\.id) == ["phonon", "kokoro"])
        try VoiceModel.kokoro.remove(home)
        try VoiceModel.phonon.remove(home)
        #expect(!FileManager.default.fileExists(atPath: home.voice.path))
    }

    /// What the English models read. Runs the rules of the worker with the Python of macOS.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"))) func englishIsWrittenAsItSounds() async throws {
        let texts = [
            "I changed README.md and src/app/Home.tsx.": "I changed read me dot M-D and source slash app slash Home dot T-S-X.",
            "Should I run rm -rf node_modules && npm install?": "Should I run R-M dash R F node modules and N-P-M install?",
            "The command is git reset --hard HEAD~1.": "The command is git reset dash dash hard head tilde one.",
            "It costs $12.50 or 3.5%, for 1,250 users.": "It costs twelve dollars and fifty cents or three point five percent, for one thousand two hundred fifty users.",
            "Version v2.3.1 took 3m 20s, and the API returns a 404.": "Version two point three point one took three minutes twenty seconds, and the A-P-I returns a four oh four.",
            "I'll delete 14 files from ~/Documents/old.": "I'll delete fourteen files from home slash Documents slash old.",
            "Şişli is done 🎉 — “really”, e.g. on 2026-12-31.": "Shishli is done, really, for example on December thirty first, twenty twenty six.",
            "👍 日本": "",
        ]
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("era-english-\(UUID().uuidString).py")
        defer { try? FileManager.default.removeItem(at: script) }
        try Data((VoiceWorkerScript.english + "\nimport json, sys\nprint(json.dumps({t: say(t) for t in json.loads(sys.argv[1])}))\n").utf8).write(to: script)
        let o = await Tools.run("/usr/bin/python3", ["-I", script.path, String(decoding: try JSONEncoder().encode(Array(texts.keys)), as: UTF8.self)], timeout: 60)
        #expect(o.status == 0, "\(String(decoding: o.err, as: UTF8.self))")
        let read = try JSONDecoder().decode([String: String].self, from: o.out)
        for (t, sound) in texts { #expect(read[t] == sound) }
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
    private static let home = EraHome(root: URL(fileURLWithPath: ProcessInfo.processInfo.environment["ERA_VOICE_HOME"] ?? "/nowhere"))
    private let worker = VoiceWorker(home: home, log: EraLog(url: home.log))

    /// Seconds to the first sound, longest wait of a listener who starts at once, seconds of sound.
    private func measure(_ text: String, _ voice: String = "female-01") async throws -> (first: Double, gap: Double, length: Double) {
        let start = Date(), d = VoiceDecoder()!
        var first = 0.0, gap = 0.0, until = 0.0, length = 0.0
        for try await p in worker.speak(text, voice: voice) {
            let n = Double(d.decode(p.audio)?.frameLength ?? 0) / VoiceCodec.rate, t = Date().timeIntervalSince(start)
            if length == 0 { first = t; until = t }
            gap = max(gap, t - until)
            until = max(until, t) + n
            length += n
        }
        return (first, gap, length)
    }

    @Test(.enabled(if: VoiceModel.yazgi.isInstalled(home))) func firstSoundAndGaps() async throws {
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

    @Test(arguments: VoiceModel.all.filter { $0.language == .en && $0.isInstalled(home) }.map(\.voices[0].id)) func english(_ v: String) async throws {
        _ = try await measure("Hello.", v)
        for text in ["Okay, I'm making the title bigger. Is there anything else?", "All the tests passed, but I found a small bug on the payment page. Do you want me to fix it?",
                     "I backed up the database, then I turned off the old server, and in the end I pointed the domain to the new address, which can take an hour. Can you check it?",
                     "Şişli'deki 🎉 \u{0} \\ ﷽ Zażółć 漢字 {{x}} <<< `npm run build` && ~/a/b.tsx --no-verify 1e9 0x1F 12:61 1/0 #!% ok.", "漢字 👍."] {
            let a = try await measure(text, v), b = try await measure(text, v)
            print(String(format: "\(v): first sound %.3f s, again %.3f s, longest gap %.2f s, sound %.2f s", a.first, b.first, a.gap, a.length))
            #expect(a.gap < 0.25 && abs(a.length - b.length) < 0.05)
        }
        // A new text does not wait for the old one.
        let old = Task { try await measure("This is a long sentence that nobody wants to hear to its end, because something else has come up in the meantime.", v) }
        try await Task.sleep(for: .milliseconds(20))
        let new = try await measure("Sorry, go on.", v)
        print(String(format: "\(v): instead of another one %.3f s", new.first))
        #expect(new.first < 1)
        _ = try? await old.value
    }
}
