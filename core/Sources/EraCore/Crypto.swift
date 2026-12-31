import CryptoKit
import Foundation

public enum EraError: Error, Equatable, Sendable {
    case badKey, badPairingCode, replayed, wrongRoom, decryptionFailed
}

public extension Data {
    init?(base64url s: String) {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        self.init(base64Encoded: t)
    }
    var base64url: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

public enum EraJSON {
    public static func encode<T: Encodable>(_ v: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(v)
    }
    public static func decode<T: Decodable>(_ type: T.Type, from d: Data) throws -> T { try JSONDecoder().decode(type, from: d) }
}

/// What the relay sees. `box` is ChaCha20-Poly1305 (nonce + ciphertext + tag), base64.
public struct Envelope: Codable, Sendable, Hashable {
    public var v: Int
    public var id: String
    public var from: Role
    /// Strictly increasing per sender and room. The receiver refuses anything not above the last one.
    public var seq: Int64
    /// The relay drops the envelope after this time.
    public var expiresAt: Millis
    public var box: String
    public init(v: Int = 1, id: String, from: Role, seq: Int64, expiresAt: Millis, box: String) {
        self.v = v; self.id = id; self.from = from; self.seq = seq; self.expiresAt = expiresAt; self.box = box
    }
}

/// End-to-end encryption between the paired Mac and phone. The root key travels only in the pairing QR code.
public struct SecureChannel: Sendable {
    public let room: String
    public let role: Role
    private let macKey: SymmetricKey
    private let phoneKey: SymmetricKey
    private let pushKey: SymmetricKey
    private let blobKey: SymmetricKey
    private let root: SymmetricKey

    public init(rootKey: Data, room: String, role: Role) throws {
        guard rootKey.count == 32 else { throw EraError.badKey }
        let root = SymmetricKey(data: rootKey)
        func derive(_ info: String) -> SymmetricKey { Self.derive(root, room, info) }
        self.root = root; self.room = room; self.role = role
        macKey = derive("mac to phone"); phoneKey = derive("phone to mac")
        pushKey = derive("push"); blobKey = derive("blob")
    }

    private static func derive(_ root: SymmetricKey, _ room: String, _ info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: Data(room.utf8), info: Data("era1 \(info)".utf8), outputByteCount: 32)
    }
    func key(for info: String) -> Data { Self.derive(root, room, info).withUnsafeBytes { Data($0) } }

    public static func newRootKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    private func key(from r: Role) -> SymmetricKey { r == .mac ? macKey : phoneKey }
    private func aad(_ e: Envelope) -> Data { Data("era1|msg|\(room)|\(e.from.rawValue)|\(e.id)|\(e.seq)|\(e.expiresAt)".utf8) }

    public func seal(_ message: Message, seq: Int64, ttl: TimeInterval, id: String = UUID().uuidString.lowercased()) throws -> Envelope {
        var e = Envelope(id: id, from: role, seq: seq,
                         expiresAt: Millis.now + Millis(ttl * 1000), box: "")
        e.box = try ChaChaPoly.seal(EraJSON.encode(message), using: key(from: role), authenticating: aad(e)).combined.base64EncodedString()
        return e
    }

    /// An envelope of our own with a new number, because a later one was delivered before it.
    func renumber(_ e: Envelope, seq: Int64) throws -> Envelope {
        guard e.from == role, let d = Data(base64Encoded: e.box) else { throw EraError.decryptionFailed }
        var new = e
        new.seq = seq
        new.box = try ChaChaPoly.seal(openBox(d, key(from: role), aad(e)), using: key(from: role), authenticating: aad(new)).combined.base64EncodedString()
        return new
    }

    /// `lastSeq` is the highest sequence number accepted from the peer. Persist `envelope.seq` after success.
    public func open(_ e: Envelope, lastSeq: Int64) throws -> Message {
        guard e.v == 1, e.from == role.peer else { throw EraError.wrongRoom }
        guard e.seq > lastSeq else { throw EraError.replayed }
        guard let d = Data(base64Encoded: e.box) else { throw EraError.decryptionFailed }
        return try EraJSON.decode(Message.self, from: openBox(d, key(from: e.from), aad(e)))
    }

