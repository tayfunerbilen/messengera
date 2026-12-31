import EraCore
import Foundation
import Network
import Testing
@testable import EraMessenger

/// The live picture of a call: from the line to the screen, and what the Mac is told about it.
@MainActor @Suite(.serialized) struct LivePictureTests {
    private func until(_ what: Comment, seconds: Double = 8, sourceLocation: SourceLocation = #_sourceLocation, _ ok: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if await ok() { return }; try await Task.sleep(for: .milliseconds(20)) }
        Issue.record("timed out: \(what)", sourceLocation: sourceLocation)
        throw CancellationError()
    }

    @Test func everyFrameIsConfirmedAndALostOneAsksForANewStart() async throws {
        let line = DemoLine(isWide: true), player = LivePlayer {}
        player.show("s", of: nil) { line }
        try await Task.sleep(for: .seconds(0.3))
        #expect(await line.seen.isEmpty, "nobody watches yet")
        player.isWatched = true
        try await until("a picture") { player.size == CGSize(width: 1280, height: 592) }
        try await until("frames") { await line.seen.count > 20 }
        #expect(await line.seen.allSatisfy { !$0.isBroken } && player.layer.sampleBufferRenderer.status != .failed)
        await line.lose()
        try await until("asked for a key frame") { await line.seen.contains { $0.isBroken } }
        try await until("goes on") { await line.seen.last?.isBroken == false }
        #expect(!player.isStill)

        // In the background nothing is fetched, and the last picture is marked.
        player.isWatched = false
        try await Task.sleep(for: .seconds(0.2))
        let count = await line.seen.count
        try await until("marked") { player.isStill }
        #expect(await line.seen.count == count && player.size != nil)
        player.isWatched = true
        try await until("back") { !player.isStill }
        player.stop()
    }

    /// Hands frames from one device to the other, as the route of the relay does.
    private final class Relay: @unchecked Sendable {
        private let q = DispatchQueue(label: "relay")
        private let listener: NWListener
        private var sides: [NWConnection] = []
        var port: UInt16 { listener.port?.rawValue ?? 0 }

        init() throws {
            let p = NWParameters.tcp, ws = NWProtocolWebSocket.Options()
            ws.autoReplyPing = true
            p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            listener = try NWListener(using: p, on: .any)
            listener.newConnectionHandler = { [weak self] c in self?.join(c) }
            listener.start(queue: q)
        }
        func stop() { q.async { self.listener.cancel(); self.sides.forEach { $0.cancel() } } }

