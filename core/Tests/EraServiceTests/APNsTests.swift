import CryptoKit
import EraCore
import Foundation
import Testing
@testable import EraService

@Suite struct APNsTests {
    final class Apple: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [(Int, String?)]
        private var seen: [URLRequest] = []
        init(_ a: [(Int, String?)]) { answers = a }
        var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return seen }
        func answer(_ r: URLRequest) -> (Data, HTTPURLResponse) {
            lock.lock(); defer { lock.unlock() }
            seen.append(r)
            let (code, reason) = answers.isEmpty ? (200, nil) : answers.removeFirst()
            return (Data(reason.map { "{\"reason\":\"\($0)\"}" }?.utf8 ?? "".utf8), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: "HTTP/2", headerFields: nil)!)
        }
    }
    let key = P256.Signing.PrivateKey(), clock = TestClock()

    func client(_ apple: Apple) throws -> APNsClient {
        let clock = clock
        return try APNsClient(pem: key.pemRepresentation, keyId: "ABCDEF1234", teamId: "TEAM123456", transport: { apple.answer($0) },
                              now: { clock.now }, pause: { clock.advance($0) })
    }
    func push(_ kind: Push.Kind = .voip, seconds: Double = 35) -> Push {
        Push(kind: kind, token: "aabbcc", bundleId: "com.example.era", environment: .sandbox, payload: Data("{}".utf8),
             expiresAt: clock.now + Millis(seconds * 1000), collapseId: "r1")
    }

    @Test func voipAndAlertHeaders() async throws {
        let apple = Apple([])
        let c = try client(apple)
        #expect(await c.send(push()) == .sent(.sandbox))
        #expect(await c.send(push(.alert)) == .sent(.sandbox))
        let v = apple.requests[0], a = apple.requests[1]
        #expect(v.url?.absoluteString == "https://api.sandbox.push.apple.com/3/device/aabbcc" && v.httpMethod == "POST")
        #expect(v.value(forHTTPHeaderField: "apns-topic") == "com.example.era.voip")
        #expect(v.value(forHTTPHeaderField: "apns-push-type") == "voip")
        #expect(v.value(forHTTPHeaderField: "apns-expiration") == "0" && v.value(forHTTPHeaderField: "apns-priority") == "10")
        #expect(v.value(forHTTPHeaderField: "apns-collapse-id") == nil)
        #expect(a.value(forHTTPHeaderField: "apns-topic") == "com.example.era" && a.value(forHTTPHeaderField: "apns-push-type") == "alert")
        #expect(a.value(forHTTPHeaderField: "apns-collapse-id") == "r1")
    }

    @Test func tokenIsValidES256AndRefreshed() async throws {
        let c = try client(Apple([]))
        let first = try await c.bearer()
        let parts = first.split(separator: ".").map(String.init)
        let head = try EraJSON.decode([String: String].self, from: #require(Data(base64url: parts[0])))
        #expect(head == ["alg": "ES256", "kid": "ABCDEF1234"])
        let claims = try EraJSON.decode(JSONValue.self, from: #require(Data(base64url: parts[1])))
        #expect(claims["iss"] == .string("TEAM123456") && claims["iat"] == .int(clock.now / 1000))
        let sig = try P256.Signing.ECDSASignature(rawRepresentation: #require(Data(base64url: parts[2])))
        #expect(key.publicKey.isValidSignature(sig, for: Data("\(parts[0]).\(parts[1])".utf8)))
        clock.advance(44 * 60)
        #expect(try await c.bearer() == first)
        clock.advance(2 * 60)
        #expect(try await c.bearer() != first)
    }

    @Test func wrongEnvironmentIsTriedOnce() async throws {
        let apple = Apple([(400, "BadDeviceToken"), (200, nil)])
        #expect(try await client(apple).send(push()) == .sent(.production))
        #expect(apple.requests[1].url?.host == "api.push.apple.com")
        #expect(try await client(Apple([(400, "BadDeviceToken"), (400, "BadDeviceToken")])).send(push()) == .tokenGone)
        #expect(try await client(Apple([(410, "Unregistered")])).send(push()) == .tokenGone)
    }

    @Test func expiredTokenIsRenewedOnceAndServerErrorsRetriedInTime() async throws {
        let apple = Apple([(403, "ExpiredProviderToken"), (200, nil)])
        #expect(try await client(apple).send(push()) == .sent(.sandbox))
        #expect(try await client(Apple([(403, "ExpiredProviderToken"), (403, "ExpiredProviderToken")])).send(push()) == .failed("ExpiredProviderToken"))
        // A wrong key does not get better by asking again.
        let wrong = Apple([(403, "InvalidProviderToken")])
        #expect(try await client(wrong).send(push()) == .failed("InvalidProviderToken"))
        #expect(wrong.requests.count == 1)
        #expect(try await client(Apple([(503, "ServiceUnavailable"), (429, "TooManyRequests"), (200, nil)])).send(push()) == .sent(.sandbox))
        let busy = Apple(Array(repeating: (503, "ServiceUnavailable"), count: 9))
        #expect(try await client(busy).send(push(seconds: 2)) == .failed("ServiceUnavailable"))
        #expect(busy.requests.count == 2)
        #expect(try await client(Apple([(400, "DeviceTokenNotForTopic")])).send(push()) == .failed("DeviceTokenNotForTopic"))
    }

    @Test func badKeyIsExplained() { #expect(throws: EraFailure.self) { try APNsClient.parseKey("nope") } }

    @Test func payloadsMatchTheProtocolAndStaySmall() throws {
        let k = SecureChannel.newRootKey()
        let mac = try SecureChannel(rootKey: k, room: "r", role: .mac), phone = try SecureChannel(rootKey: k, room: "r", role: .phone)
        let ring = CallRing(callId: "c", requestId: "r", sessionId: "s", callerName: String(repeating: "ş", count: 80), hasImages: true, expiresAt: 5)
        let v = try PushPayload.voip(ring, channel: mac)
        let vj = try EraJSON.decode(JSONValue.self, from: v)
        #expect(vj["aps"] == .object([:]))
        #expect(try phone.openPush(CallRing.self, vj["era"]!.string!, kind: "voip") == ring)
        #expect(v.count < 5120)
        let content = AlertContent(title: String(repeating: "ş", count: 80), body: String(repeating: "ğ", count: 400), sessionId: "yerel:/Users/ben/Gizli Proje", requestId: UUID().uuidString)
        let a = try PushPayload.alert(content, channel: mac)
        #expect(a.count < 4096)
        let aps = try EraJSON.decode(JSONValue.self, from: a)["aps"]
        #expect(aps == .object(["alert": .object(["title": .string("Messengera"), "body": .string("Yeni mesaj")]), "mutable-content": .int(1), "sound": .string("default"),
                                "interruption-level": .string("time-sensitive")]))
        let quiet = try EraJSON.decode(JSONValue.self, from: PushPayload.alert(content, urgency: .quiet, channel: mac))["aps"]
        #expect(quiet?["sound"] == nil && quiet?["interruption-level"] == .string("passive") && quiet?["mutable-content"] == .int(1))
        #expect(!String(decoding: a, as: UTF8.self).contains("Proje"))
        #expect(try phone.openPush(AlertContent.self, #require(EraJSON.decode(JSONValue.self, from: a)["era"]?.string), kind: "alert") == content)
    }
}