    /// Content for the `era` field of a push payload.
    public func sealPush<T: Encodable>(_ content: T, kind: String) throws -> String {
        try ChaChaPoly.seal(EraJSON.encode(content), using: pushKey, authenticating: Data("era1|push|\(room)|\(kind)".utf8)).combined.base64EncodedString()
    }
    public func openPush<T: Decodable>(_ type: T.Type, _ box: String, kind: String) throws -> T {
        guard let d = Data(base64Encoded: box) else { throw EraError.decryptionFailed }
        return try EraJSON.decode(type, from: openBox(d, pushKey, Data("era1|push|\(room)|\(kind)".utf8)))
    }

    public func sealBlob(_ data: Data, id: String) throws -> Data {
        try ChaChaPoly.seal(data, using: blobKey, authenticating: Data("era1|blob|\(room)|\(id)".utf8)).combined
    }
    public func openBlob(_ data: Data, id: String) throws -> Data {
        try openBox(data, blobKey, Data("era1|blob|\(room)|\(id)".utf8))
    }

    private func openBox(_ d: Data, _ k: SymmetricKey, _ aad: Data) throws -> Data {
        do { return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: d), using: k, authenticating: aad) }
        catch { throw EraError.decryptionFailed }
    }
}

/// Content of the pairing QR code: era://pair?d=<base64url JSON>, also with the scheme messengera.
public struct PairingCode: Codable, Sendable, Hashable {
    public var v: Int
    /// http(s) origin of the relay, without a trailing slash.
    public var relay: String
    public var room: String
    /// One-time code, exchanged at the relay for the phone's token.
    public var code: String
    /// Root key, base64url.
    public var key: String
    public var macName: String
    public init(v: Int = 1, relay: String, room: String, code: String, key: String, macName: String) {
        self.v = v; self.relay = relay; self.room = room; self.code = code; self.key = key; self.macName = macName
    }
    public var url: URL {
        get throws { URL(string: "era://pair?d=" + (try EraJSON.encode(self)).base64url)! }
    }
    public init(url: URL) throws {
        guard url.scheme == "era" || url.scheme == "messengera", url.host == "pair",
              let d = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value,
              let data = Data(base64url: d), let p = try? EraJSON.decode(PairingCode.self, from: data),
              p.v == 1, Data(base64url: p.key)?.count == 32 else { throw EraError.badPairingCode }
        self = p
    }
}

private func sha256Hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

public extension EraRequest {
    /// Covers what is being approved, not how it is described.
    func computeActionHash() -> String {
        struct Action: Encodable {
            let id, session, kind, risk, prompt: String
            let tool, detail: String?
            let choices: [Choice]
            let questions: [Question]
        }
        let a = Action(id: id, session: sessionId, kind: kind.rawValue, risk: risk.rawValue, prompt: prompt,
                       tool: toolName, detail: detail, choices: choices, questions: questions)
        return sha256Hex((try? EraJSON.encode(a)) ?? Data())
    }
}

public extension Decision {
    var signingPayload: Data {
        struct Signed: Encodable {
            let v = "era-decision-1"
            let id, requestId, actionHash, verdict, channel: String
            let choiceId, text: String?
            let answers: [String: [String]]
            let createdAt: Millis
        }
        let s = Signed(id: id, requestId: requestId, actionHash: actionHash, verdict: verdict.rawValue, channel: channel.rawValue,
                       choiceId: choiceId, text: text, answers: answers, createdAt: createdAt)
        return (try? EraJSON.encode(s)) ?? Data()
    }

    /// `publicKey` is x9.63 base64 and must be the pinned key for this decision's channel.
    func isSigned(by publicKey: String) -> Bool {
        let payload = signingPayload
        guard !payload.isEmpty, let k = Data(base64Encoded: publicKey), let s = Data(base64Encoded: signature),
              let key = try? P256.Signing.PublicKey(x963Representation: k),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: s) else { return false }
        return key.isValidSignature(sig, for: payload)
    }
}
