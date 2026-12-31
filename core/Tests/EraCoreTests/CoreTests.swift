import CryptoKit
import Foundation
import Testing
@testable import EraCore

@Suite struct CoreTests {
    let key = SecureChannel.newRootKey()
    func pair() throws -> (SecureChannel, SecureChannel) {
        (try SecureChannel(rootKey: key, room: "r1", role: .mac), try SecureChannel(rootKey: key, room: "r1", role: .phone))
    }
    let say = Message.callSay(CallSay(callId: "c", requestId: "r", turn: 1, text: "Form hazır, göndereyim mi?", expects: .reply))

    @Test func roundTrip() throws {
        let (mac, phone) = try pair()
        #expect(try phone.open(mac.seal(say, seq: 1, ttl: 60), lastSeq: 0) == say)
        #expect(try mac.open(phone.seal(.syncRequest, seq: 1, ttl: 60), lastSeq: 0) == .syncRequest)
    }

    @Test func refusesReplayReflectionTamperingAndOtherRooms() throws {
        let (mac, phone) = try pair()
        let e = try mac.seal(say, seq: 5, ttl: 60)
        #expect(throws: EraError.replayed) { try phone.open(e, lastSeq: 5) }
        #expect(throws: EraError.wrongRoom) { try mac.open(e, lastSeq: 0) }
        var t = e; t.seq = 6
        #expect(throws: EraError.decryptionFailed) { try phone.open(t, lastSeq: 0) }
        t = e; t.expiresAt += 1
        #expect(throws: EraError.decryptionFailed) { try phone.open(t, lastSeq: 0) }
        let other = try SecureChannel(rootKey: key, room: "r2", role: .phone)
        #expect(throws: EraError.decryptionFailed) { try other.open(e, lastSeq: 0) }
    }

    @Test func pushAndBlobAreBoundToTheirPurpose() throws {
        let (mac, phone) = try pair()
        let box = try mac.sealPush(AlertContent(title: "a", body: "b", sessionId: "s"), kind: "alert")
        #expect(try phone.openPush(AlertContent.self, box, kind: "alert").title == "a")
        #expect(throws: EraError.decryptionFailed) { try phone.openPush(AlertContent.self, box, kind: "voip") }
        let blob = try mac.sealBlob(Data("x".utf8), id: "1")
        #expect(try phone.openBlob(blob, id: "1") == Data("x".utf8))
        #expect(throws: EraError.decryptionFailed) { try phone.openBlob(blob, id: "2") }
    }

    @Test func pairingCodeSurvivesQR() throws {
        let p = PairingCode(relay: "https://relay.example", room: "r", code: "c", key: key.base64url, macName: "Deniz'in Mac'i")
        #expect(try PairingCode(url: p.url) == p)
        #expect(try PairingCode(url: URL(string: p.url.absoluteString.replacingOccurrences(of: "era://", with: "messengera://"))!) == p)
        for bad in ["era://pair?d=e30", "messengera://pair?d=e30", "https://pair?d=e30"] {
            #expect(throws: EraError.badPairingCode) { try PairingCode(url: URL(string: bad)!) }
        }
    }

    @Test func signatureCoversEveryField() throws {
        let sk = P256.Signing.PrivateKey(), pub = sk.publicKey.x963Representation.base64EncodedString()
        var d = Decision(requestId: "r", actionHash: "h", verdict: .allow, answers: ["b": ["2"], "a": ["1"]], channel: .biometric)
        d.signature = try sk.signature(for: d.signingPayload).derRepresentation.base64EncodedString()
        #expect(d.isSigned(by: pub))
        #expect(!d.isSigned(by: P256.Signing.PrivateKey().publicKey.x963Representation.base64EncodedString()))
        for change in [{ $0.requestId = "x" }, { $0.actionHash = "x" }, { $0.verdict = .deny }, { $0.channel = .tap },
                       { $0.text = "x" }, { $0.choiceId = "x" }, { $0.answers = [:] }, { $0.createdAt += 1 }, { $0.id = "x" }]
            as [(inout Decision) -> Void] {
            var t = d; change(&t)
            #expect(!t.isSigned(by: pub))
        }
    }

