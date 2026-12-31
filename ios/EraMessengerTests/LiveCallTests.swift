import EraCore
import Foundation
import Network
import Testing
@testable import EraMessenger

/// The app in a call with a Mac that listens along: real recordings, a real relay and real time. The test plays the Mac. Runs like `EndToEndTests`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ERA_E2E_RELAY"] != nil))
struct LiveCallTests {
    /// `CallSound` with a microphone that says the next recording as soon as it is asked to listen.
    final class Room: CallAudio, @unchecked Sendable {
        @MainActor var onEvent: (AudioEvent) -> Void = { _ in }
        private let q = DispatchQueue(label: "room")
        private let sound: CallSound
        private let clock: DispatchSourceTimer
        private var mic: [Int16] = []
        private var answers: [Answer]
        private var speed = 1.0

        struct Answer {
            var samples: [Int16]
            /// Said over the next text, so many seconds after its beginning.
            var over: Double?
        }

        @MainActor init(_ answers: [[Int16]]) {
            self.answers = answers.map { Answer(samples: $0) }
            sound = CallSound(q)
            clock = DispatchSource.makeTimerSource(queue: q)
            q.async { self.begin() }
        }
        private func begin() {
            sound.onSpeed = { [unowned self] in speed = $0 }
            sound.onEvent = { [weak self] e in DispatchQueue.main.async { MainActor.assumeIsolated { self?.onEvent(e) } } }
            clock.schedule(deadline: .now(), repeating: 0.02)
            clock.setEventHandler { [unowned self] in step() }
            clock.resume()
        }
        private func step() {
            var out = [Float](repeating: 0, count: Int(480 * speed))
            out.withUnsafeMutableBufferPointer { sound.render($0) }
            let n = min(320, mic.count), new = Array(mic.prefix(n)) + TestCall.room(Double(320 - n) / 16_000)
            mic.removeFirst(n)
            sound.hear(new)
            sound.tick()
        }
        /// From the next call on.
        func will(say new: [Answer]) { q.async { self.answers = new } }
        func configureSession(preferSpeaker: Bool) {}
        func start() {}
        func stop() { q.async { self.sound.end() } }
        func speak(id: Int, _ text: String, from feed: SpeechFeed?, hears: Bool, turn: CallTurn?, live: CallTurn?) {
            q.async {
                self.sound.speak(id: id, text, from: feed, hears: hears, turn: turn, live: live)
                guard let wait = self.answers.first?.over else { return }
                let a = self.answers.removeFirst()
                self.q.asyncAfter(deadline: .now() + wait) { self.mic = a.samples }
            }
        }
        func resumeSpeech(hears: Bool, live: CallTurn?) { q.async { self.sound.resume(hears: hears, live: live) } }
        func stopSpeech() { q.async { self.sound.stopSpeech() } }
        func ringBack() {}
        func think() {}
        func stopThinking() {}
        func listen(noSpeechSeconds: Double, isQuiet: Bool, live: CallTurn?) {
            q.async {
                self.sound.listen(noSpeechSeconds: noSpeechSeconds, live: live)
                if !self.answers.isEmpty { self.mic = TestCall.room(0.4) + self.answers.removeFirst().samples }
            }
        }
        func hint(_ hint: CallHint) { q.async { self.sound.hint(hint) } }
        func stopListening() { q.async { self.sound.stopListening() } }
        func lastWords(_ done: @escaping @Sendable (Data?, _ durationMs: Int, _ last: CallVoice?) -> Void) {
            q.async {
                let words = self.sound.lastWords()
                DispatchQueue.main.async {
                    guard case .utterance(let d, let ms, let last)? = words else { return done(nil, 0, nil) }
                    done(d, ms, last)
                }
            }
        }
        func setMuted(_ muted: Bool) {}
        func setSpeaker(_ on: Bool) {}
    }

