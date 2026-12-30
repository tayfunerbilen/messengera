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