    @Test func actionHashFollowsTheAction() {
        let r = EraRequest(id: "1", sessionId: "s", sessionName: "n", kind: .permission, risk: .high, title: "t", summary: "s",
                           prompt: "p", detail: "rm -rf build", toolName: "Bash", createdAt: 0, expiresAt: 1)
        var other = r
        other.title = "değişti"
        #expect(other.computeActionHash() == r.actionHash)
        other.detail = "rm -rf ~"
        #expect(other.computeActionHash() != r.actionHash)
    }

    @Test func theYesLabelIsOptionalAndOutsideTheHash() throws {
        var r = EraRequest(id: "1", sessionId: "s", sessionName: "n", kind: .call, risk: .low, title: "t", summary: "s", prompt: "p", createdAt: 0, expiresAt: 1)
        let old = try EraJSON.encode(r)
        #expect(!String(decoding: old, as: UTF8.self).contains("yesLabel"))
        #expect(try EraJSON.decode(EraRequest.self, from: old).yesLabel == nil)
        r.yesLabel = "Evet, gönder"
        // An older phone does not know the label and computes the hash without it.
        #expect(try EraJSON.decode(EraRequest.self, from: EraJSON.encode(r)).yesLabel == "Evet, gönder" && r.computeActionHash() == r.actionHash)
        let call = Message.callRequest(CallRequest(callId: "c", sessionId: "s", requestId: "1"))
        #expect(try EraJSON.decode(Message.self, from: EraJSON.encode(call)) == call)
    }

    // MARK: Listening along

