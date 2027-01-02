import CryptoKit
import EraCore
import Foundation

public struct Push: Sendable, Equatable {
    public enum Kind: String, Sendable { case voip, alert, background, liveactivity }
    public var kind: Kind
    public var token: String
    public var bundleId: String
    public var environment: PhoneHello.PushEnvironment
    public var payload: Data
    /// After this time nobody needs the push any more.
    public var expiresAt: Millis
    /// A newer alert with the same id replaces the older one.
    public var collapseId: String?
    /// Only for `liveactivity`, where Apple counts the urgent ones.
    public var isUrgent = true
    /// How often it was given up because Apple could not be reached.
    public var rounds = 0
}

public enum PushResult: Sendable, Equatable {
    /// The environment that worked; it can differ from the one the phone named.
    case sent(PhoneHello.PushEnvironment)
    /// The token is dead. Do not use it again.
    case tokenGone
    case failed(String)
    /// No connection to Apple; it may work later.
    case unreachable(String)
}

public protocol PushSender: Sendable {
    func send(_ push: Push) async -> PushResult
}

public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Talks to Apple directly. URLSession negotiates HTTP/2 by itself and keeps the connection warm.
public actor APNsClient: PushSender {
    private let keyId: String
    private let teamId: String
    private let key: P256.Signing.PrivateKey
    private let transport: HTTPTransport
    private let now: @Sendable () -> Millis
    private let pause: @Sendable (TimeInterval) async -> Void
    private var token: (value: String, madeAt: Millis)?

    /// Apple refuses tokens older than 60 minutes and complains about new ones more often than every 20.
    static let tokenLife: Millis = 45 * 60_000
    static let tokenMinAge: Millis = 20 * 60_000

    public init(pem: String, keyId: String, teamId: String, transport: HTTPTransport? = nil,
                now: @escaping @Sendable () -> Millis = { .now },
                pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) throws {
        self.key = try Self.parseKey(pem)
        self.keyId = keyId; self.teamId = teamId; self.now = now; self.pause = pause
        self.transport = transport ?? Self.live()
    }

    public static func parseKey(_ pem: String) throws -> P256.Signing.PrivateKey {
        do { return try P256.Signing.PrivateKey(pemRepresentation: pem.trimmingCharacters(in: .whitespacesAndNewlines)) }
        catch { throw EraFailure(tx("The APNs key couldn't be read. Make sure it's the .p8 file you downloaded from Apple.", tr: "APNs anahtarı okunamadı. Apple'dan indirdiğin .p8 dosyasını seçtiğinden emin ol.")) }
    }

    private static func live() -> HTTPTransport {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        let s = URLSession(configuration: c)
        return { r in
            let (d, resp) = try await s.data(for: r)
            guard let h = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (d, h)
        }
    }

    func bearer() throws -> String {
        let t = now()
        if let token, t - token.madeAt < Self.tokenLife, t >= token.madeAt { return token.value }
        let head = Data(#"{"alg":"ES256","kid":"\#(keyId)"}"#.utf8).base64url
        let claims = Data(#"{"iss":"\#(teamId)","iat":\#(t / 1000)}"#.utf8).base64url
        let sig = try key.signature(for: Data("\(head).\(claims)".utf8)).rawRepresentation.base64url
        let value = "\(head).\(claims).\(sig)"
        token = (value, t)
        return value
    }

    static func request(_ p: Push, bearer: String, environment: PhoneHello.PushEnvironment) -> URLRequest {
        let host = environment == .production ? "api.push.apple.com" : "api.sandbox.push.apple.com"
        var r = URLRequest(url: URL(string: "https://\(host)/3/device/")!.appendingPathComponent(p.token))
        r.httpMethod = "POST"
        r.httpBody = p.payload
        r.setValue("bearer \(bearer)", forHTTPHeaderField: "authorization")
        r.setValue(p.kind == .voip ? "\(p.bundleId).voip" : p.kind == .liveactivity ? "\(p.bundleId).push-type.liveactivity" : p.bundleId, forHTTPHeaderField: "apns-topic")
        r.setValue(p.kind.rawValue, forHTTPHeaderField: "apns-push-type")
        r.setValue(p.kind == .background || !p.isUrgent ? "5" : "10", forHTTPHeaderField: "apns-priority")
        // A late ring is worse than none, so Apple must not store it.
        r.setValue(p.kind == .voip ? "0" : String(p.expiresAt / 1000), forHTTPHeaderField: "apns-expiration")
        if p.kind != .voip, let id = p.collapseId { r.setValue(id, forHTTPHeaderField: "apns-collapse-id") }
        return r
    }

    public func send(_ p: Push) async -> PushResult {
        guard !p.token.isEmpty, p.token.allSatisfy(\.isHexDigit) else { return .tokenGone }
        var environment = p.environment, triedOther = false, renewed = false, tries = 0
        while true {
            tries += 1
            var problem = tx("connection error", tr: "bağlantı hatası"), isOffline = false, wait = min(Double(1 << (tries - 1)), 8)
            do {
                let (data, resp) = try await transport(Self.request(p, bearer: bearer(), environment: environment))
                struct Body: Decodable { var reason: String? }
                let reason = (try? JSONDecoder().decode(Body.self, from: data))?.reason ?? "HTTP \(resp.statusCode)"
                switch (resp.statusCode, reason) {
                case (200, _): return .sent(environment)
                case (410, _): return .tokenGone
                case (400, "BadDeviceToken"):
                    // Also what Apple says when a development token goes to production, or the other way round.
                    if triedOther { return .tokenGone }
                    triedOther = true; tries -= 1
                    environment = environment == .production ? .sandbox : .production
                    continue
                case (403, "ExpiredProviderToken"), (403, "InvalidProviderToken"):
                    guard !renewed, let t = token, reason == "ExpiredProviderToken" || now() - t.madeAt >= Self.tokenMinAge else { return .failed(reason) }
                    renewed = true; tries -= 1
                    token = nil
                    continue
                case (429, _), (500..., _):
                    problem = reason
                    if let s = resp.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) { wait = max(wait, s) }
                default: return .failed(reason)
                }
            } catch let e as URLError { problem = tx("network error \(e.code.rawValue)", tr: "ağ hatası \(e.code.rawValue)"); isOffline = true } catch { return .failed(tx("the request couldn't be made", tr: "istek hazırlanamadı")) }
            guard tries < 5, now() + Millis(wait * 1000) < p.expiresAt else { return isOffline ? .unreachable(problem) : .failed(problem) }
            await pause(wait)
        }
    }
}

enum PushPayload {
    fileprivate struct APS: Encodable {
        struct Alert: Encodable { var title = "Messengera", body = tx("New message", tr: "Yeni mesaj") }
        var alert: Alert?
        var mutableContent: Int?
        var sound: String?
        var interruptionLevel: String?
        var contentAvailable: Int?
        enum CodingKeys: String, CodingKey {
            case alert, sound, contentAvailable = "content-available", mutableContent = "mutable-content", interruptionLevel = "interruption-level"
        }
    }
    private struct Payload: Encodable { var aps: APS; var era: String; var glance: String? }
    /// Apple takes no more.
    static let maxBytes = 4096

    static func voip(_ ring: CallRing, channel: SecureChannel) throws -> Data {
        try EraJSON.encode(Payload(aps: APS(), era: channel.sealPush(ring, kind: "voip")))
    }
    /// `urgent`: Claude waits. `quiet`: only appears in the list.
    enum Urgency: String { case urgent = "time-sensitive", normal = "active", quiet = "passive" }

    /// Nothing about the session is readable for Apple; the extension groups by session after decrypting.
    /// `glance`: for the widgets, when there is room for it.
    static func alert(_ a: AlertContent, urgency: Urgency = .urgent, glance: Glance? = nil, channel: SecureChannel) throws -> Data {
        var p = try Payload(aps: APS(alert: .init(), mutableContent: 1, sound: urgency == .quiet ? nil : "default", interruptionLevel: urgency.rawValue), era: channel.sealPush(a, kind: "alert"))
        let small = try EraJSON.encode(p)
        guard let glance else { return small }
        p.glance = try channel.sealPush(glance, kind: "glance")
        let whole = try EraJSON.encode(p)
        return whole.count <= maxBytes ? whole : small
    }

    enum CardEvent: String { case start, update, end }
    private struct CardPayload: Encodable {
        struct Sealed: Encodable { var era: String }
        struct None: Encodable {}
        struct APS: Encodable {
            var timestamp: Millis
            var event: String
            var state: Sealed
            var staleDate, dismissalDate: Millis?
            var attributesType: String?
            var attributes: None?
            /// So that the phone gets an address for the changes.
            var inputPushToken: Int?
            /// Without one Apple begins none. It makes no sound.
            var alert: PushPayload.APS.Alert?
            enum CodingKeys: String, CodingKey {
                case timestamp, event, attributes, alert, state = "content-state", staleDate = "stale-date", dismissalDate = "dismissal-date", attributesType = "attributes-type", inputPushToken = "input-push-token"
            }
        }
        var aps: APS
    }

    /// The card on the lock screen. iOS reads the payload itself, so what it shows stays sealed until the extension draws it.
    static func card(_ event: CardEvent, _ c: WorkCard, channel: SecureChannel) throws -> Data {
        var aps = try CardPayload.APS(timestamp: c.at / 1000, event: event.rawValue, state: .init(era: channel.sealPush(c, kind: "card")))
        switch event {
        case .start:
            aps.attributesType = "WorkAttributes"; aps.attributes = .init(); aps.inputPushToken = 1
            aps.alert = .init(body: tx("Claude is at work", tr: "Claude çalışıyor"))
            aps.staleDate = (c.at + WorkCard.life) / 1000
        case .update: aps.staleDate = (c.at + WorkCard.life) / 1000
        // At once.
        case .end: aps.dismissalDate = c.at / 1000 - 1
        }
        return try EraJSON.encode(CardPayload(aps: aps))
    }

    /// Nothing of it is seen or heard.
    static func glance(_ g: Glance, channel: SecureChannel) throws -> Data {
        try EraJSON.encode(Payload(aps: APS(contentAvailable: 1), era: channel.sealPush(g, kind: "glance")))
    }
}