        private func join(_ c: NWConnection) {
            c.stateUpdateHandler = { [weak self] s in
                switch s {
                case .ready: self?.sides.append(c); self?.tell()
                case .failed, .cancelled: self?.leave(c)
                default: break
                }
            }
            c.start(queue: q)
            read(c)
        }
        private func leave(_ c: NWConnection) {
            guard sides.contains(where: { $0 === c }) else { return }
            sides.removeAll { $0 === c }
            tell()
        }
        private func tell() { for s in sides { send(Data(#"{"t":"live","peer":\#(sides.count > 1)}"#.utf8), .text, s) } }
        private func send(_ d: Data, _ kind: NWProtocolWebSocket.Opcode, _ c: NWConnection) {
            c.send(content: d, contentContext: .init(identifier: "f", metadata: [NWProtocolWebSocket.Metadata(opcode: kind)]), completion: .idempotent)
        }
        private func read(_ c: NWConnection) {
            c.receiveMessage { [weak self] d, context, _, error in
                guard let self else { return }
                let m = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                guard error == nil, m?.opcode != .close else { c.cancel(); return leave(c) }
                if let d, m?.opcode == .binary { for s in sides where s !== c { send(d, .binary, s) } }
                read(c)
            }
        }
    }

    /// The real connection and its cipher. After a pause the Mac must still take the word of the phone.
    @Test func aPauseKeepsTheLineUsable() async throws {
        let relay = try Relay()
        defer { relay.stop() }
        try await until("relay") { relay.port != 0 }
        let config = RelayConfig(relay: "http://127.0.0.1:\(relay.port)", room: "r", token: "t", rootKey: SecureChannel.newRootKey().base64url)
        let address = try LiveSocket.Address(config, stream: "s"), mac = try LiveSocket(address, role: .mac), phone = try LiveSocket(address, role: .phone)
        let film = DemoFilm(isWide: false), player = LivePlayer {}
        var peers: [Bool] = [], confirmed: [UInt64] = [], isKey = true
        let hearing = Task {
            for await e in mac.events {
                switch e {
                case .peer(let p): peers.append(p); isKey = true
                case .packet(.seen(let n, let isBroken), _): confirmed.append(n); if isBroken { isKey = true }
                default: break
                }
            }
        }
        let sending = Task {
            while !Task.isCancelled {
                if peers.last == true { let k = isKey; isKey = false; if let p = await film.next(isKey: k) { await mac.send(p) } }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        defer { hearing.cancel(); sending.cancel() }
        await mac.start()
        player.show("s", of: nil) { phone }
        player.isWatched = true
        try await until("a picture") { player.size == CGSize(width: 592, height: 1280) }
        try await until("confirmed") { confirmed.count > 10 }
        for _ in 1...2 {
            player.isWatched = false
            try await until("the Mac knows") { peers.last == false }
            let before = confirmed.count
            player.isWatched = true
            try await until("confirmed again") { confirmed.count > before + 10 }
        }
        #expect(!player.isStill)
        player.stop()
        try await until("left") { peers.last == false }
        await mac.stop()
    }

    /// Refuses at once, as a relay does.
    private final class NoLine: LiveLine {
        let events: AsyncStream<LiveSocket.Event>
        init(_ status: Int) { let (e, y) = AsyncStream.makeStream(of: LiveSocket.Event.self); events = e; y.yield(.refused(status)); y.finish() }
        func start() {}
        func pause() {}
        func stop() {}
        func send(_ packet: LivePacket) -> UInt64? { nil }
    }

    /// The Mac gets the same 404 and explains it by voice. The phone closes the picture itself only when nothing comes.
    @Test func anOldRelayIsExplainedByTheMac() async throws {
        var refused: [String] = []
        func play(_ name: String, _ status: Int) -> LivePlayer {
            let p = LivePlayer { refused.append(name) }
            p.show("s", of: nil) { NoLine(status) }
            p.isWatched = true
            return p
        }
        let ended = play("ended by the Mac", 404), silent = play("silent Mac", 404), unknown = play("unknown token", 401)
        try await until("the token") { refused == ["unknown token"] }
        try await Task.sleep(for: .seconds(1))
        ended.stop()
        #expect(refused == ["unknown token"])
        try await until("the relay") { refused.count == 2 }
        try await Task.sleep(for: .seconds(0.5))
        #expect(refused == ["unknown token", "silent Mac"])
        withExtendedLifetime((silent, unknown)) {}
    }

    // MARK: The call around it

    private final class Sound: CallAudio, @unchecked Sendable {
        @MainActor var onEvent: (AudioEvent) -> Void = { _ in }
        @MainActor var speaker: [Bool] = []
        @MainActor init() {}
        func configureSession(preferSpeaker: Bool) {}
        func start() {}
        func stop() {}
        func speak(id: Int, _ text: String, from feed: SpeechFeed?, hears: Bool, turn: CallTurn?, live: CallTurn?) {}
        func resumeSpeech(hears: Bool, live: CallTurn?) {}
        func stopSpeech() {}
        func ringBack() {}
        func think() {}
        func stopThinking() {}
        func listen(noSpeechSeconds: Double, isQuiet: Bool, live: CallTurn?) {}
        func hint(_ hint: CallHint) {}
        func stopListening() {}
        func lastWords(_ done: @escaping @Sendable (Data?, _ durationMs: Int, _ last: CallVoice?) -> Void) { done(nil, 0, nil) }
        func setMuted(_ muted: Bool) {}
        func setSpeaker(_ on: Bool) {
            MainActor.assumeIsolated {
                speaker.append(on)
                onEvent(.route(on ? .speaker : .earpiece))
            }
        }
    }

    @Test func thePictureBringsTheSpeakerAndGivesItBack() throws {
        let sound = Sound(), calls = CallController(link: RelayLink(status: .connected, isMacOnline: true), audio: sound, kit: nil, defaults: try #require(UserDefaults(suiteName: "live-\(UUID())"))) { _ in DemoLine(isWide: false) }
        var number = 0
        func live(_ state: CallLive.State) { number += 1; calls.receive(.callLive(CallLive(callId: "c", number: number, state: state, stream: "s\(number)"))) }
        calls.ring(CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        calls.answerWithoutCallKit()
        sound.onEvent(.route(.earpiece))
        #expect(calls.live == nil)
        live(.on)
        #expect(calls.live != nil && calls.route == .speaker)
        live(.off)
        #expect(calls.live == nil && calls.route == .earpiece)
        // What the user has chosen stays.
        live(.on)
        calls.toggleSpeaker()
        calls.toggleSpeaker()
        live(.failed)
        #expect(calls.live == nil && calls.route == .speaker)
        sound.onEvent(.route(.external("AirPods"), hasOthers: true))
        let count = sound.speaker.count
        live(.on)
        live(.off)
        #expect(sound.speaker.count == count)
        // Without the headphones nobody would hear it.
        live(.on)
        sound.onEvent(.route(.earpiece))
        #expect(calls.route == .speaker)
        live(.off)
        #expect(calls.route == .earpiece)
        // The user's own button does not wait for the Mac.
        live(.on)
        calls.showLive(false)
        #expect(calls.live == nil && calls.call?.wantsLive == false)
        #expect(calls.route == .earpiece)
        calls.showLive(true)
        #expect(calls.live != nil && calls.route == .speaker)
        let changes = sound.speaker.count
        live(.off)
        live(.on)
        #expect(calls.live != nil && sound.speaker.count == changes, "that was the answer to the first press")
        calls.hangUp()
        #expect(calls.live != nil, "its last picture stays with the screen")
        calls.forgetEnded()
        #expect(calls.live == nil)
    }

    /// The Mac could show something: a button more. Pressed, it says what will come.
    @Test func theButtonAloneChangesNothing() throws {
        let sound = Sound(), calls = CallController(link: RelayLink(status: .connected, isMacOnline: true), audio: sound, kit: nil, defaults: try #require(UserDefaults(suiteName: "live-\(UUID())"))) { _ in DemoLine(isWide: false) }
        calls.ring(CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        calls.answerWithoutCallKit()
        sound.onEvent(.route(.earpiece))
        let source = LiveSource(kind: .simulator, name: "Kargo")
        calls.receive(.callLive(CallLive(callId: "c", number: 1, state: .off, source: source)))
        #expect(calls.call?.live != nil && calls.live == nil && calls.route == .earpiece && sound.speaker == [])
        calls.showLive(true)
        #expect(calls.live?.source == source && calls.live?.size == nil && sound.speaker == [])
        calls.receive(.callLive(CallLive(callId: "c", number: 2, state: .on, stream: "a", source: source)))
        #expect(calls.live != nil && calls.route == .speaker)
        calls.hangUp()
    }

    /// The call ends while the user reads the chat, so no screen is there to close the line.
    @Test func theLineIsClosedWithoutAScreen() async throws {
        weak var line: DemoLine?
        let calls = CallController(link: RelayLink(status: .connected, isMacOnline: true), audio: Sound(), kit: nil, defaults: try #require(UserDefaults(suiteName: "live-\(UUID())"))) { _ in
            let l = DemoLine(isWide: false)
            line = l
            return l
        }
        calls.onEnded = { [weak calls] _ in calls?.forgetEnded() }
        calls.isWatched = true
        calls.ring(CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: "Fatura", hasImages: false, expiresAt: .now + 30_000), mustReport: nil)
        calls.answerWithoutCallKit()
        calls.receive(.callLive(CallLive(callId: "c", number: 1, state: .on, stream: "a")))
        try await until("a picture") { calls.live?.size != nil }
        calls.isWatched = false
        calls.hangUp()
        #expect(calls.live == nil)
        try await until("released") { line == nil }
    }
}