    @Test func liveCallMessagesSurviveTheChannel() throws {
        let (mac, phone) = try pair()
        let fromPhone: [Message] = [
            .callAudio(CallVoice(callId: "c", turn: 3, take: 2, seq: 0, audio: Data([1, 0, 9]), durationMs: 550, interrupts: true)),
            .callAudio(CallVoice(callId: "c", turn: 3, take: 2, seq: 1, audio: Data(), isPause: true, durationMs: 750)),
            .callAudio(CallVoice(callId: "c", turn: 3, take: 2, seq: 2, audio: Data(), isLast: true, durationMs: 750, isCancelled: true)),
            .callStats(CallStats(callId: "c", turn: 4, waitMs: 940, silenceMs: 500, gaps: 1, gapMs: 120, holds: 2, falseHolds: 1)),
            .callStats(CallStats(callId: "c", turn: 1)),
        ]
        for (i, m) in fromPhone.enumerated() { #expect(try mac.open(phone.seal(m, seq: Int64(i + 1), ttl: 30), lastSeq: Int64(i)) == m) }
        let fromMac: [Message] = [
            .callSay(CallSay(callId: "c", requestId: "r", turn: 3, text: "Göndereyim mi?", expects: .confirmation, voice: "v", listensLive: true)),
            .callHint(CallHint(callId: "c", turn: 3, take: 2, seq: 1, isComplete: false)),
            .callHint(CallHint(callId: "c", turn: 3, take: 2, seq: 2, isReceived: true)),
            .callSpeech(CallSpeech(callId: "c", turn: 3, audio: Data([1]), textEnd: 14)),
        ]
        for (i, m) in fromMac.enumerated() { #expect(try phone.open(mac.seal(m, seq: Int64(i + 1), ttl: 30), lastSeq: Int64(i)) == m) }
    }

    /// What versions before `callAudio` write and read.
    @Test func olderPeersStillUnderstand() throws {
        let oldSay = #"{"body":{"callId":"c","expects":"reply","requestId":"r","text":"Merhaba","turn":1,"voice":"v"},"type":"callSay"}"#
        guard case .callSay(let s) = try EraJSON.decode(Message.self, from: Data(oldSay.utf8)) else { return #expect(Bool(false)) }
        #expect(s.listensLive == nil && s.voice == "v")
        #expect(String(decoding: try EraJSON.encode(Message.callSay(s)), as: UTF8.self) == oldSay)
        let oldSpeech = #"{"body":{"audio":"AQ==","callId":"c","isLast":false,"turn":1},"type":"callSpeech"}"#
        #expect(try EraJSON.decode(Message.self, from: Data(oldSpeech.utf8)) == .callSpeech(CallSpeech(callId: "c", turn: 1, audio: Data([1]))))
        #expect(String(decoding: try EraJSON.encode(Message.callSpeech(CallSpeech(callId: "c", turn: 1, audio: Data([1])))), as: UTF8.self) == oldSpeech)

        struct OldSay: Decodable { struct Body: Decodable { let callId, requestId, text: String; let turn: Int; let expects: CallSay.Expects; let voice: String? }; let body: Body }
        var new = s
        new.listensLive = true
        #expect(try EraJSON.decode(OldSay.self, from: EraJSON.encode(Message.callSay(new))).body.text == "Merhaba")
        struct OldSpeech: Decodable { struct Body: Decodable { let callId: String; let turn: Int; let audio: Data; let isLast: Bool; let isBroken: Bool? }; let body: Body }
        #expect(try EraJSON.decode(OldSpeech.self, from: EraJSON.encode(Message.callSpeech(CallSpeech(callId: "c", turn: 1, audio: Data([1]), textEnd: 7)))).body.audio == Data([1]))
    }

    /// Cut into pieces and put together again, the recording is what it would be in one go.
    @Test func theMicrophoneGoesThroughTheCodecInPieces() throws {
        let rate = Int(VoiceCodec.micRate), n = rate * 2
        var pcm = Data()
        for i in 0..<n {
            let t = Double(i) / Double(rate)
            let v = 0.3 * (0.6 + 0.4 * sin(2 * .pi * 4 * t)) * (sin(2 * .pi * 180 * t) + 0.5 * sin(2 * .pi * 540 * t))
            withUnsafeBytes(of: Int16(v * 32767).littleEndian) { pcm.append(contentsOf: $0) }
        }
        func through(_ step: Int) throws -> (sound: [Float], envelope: Int) {
            let encoder = try #require(VoiceEncoder(rate: VoiceCodec.micRate)), decoder = try #require(VoiceDecoder(rate: VoiceCodec.micRate)), phone = try pair().1
            var sound: [Float] = [], largest = 0
            for start in stride(from: 0, to: pcm.count, by: step) {
                let end = min(pcm.count, start + step)
                let audio = encoder.encode(pcm[start..<end], isLast: end == pcm.count)
                let e = try phone.seal(.callAudio(CallVoice(callId: UUID().uuidString, turn: 1, take: 1, seq: start, audio: audio, durationMs: 0)), seq: 1, ttl: 30)
                largest = max(largest, e.box.utf8.count)
                guard let b = decoder.decode(audio) else { continue }
                #expect(b.format.sampleRate == VoiceCodec.micRate)
                sound += UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))
            }
            return (sound, largest)
        }
        let whole = try through(pcm.count), pieces = try through(rate * 2 / 5)
        #expect(whole.sound == pieces.sound)
        #expect(abs(pieces.sound.count - n) <= rate / 25 && pieces.sound.contains { $0 > 0.2 })
        #expect(pieces.envelope < 4_000)
    }

    // MARK: Words of a newer version

    @Test func unknownWordsAreHarmless() throws {
        func session(_ s: String) throws -> SessionInfo { try EraJSON.decode(SessionInfo.self, from: Data(#"{"id":"s","name":"n","project":"p","isEnabled":true,"isOnline":false,"lastActivityAt":1\#(s)}"#.utf8)) }
        let old = try session("")
        #expect(old.activity == nil && old.absence == nil && old.isWorking == nil)
        #expect(try session(#","absence":{"reason":"closed","since":5}"#).absence == SessionAbsence(reason: .closed, since: 5))
        #expect(try session(#","absence":{"reason":"onHoliday","since":5}"#).absence == nil)
        let a = try #require(try session(#","activity":{"sessionId":"s","phase":"dreaming","cause":"weather","since":1,"at":2,"rev":3}"#).activity)
        #expect(a.phase == .working && a.cause == nil && a.rev == 3)

        func chat(_ s: String) throws -> ChatMessage { try EraJSON.decode(ChatMessage.self, from: Data(#"{"id":"m","sessionId":"s","author":"user","text":"t","attachments":[],"delivery":"failed","isSpoken":false,"createdAt":1\#(s)}"#.utf8)) }
        #expect(try chat("").failure == nil)
        let m = try chat(#","failure":"tooLarge","stage":"file""#)
        #expect(m.failure == .tooLarge && m.stage == .file)
        let new = try chat(#","failure":"moonPhase","stage":"dancing""#)
        #expect(new.failure == nil && new.stage == nil && new.text == "t")

        // Phones and Macs of different versions pair and talk.
        func phone(_ s: String) throws -> PhoneHello {
            try EraJSON.decode(PhoneHello.self, from: Data(#"{"deviceName":"n","appVersion":"1","bundleId":"b","pushEnvironment":"sandbox","tapKey":"a","biometricKey":"b"\#(s)}"#.utf8))
        }
        #expect(try phone("").language == nil && phone(#","language":"tr""#).language == .tr && phone(#","language":"de""#).language == .en)
        #expect(String(decoding: try EraJSON.encode([Language.tr]), as: UTF8.self) == #"["tr"]"#)
    }

    @Test func activityAndUrgencyTravel() throws {
        let all: [Message] = [.activity(SessionActivity(sessionId: "s", phase: .waitingAtMac, text: "x", cause: .permission, until: 9, since: 1, at: 2, rev: 3)),
                              .chatUrgent(ChatUrgent(sessionId: "s", messageId: "m"))]
        for m in all { #expect(try EraJSON.decode(Message.self, from: EraJSON.encode(m)) == m) }
        #expect(SessionActivity.Phase.allCases.count == 10)
    }

    // MARK: Relay client without a relay

    func client(_ file: URL, log: @escaping @Sendable (String) -> Void = { _ in }) throws -> RelayClient {
        try RelayClient(config: RelayConfig(relay: "http://127.0.0.1:1", room: "r1", token: "t", rootKey: key.base64url), role: .phone, stateURL: file, log: log)
    }
    func newFile() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("era-core-\(UUID().uuidString).json") }

    @Test func stateFileExistsFromTheStart() throws {
        let f = newFile()
        defer { try? FileManager.default.removeItem(at: f) }
        _ = try client(f)
        #expect(FileManager.default.fileExists(atPath: f.path))
    }

    @Test func aDamagedStateFileIsReported() throws {
        final class Lines: @unchecked Sendable { var all: [String] = [] }
        let f = newFile(), lines = Lines()
        defer { try? FileManager.default.removeItem(at: f) }
        try Data("{".utf8).write(to: f)
        _ = try client(f) { lines.all.append($0) }
        #expect(lines.all.count == 1)
    }

    @Test func whetherAMessageFitsIsKnownBefore() async throws {
        let f = newFile()
        defer { try? FileManager.default.removeItem(at: f) }
        let c = try client(f)
        func message(_ n: Int) -> Message { .chat(ChatMessage(id: "1", sessionId: "s", author: .user, text: String(repeating: "x", count: n), createdAt: 1)) }
        // The longest one that `send` takes.
        var fits = 100_000, not = 300_000
        while not - fits > 1 { let n = (fits + not) / 2; if RelayClient.fits(message(n)) { fits = n } else { not = n } }
        try await c.send(message(fits))
        await #expect(throws: RelayError.http(413)) { try await c.send(message(not)) }
    }

    @Test func whatIsWithdrawnIsGoneAndTheRestWaits() async throws {
        let f = newFile()
        defer { try? FileManager.default.removeItem(at: f) }
        let c = try client(f), m = Message.callAnswer(CallRef(callId: "c"))
        for _ in 0..<3 { try await c.send(m, group: "a") }
        await c.withdraw("b")
        #expect(await !c.waitUntilSent(timeoutSeconds: 0))
        await c.withdraw("a")
        #expect(await c.waitUntilSent(timeoutSeconds: 0))
        // Not even after a restart.
        #expect(try await client(f).waitUntilSent(timeoutSeconds: 0))
        try await c.send(m)
        try await c.send(m, group: "a")
        await c.withdraw("a")
        #expect(await !c.waitUntilSent(timeoutSeconds: 0))
    }

    @Test func tooLargeMessagesAreRefusedAndTheRestWaits() async throws {
        let f = newFile()
        defer { try? FileManager.default.removeItem(at: f) }
        let c = try client(f)
        await #expect(throws: RelayError.http(413)) { try await c.send(.chat(ChatMessage(sessionId: "s", author: .user, text: String(repeating: "x", count: 200_000)))) }
        #expect(await c.waitUntilSent(timeoutSeconds: 0))
        try await c.send(.chat(ChatMessage(sessionId: "s", author: .user, text: String(repeating: "x", count: 190_000))))
        #expect(await !c.waitUntilSent(timeoutSeconds: 0.05))
    }
}