    @MainActor final class Mac {
        let client: RelayClient
        private(set) var got: [(at: Date, message: Message)] = []
        var onPiece: (CallVoice) -> [Message] = { _ in [] }
        init(_ c: RelayClient) {
            client = c
            Task {
                for await e in c.events {
                    guard case .message(let m) = e else { continue }
                    got.append((Date(), m))
                    if case .callAudio(let p) = m { for a in onPiece(p) { try? await c.send(a, ttl: 30) } }
                }
            }
        }
        func pieces(_ turn: Int) -> [CallVoice] { got.compactMap { if case .callAudio(let p) = $0.message, p.turn == turn { p } else { nil } } }
        func utterances(_ turn: Int) -> [(at: Date, CallUtterance)] { got.compactMap { if case .callUtterance(let u) = $0.message, u.turn == turn { ($0.at, u) } else { nil } } }
        var stats: [CallStats] { got.compactMap { if case .callStats(let s) = $0.message { s } else { nil } } }
        var end: Date? { got.first { if case .callEnd = $0.message { true } else { false } }?.at }
    }
    /// The way to the relay, which can be cut.
    final class Wire: @unchecked Sendable {
        private let q = DispatchQueue(label: "wire"), to: NWEndpoint.Port, listener: NWListener
        private var open: [NWConnection] = []
        private var isCut = false
        init(to port: UInt16) throws {
            to = NWEndpoint.Port(rawValue: port)!
            let p = NWParameters.tcp
            p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: p)
            listener.newConnectionHandler = { [unowned self] a in
                guard !isCut else { return a.cancel() }
                let b = NWConnection(host: "127.0.0.1", port: to, using: .tcp)
                open += [a, b]
                for (x, y) in [(a, b), (b, a)] { x.start(queue: q); pump(x, y) }
            }
            listener.start(queue: q)
        }
        var port: UInt16? { listener.port?.rawValue == 0 ? nil : listener.port?.rawValue }
        private func pump(_ a: NWConnection, _ b: NWConnection) {
            a.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, isOver, error in
                if let d { b.send(content: d, completion: .idempotent) }
                if isOver || error != nil { a.cancel(); b.cancel() } else { self?.pump(a, b) }
            }
        }
        func cut(_ on: Bool) { q.async { self.isCut = on; if on { self.open.forEach { $0.cancel() }; self.open = [] } } }
        func stop() { cut(true); listener.cancel() }
    }
    struct Timeout: Error {}
    func until<T>(_ what: String, seconds: Double = 12, _ find: () -> T?) async throws -> T {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if let v = find() { return v }; try await Task.sleep(for: .milliseconds(20)) }
        Issue.record("timed out: \(what)")
        throw Timeout()
    }

    /// "Söylediğini Mac'e iletemedim. Tekrar söyler misin?": then the first answer must not arrive after all, for the second may be the opposite.
    @Test(.timeLimit(.minutes(2))) func whatThePhoneCouldNotDeliverNeverArrives() async throws {
        let env = ProcessInfo.processInfo.environment
        let relay = try #require(env["ERA_E2E_RELAY"]), secret = try #require(env["ERA_E2E_SECRET"])
        let wire = try Wire(to: UInt16(try #require(URL(string: relay)?.port)))
        defer { wire.stop() }
        let port = try await until("the wire") { wire.port }
        let folder = FileManager.default.temporaryDirectory.appending(path: "wire-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let room = try await RelayClient.createRoom(relay: relay, secret: secret), key = SecureChannel.newRootKey().base64url
        let mac = Mac(try RelayClient(config: RelayConfig(relay: relay, room: room.room, token: room.macToken, rootKey: key), role: .mac, stateURL: folder.appending(path: "mac.json")))
        await mac.client.start()
        let model = AppModel(folder: folder, audio: Room([try TestCall.sentence(TestCall.answer), try TestCall.sentence("Seni duyamadım, tekrar söyler misin?")]), useCallKit: false)
        #expect(await model.pair(PairingCode(relay: "http://127.0.0.1:\(port)", room: room.room, code: room.code, key: key, macName: "Test Mac")) == nil)
        try await mac.client.send(.snapshot(Snapshot(macName: "Test Mac", sessions: [SessionInfo(id: "s1", name: "Fatura", project: "fatura-api", isEnabled: true, isOnline: true)], requests: [], messages: [])))
        try await until("the chat") { model.store.rows.isEmpty ? nil : true }
        model.call("s1")
        let id = try await until("the call") { mac.got.lazy.compactMap { if case .callRequest(let c) = $0.message { c.callId } else { nil } }.first }
        mac.onPiece = { p in p.isLast && p.isCancelled != true ? [.callHint(CallHint(callId: id, turn: p.turn, take: p.take, seq: p.seq, isReceived: true))] : [] }
        try await mac.client.send(.callSay(CallSay(callId: id, requestId: "", turn: 1, text: "Göndereyim mi?", expects: .reply, listensLive: true)))
        _ = try await until("some of the answer") { mac.pieces(1).count > 2 ? true : nil }
        wire.cut(true)
        _ = try await until("the phone gives up", seconds: 25) { model.calls.call?.speechText.contains("iletemedim") == true ? true : nil }
        wire.cut(false)
        _ = try await until("the second answer", seconds: 30) { mac.pieces(1).last.map { $0.take == 2 && $0.isLast } == true ? true : nil }
        try await Task.sleep(for: .seconds(1))
        let first = mac.pieces(1).filter { $0.take == 1 }, second = mac.pieces(1).filter { $0.take == 2 }
        #expect(first.last?.isCancelled == true && !first.contains { $0.isLast && $0.isCancelled != true }, "\(first.map { [$0.seq, $0.isLast ? 1 : 0] })")
        #expect(second.map(\.seq) == Array(0..<second.count) && second.last?.isCancelled == nil && mac.utterances(1).isEmpty)
        model.calls.hangUp()
        _ = try await until("the hang-up") { mac.end }
        await model.unpair()
        await mac.client.stop()
    }

    @Test(.timeLimit(.minutes(2))) func aCallWithAMacThatListensAlong() async throws {
        let env = ProcessInfo.processInfo.environment
        let relay = try #require(env["ERA_E2E_RELAY"]), secret = try #require(env["ERA_E2E_SECRET"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let room = try await RelayClient.createRoom(relay: relay, secret: secret), key = SecureChannel.newRootKey().base64url
        let mac = Mac(try RelayClient(config: RelayConfig(relay: relay, room: room.room, token: room.macToken, rootKey: key), role: .mac, stateURL: folder.appending(path: "mac.json")))
        await mac.client.start()
        let voice = try TestCall.sentence("Seni duyamadım, tekrar söyler misin?"), long = try TestCall.sentence(TestCall.answer)
        let model = AppModel(folder: folder, audio: Room([voice, long, voice, voice, long]), useCallKit: false)
        #expect(await model.pair(PairingCode(relay: relay, room: room.room, code: room.code, key: key, macName: "Test Mac")) == nil)
        let session = SessionInfo(id: "s1", name: "Fatura", project: "fatura-api", isEnabled: true, isOnline: true)
        try await mac.client.send(.snapshot(Snapshot(macName: "Test Mac", sessions: [session], requests: [], messages: [])))
        try await until("the chat") { model.store.rows.isEmpty ? nil : true }
        model.call("s1")
        let id = try await until("the call") { mac.got.lazy.compactMap { if case .callRequest(let c) = $0.message { c.callId } else { nil } }.first }

        let text = "Seni duyamadım, tekrar söyler misin?", sound = try TestCall.sound(text).pieces
        func say(_ turn: Int, live: Bool? = true) async throws {
            try await mac.client.send(.callSay(CallSay(callId: id, requestId: "", turn: turn, text: text, expects: .reply, voice: "female-01", listensLive: live)))
            for (i, p) in sound.enumerated() { try await mac.client.send(.callSpeech(CallSpeech(callId: id, turn: turn, audio: p, isLast: i == sound.count - 1)), ttl: 30) }
        }
        func hint(_ p: CallVoice, isComplete: Bool? = nil, isReceived: Bool? = nil) -> Message { .callHint(CallHint(callId: id, turn: p.turn, take: p.take, seq: p.seq, isComplete: isComplete, isReceived: isReceived)) }

        // 1: everything arrives.
        mac.onPiece = { p in p.isLast ? [hint(p, isReceived: true)] : p.isPause ? [hint(p, isComplete: p.durationMs > voice.count / 16)] : [] }
        try await say(1)
        _ = try await until("the first answer") { mac.pieces(1).last?.isLast == true ? true : nil }
        #expect(mac.pieces(1).map(\.seq) == Array(0..<mac.pieces(1).count) && mac.pieces(1).allSatisfy { $0.isCancelled == nil })
        #expect(abs(whole(mac.pieces(1)).count - voice.count) < 16_000, "\(voice.count / 16) ms: \(mac.pieces(1).map { "\($0.durationMs)\($0.isPause ? "p" : "") \($0.audio.count)" })")

        // 2: a piece is missing. The rest comes as one recording.
        mac.onPiece = { p in p.seq == 2 ? [hint(p, isReceived: false)] : [] }
        try await say(2)
        let u = try await until("the second answer") { mac.utterances(2).first?.1 }
        #expect(mac.pieces(2).count < 8 && !mac.pieces(2).contains { $0.isLast }, "\(mac.pieces(2).count)")
        let wav = try await mac.client.download(u.audioBlobId)
        #expect(abs(wav.count / 32 - long.count / 16 - 650) < 200 && u.durationMs == (wav.count - 44) / 32, "\(u.durationMs) for \(long.count / 16), \(mac.pieces(2).map(\.durationMs))")
        #expect(mac.utterances(1).isEmpty)

        // 3: the Mac says nothing about it.
        mac.onPiece = { _ in [] }
        try await say(3)
        let after = try await until("the third answer") { mac.utterances(3).first?.at }
        let last = try #require(mac.got.last { if case .callAudio(let p) = $0.message { p.turn == 3 && p.isLast } else { false } }?.at)
        #expect(abs(after.timeIntervalSince(last) - 3) < 0.6, "\(after.timeIntervalSince(last))")

        // 4: the Mac cannot listen along any more.
        try await say(4, live: nil)
        _ = try await until("the fourth answer") { mac.utterances(4).first }
        #expect(mac.pieces(4).isEmpty)

        // 5: hung up in the middle of the sentence.
        mac.onPiece = { p in p.isLast ? [hint(p, isReceived: true)] : [] }
        try await say(5)
        _ = try await until("some of the fifth answer") { mac.pieces(5).count > 2 ? true : nil }
        model.calls.hangUp()
        let ended = try await until("the hang-up") { mac.end }
        let rest = try #require(mac.pieces(5).last)
        #expect(rest.isLast && rest.isCancelled == nil && !rest.audio.isEmpty && mac.utterances(5).isEmpty, "\(mac.pieces(5).map { [$0.durationMs, $0.audio.count, $0.isLast ? 1 : 0] })")
        let lastAt = try #require(mac.got.last { if case .callAudio = $0.message { true } else { false } }?.at)
        #expect(ended.timeIntervalSince(lastAt) > 0 && ended.timeIntervalSince(lastAt) < 1.5, "\(ended.timeIntervalSince(lastAt))")

        #expect(mac.stats.map(\.turn) == [1, 2, 3, 4, 5], "\(mac.stats)")
        #expect(mac.stats.allSatisfy { $0.gaps == 0 && $0.holds == 0 } && mac.stats.first?.waitMs == nil && mac.stats[1].waitMs != nil && mac.stats[1].silenceMs != nil, "\(mac.stats)")
        print("M: live call", mac.stats)
        await model.unpair()
        await mac.client.stop()
    }
}
