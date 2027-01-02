import CryptoKit
import Foundation
import Network

/// What the Mac shows live in a call.
public struct LiveSource: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case simulator, browser, app
        /// A moving picture without content, to try the connection.
        case test
    }
    public var kind: Kind
    /// What it is called on the call screen: the app, or the device.
    public var name: String
    public init(kind: Kind, name: String) { self.kind = kind; self.name = name }
}

/// Mac to phone: the live picture of a call. The newest one counts.
public struct CallLive: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        /// The phone opens its live socket for `stream` and waits for the first frame.
        case on
        case off
        /// It was wanted and cannot be shown. What the user should know about it is said by voice.
        case failed
    }
    public var callId: String
    /// Rises with every message of this kind in a call. Whatever is not above the last one is old.
    public var number: Int
    public var state: State
    /// Names the stream; its frames can only be opened with this. New with every start.
    public var stream: String?
    public var source: LiveSource?
    public init(callId: String, number: Int, state: State, stream: String? = nil, source: LiveSource? = nil) {
        self.callId = callId; self.number = number; self.state = state; self.stream = stream; self.source = source
    }
}

/// Mac to phone: what became of the work that the user gave during this call. What is being done meanwhile tells `SessionActivity`.
public struct CallWork: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        /// The Mac has it, and Claude reads it after the present step.
        case waiting
        /// Claude has read it and works on it.
        case working
        /// The turn is over; the voice tells at once how it went.
        case done
        /// Nothing is left to show.
        case gone
    }
    public var callId: String
    /// Rises with every message of this kind in a call. Whatever is not above the last one is old.
    public var number: Int
    public var state: State
    public init(callId: String, number: Int, state: State) { self.callId = callId; self.number = number; self.state = state }
}

/// Phone to Mac: the user pressed the button for the live picture.
public struct CallShow: Codable, Sendable, Hashable {
    public var callId: String
    public var isWanted: Bool
    public init(callId: String, isWanted: Bool) { self.callId = callId; self.isWanted = isWanted }
}

public enum LiveError: Error, Sendable, Equatable { case badFrame, old, tooLarge }

/// Seals the frames of one stream. On the wire: flags (1 byte), number (8 bytes, big endian), then nonce, ciphertext and tag of ChaCha20-Poly1305.
/// The relay reads nothing but the first bit of the flags.
public struct LiveCipher: Sendable {
    /// So many bytes the relay takes at once.
    public static let maxFrame = 512 * 1024
    static let head = 9
    private let stream: String
    private let role: Role
    private let macKey: SymmetricKey
    private let phoneKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    /// `key`: from `SecureChannel.liveKey`.
    public init(key: Data, stream: String, role: Role) throws {
        guard key.count == 32 else { throw EraError.badKey }
        let root = SymmetricKey(data: key)
        func derive(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: Data(stream.utf8), info: Data("era1 live \(info)".utf8), outputByteCount: 32)
        }
        self.stream = stream; self.role = role
        macKey = derive("mac to phone"); phoneKey = derive("phone to mac")
        // A phone may open the same stream anew, and must not look like an old one to the Mac then.
        if role == .phone { sent = UInt64(Millis.now) * 1000 }
    }

    private func aad(_ head: Data, _ from: Role) -> Data { Data("era1|live|\(stream)|\(from.rawValue)|".utf8) + head }

    /// The number of the frame, and what goes to the relay.
    public mutating func seal(_ packet: LivePacket) throws -> (number: UInt64, data: Data) {
        sent += 1
        var head = Data([packet.isKey ? 1 : 0])
        withUnsafeBytes(of: sent.bigEndian) { head.append(contentsOf: $0) }
        let box = try ChaChaPoly.seal(packet.data, using: role == .mac ? macKey : phoneKey, authenticating: aad(head, role)).combined
        guard head.count + box.count <= Self.maxFrame else { throw LiveError.tooLarge }
        return (sent, head + box)
    }

    /// Takes only numbers above the last one.
    public mutating func open(_ data: Data) throws -> (number: UInt64, packet: LivePacket) {
        let data = Data(data)
        guard data.count > Self.head + 28 else { throw LiveError.badFrame }
        let head = data.prefix(Self.head), number = head.dropFirst().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard number > received else { throw LiveError.old }
        guard let box = try? ChaChaPoly.SealedBox(combined: data.dropFirst(Self.head)),
              let plain = try? ChaChaPoly.open(box, using: role == .mac ? phoneKey : macKey, authenticating: aad(head, role.peer)) else { throw LiveError.badFrame }
        guard let packet = LivePacket(plain) else { throw LiveError.badFrame }
        received = number
        return (number, packet)
    }
}

public extension SecureChannel {
    /// The key for the live pictures of this pairing. The process that captures gets only this one.
    var liveKey: Data { key(for: "live") }
}

/// What is inside a frame.
public enum LivePacket: Sendable, Hashable {
    /// Mac: H.264 with four length bytes in front of every unit. `sets`: SPS and PPS, only with a key frame. `at`: milliseconds on the clock of the Mac.
    case video(Data, sets: [Data], at: UInt64)
    /// Phone: everything up to this number has arrived. `isBroken`: nothing can be decoded before the next key frame.
    case seen(UInt64, isBroken: Bool)
    /// Mac: where it can be reached without the relay by a phone in the same network. Always right before a key frame. `LiveSocket` keeps it to itself.
    case near([String], port: UInt16)

    var isKey: Bool { if case .video(_, let sets, _) = self { !sets.isEmpty } else { false } }

    var data: Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        switch self {
        case .video(let units, let sets, let at):
            put(UInt8(1)); put(at); put(UInt8(sets.count))
            for s in sets { put(UInt16(s.count)); d.append(s) }
            d.append(units)
        case .seen(let number, let isBroken):
            put(UInt8(2)); put(number); put(UInt8(isBroken ? 1 : 0))
        case .near(let hosts, let port):
            put(UInt8(3)); put(port); d.append(Data(hosts.joined(separator: " ").utf8))
        }
        return d
    }

    init?(_ data: Data) {
        var rest = data[...]
        func take<T: FixedWidthInteger>(_: T.Type) -> T? {
            let n = MemoryLayout<T>.size
            guard rest.count >= n else { return nil }
            defer { rest = rest.dropFirst(n) }
            return rest.prefix(n).reduce(T(0)) { ($0 << (n > 1 ? 8 : 0)) | T(truncatingIfNeeded: $1) }
        }
        switch take(UInt8.self) {
        case 1:
            guard let at = take(UInt64.self), let count = take(UInt8.self) else { return nil }
            var sets: [Data] = []
            for _ in 0..<count {
                guard let n = take(UInt16.self), rest.count >= Int(n) else { return nil }
                sets.append(Data(rest.prefix(Int(n))))
                rest = rest.dropFirst(Int(n))
            }
            self = .video(Data(rest), sets: sets, at: at)
        case 2:
            guard let number = take(UInt64.self), let broken = take(UInt8.self) else { return nil }
            self = .seen(number, isBroken: broken != 0)
        case 3:
            guard let port = take(UInt16.self) else { return nil }
            self = .near(String(decoding: rest, as: UTF8.self).split(separator: " ").prefix(4).map(String.init), port: port)
        default: return nil
        }
    }
}

/// Decides on the Mac when the next picture may be captured, and how many bits it may have. Voice goes over the same line, so pictures never queue up:
/// one that would have to wait is left out before it is encoded, and so nothing that later ones refer to is missing.
public struct LivePacer: Sendable {
    /// Of the pictures. More would hardly be seen, and would fill a line that voice needs too.
    public static let bitrates = 250_000...4_500_000
    /// More than this nobody needs to know of a line. What it carries beyond the pictures is room to catch up after a stall.
    static let most = 10_000_000
    /// What a line gets to begin with, and once it has carried a big picture well. More than this only while pictures really use it: a still screen says nothing about the line.
    static let usual = 900_000
    /// So much longer than the line needs anyway may a frame be on its way before the next one waits.
    static let slack: UInt64 = 150
    /// And so much longer on the straight way, where nothing queues up.
    static let longSlack: UInt64 = 600
    /// At least so many are on their way, or a far relay would allow only one per round trip.
    static let least = 2
    /// From so many bytes on, a frame that had the line to itself tells how fast that is.
    static let big = 6_000
    /// Nothing was confirmed for so long: the phone has gone, or the line has.
    public static let silence: UInt64 = 5_000

    /// What the line carries, as far as is known. The room on it goes by this.
    private var line = usual
    /// So much of it, in percent, the pictures aim at. Less when even then too many of them find no room: a lively picture takes more than it is given.
    private var share = 100
    public var bitrate: Int { min(max(line * share / 100, Self.bitrates.lowerBound), Self.bitrates.upperBound) }
    /// Pictures per second at most. Movement is given up last: fewer bits first make the pictures softer.
    public private(set) var fps = 60
    /// The shortest way there and back in the last 10 to 20 s: the way itself can get longer, for example in another cell.
    public private(set) var trip: UInt64?
    private var lowest: (ever: UInt64, now: UInt64, before: UInt64, since: UInt64)?
    private var waiting: [(number: UInt64, bytes: Int, at: UInt64, isAlone: Bool)] = []
    private var sentAt: UInt64 = 0, changedAt: UInt64 = 0
    /// A big frame that had the line to itself, and how long it took.
    private var probe: (bytes: Int, took: UInt64)?
    /// What the last one said when it was less than hoped. A single late answer is only how mobile lines are.
    private var doubt: Int?
    private var hasProbed = false
    private var lateSince: UInt64?
    /// At this much the line was too slow. Up to there the way is quick, beyond it careful.
    private var ceiling: Int?
    /// New pictures in this second, and how many of them the line had no room for.
    private var tries: (since: UInt64, all: Int, held: Int) = (0, 0, 0)
    /// Pictures have waited for room since the line last got a new value.
    private var isFull = false
    /// The pictures go through the network of a home, not over the relay. That carries far more than they need, and what is late there is late because radio fell silent.
    public private(set) var isStraight = false
    /// What has arrived in this second, and how many bits a second it was in the last one.
    private var flow: (since: UInt64, bytes: Int, before: Int)?
    /// The last confirmation.
    private var heardAt: UInt64 = 0
    /// Since when all is well, and what has arrived since then.
    private var calm: (since: UInt64, frames: Int, bytes: Int)?

    public init() {}

    /// The bitrate that the size of a new picture goes by. Nobody knows yet what a new line can carry, so its first picture is a small one.
    public var sizing: Int { trip == nil ? Self.bitrates.lowerBound : bitrate }

    private var bitsUnderWay: Int { waiting.reduce(0) { $0 + $1.bytes } * 8 }

    public func maySend(now: UInt64) -> Bool {
        guard let first = waiting.first else { return true }
        let trip = trip ?? 100
        if isStraight { return bitsUnderWay <= line / 1000 * Int(trip + Self.longSlack) && (waiting.count < Self.least || now &- first.at <= trip + Self.longSlack) }
        // Radio falls silent for a moment now and then. On a line with room to spare the pictures of that moment arrive right after it, and the phone can still show them in step.
        let isRoomy = line >= bitrate * 3 / 2
        // The first pictures of an animation would otherwise all be in the line before one of them is late.
        guard bitsUnderWay <= line / 1000 * Int(trip + (isRoomy ? Self.slack : Self.slack / 3)) else { return false }
        return waiting.count < Self.least || now &- first.at <= trip + (isRoomy ? 2 : 1) * Self.slack
    }

    /// Told for every new picture that was due. Too many without room can mean two things. As long as the confirmations come in time, the line may well carry more,
    /// and `seen` lets it try: to give the pictures fewer bits then would make the room smaller and smaller. Only when the line has shown its limit, there are fewer bits for each, so that more of them fit.
    public mutating func tried(isHeld: Bool, now: UInt64) {
        if now &- tries.since >= 500 {
            let t = tries
            tries = (now, 0, 0)
            if t.all >= 8, now &- t.since < 1_000 {
                if t.held * 8 > t.all {
                    if isAtLimit, bitrate > Self.bitrates.lowerBound { share = max(share * 8 / 10, 5); setFps() }
                } else if t.held == 0, share < 100 { share = min(100, share + 2); setFps() }
            }
        }
        // While nothing at all is confirmed the line has stopped, which says nothing about how much it carries.
        if isHeld, now &- heardAt > 200 { return }
        tries.all += 1
        if isHeld { tries.held += 1; isFull = true }
    }

    /// It cannot be tried quickly whether the line carries more.
    private var isAtLimit: Bool { line >= Self.most || lateSince != nil || isNear }
    private var isNear: Bool { ceiling.map { line * 3 / 2 >= $0 } ?? false }

    /// Sending a still picture again can wait until next to nothing is under way.
    public var maySharpen: Bool { bitsUnderWay <= bitrate / 10 }

    /// The oldest frame has waited for its confirmation for too long.
    public func isSilent(now: UInt64) -> Bool { waiting.first.map { now &- $0.at > Self.silence } ?? false }

    public mutating func sent(_ number: UInt64, bytes: Int, now: UInt64) {
        waiting.append((number, bytes, now, waiting.isEmpty && now &- sentAt >= 100))
        sentAt = now
    }

    /// How long ago this frame, or the one before it, went out. Nil when it is confirmed already.
    public func time(of number: UInt64, now: UInt64) -> UInt64? { waiting.last { $0.number <= number }.map { now &- $0.at } }

    /// Returns whether `bitrate` is another one now.
    @discardableResult
    public mutating func seen(_ number: UInt64, now: UInt64) -> Bool {
        guard let last = waiting.last(where: { $0.number <= number }) else { return false }
        let old = bitrate, took = now &- last.at, isFirst = trip == nil
        var bytes = 0
        for f in waiting where f.number <= number { calm?.frames += 1; calm?.bytes += f.bytes; bytes += f.bytes }
        heardAt = now
        count(bytes, now)
        waiting.removeAll { $0.number <= number }
        let best = learn(took, now)
        if last.isAlone, last.bytes >= Self.big { probe = (last.bytes, took) }
        // How long the way itself is, the very first frame cannot tell.
        if let p = probe, !isFirst {
            probe = nil
            let extra = p.took &- min(best, p.took), speed = p.bytes * 8_000 / Int(max(extra, 50))
            // Less than that cannot be told from the way itself, and then the line is at least so fast.
            if speed < line, extra > 50 {
                // The first one is all that is known of the line. Later the better one of two counts.
                if !hasProbed { set(speed, now) } else if let d = doubt { set(min(line, max(speed, d)), now); doubt = nil } else { doubt = speed }
            } else {
                doubt = nil
                if line < Self.usual { set(min(speed, Self.usual), now) }
            }
            hasProbed = true
        } else if took > best + Self.slack {
            // One late frame is how mobile lines are. A queue stays, or is long at once.
            let since = lateSince ?? now
            lateSince = since
            if now &- since >= 300 {
                calm = nil
                // Only what went out since then tells whether that was enough.
                if now &- changedAt >= 500, last.at >= changedAt { lower(max(line * 7 / 10, carried(now)), now) }
            }
            return bitrate != old
        } else if took <= best + Self.slack / 2 {
            let c = calm ?? (now, 0, 0), time = now &- c.since, isNear = isNear
            calm = c
            // What the last step has brought shows after one way there and back.
            if time >= (isNear ? 3_000 : isFull ? max(200, best * 3 / 2) : 600) {
                // On few bits it is enough that they move.
                if isFull || (line < Self.usual ? c.frames * 100 >= Int(time) : c.bytes * 8 >= line / 2000 * Int(time)) {
                    set(isNear ? line * 11 / 10 : line * 3 / 2, now)
                    // What it has carried says more than one picture after a pause.
                    hasProbed = true; doubt = nil
                    // It carries clearly more than it did then, so it is another line now.
                    if let top = ceiling, line > top * 5 / 4 { ceiling = nil }
                }
                calm = (now, 0, 0)
            }
        }
        lateSince = nil
        return bitrate != old
    }

    /// What has arrived, the line has carried. It is never taken for slower than that, however late something was.
    private mutating func count(_ bytes: Int, _ now: UInt64) {
        var f = flow ?? (now, 0, 0)
        let time = now &- f.since
        if time >= 1_000 { f = (now, 0, time < 1_500 ? f.bytes * 8_000 / Int(time) : 0) }
        f.bytes += bytes
        flow = f
        if carried(now) > line { set(carried(now), now) }
    }

    private func carried(_ now: UInt64) -> Int { flow.map { now &- $0.since < 1_500 ? $0.before * 9 / 10 : 0 } ?? 0 }

    private mutating func learn(_ took: UInt64, _ now: UInt64) -> UInt64 {
        var l = lowest ?? (took, took, took, now)
        if now &- l.since >= 10_000 { (l.before, l.now, l.since) = (l.now, took, now) }
        l.now = min(l.now, took); l.ever = min(l.ever, took)
        lowest = l
        // Not without a limit, or a queue that the pictures make themselves would pass for the way.
        let best = min(l.now, l.before, l.ever + 300)
        trip = best
        return best
    }

    private mutating func set(_ value: Int, _ now: UInt64) {
        line = min(max(value, Self.bitrates.lowerBound), Self.most)
        changedAt = now
        isFull = false
        setFps()
    }

    private mutating func setFps() {
        // A lively picture takes more bits than it is given. What has arrived all the same counts as well.
        let b = max(bitrate, flow?.before ?? 0)
        // With a distance between up and down, or it would go back and forth.
        fps = b >= 750_000 ? 60 : b >= 600_000 ? max(fps, 30) : b >= 380_000 ? 30 : b >= 300_000 ? min(fps, 30) : 15
    }

    private mutating func lower(_ value: Int, _ now: UInt64) {
        ceiling = line
        set(value, now)
        calm = nil
    }

    /// Nothing comes through any more, so the line gets as little as possible.
    public mutating func slow(now: UInt64) { set(Self.bitrates.lowerBound, now); calm = nil }

    /// The connection is a new one: what was on its way is lost.
    public mutating func reset(isStraight: Bool = false) {
        waiting = []; trip = nil; lowest = nil; probe = nil; doubt = nil; hasProbed = isStraight; lateSince = nil; calm = nil; tries = (0, 0, 0); isFull = false; flow = nil
        // What is known of the one way says nothing about the other.
        if isStraight || self.isStraight { line = isStraight ? Self.most : Self.usual; share = 100; ceiling = nil; setFps() }
        self.isStraight = isStraight
    }
}

/// The second connection to the relay, only for live pictures. Nothing is kept anywhere: what does not arrive is gone.
public actor LiveSocket {
    public enum Event: Sendable {
        /// Whether the other device is on the line. The Mac begins with a key frame each time it comes.
        case peer(Bool)
        case packet(LivePacket, number: UInt64)
        /// Lost, and being opened again.
        case lost
        /// It will not come back: an older relay without this route (404), a token that no longer counts (401),
        /// or another socket of the same device that keeps the place (4000).
        case refused(Int)
    }

    public struct Address: Codable, Sendable {
        /// http(s) origin of the relay.
        public var relay: String
        public var room: String
        public var token: String
        public var key: Data
        public var stream: String
        public init(_ c: RelayConfig, stream: String) throws {
            guard let root = Data(base64url: c.rootKey) else { throw EraError.badKey }
            relay = c.relay; room = c.room; token = c.token; self.stream = stream
            key = try SecureChannel(rootKey: root, room: c.room, role: .mac).liveKey
        }
    }

    public nonisolated let events: AsyncStream<Event>
    private let yield: AsyncStream<Event>.Continuation
    private let address: Address
    private var cipher: LiveCipher
    private let session = URLSession(configuration: .ephemeral)
    private var socket: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private var hasPeer = false
    private var isStopped = false
    private var wasConnected = false
    private var timesReplaced = 0
    private var heardAt = ContinuousClock.now

    private let role: Role
    private let usesNear: Bool
    /// The short way, while it is open. Everything goes over it then; the relay only stands by.
    private var near: NWConnection?
    private var nearSince = ContinuousClock.now
    /// Since when the Mac has waited for an answer on it.
    private var nearAsked: ContinuousClock.Instant?
    private var listener: (listener: NWListener, port: UInt16)?
    /// Callers that have not shown yet who they are.
    private var callers = 0
    /// Where the Mac says that it is.
    private var offer: (hosts: [String], port: UInt16)?
    /// Looks after the short way.
    private var nearTask: Task<Void, Never>?
    /// So long without an answer, and the pictures go over the relay again.
    private static let nearPatience = Duration.milliseconds(1_500)

    /// `usesNear`: goes straight to the other device while both are in the same network.
    public init(_ address: Address, role: Role, usesNear: Bool = false) throws {
        self.address = address; self.role = role; self.usesNear = usesNear
        cipher = try LiveCipher(key: address.key, stream: address.stream, role: role)
        (events, yield) = AsyncStream.makeStream(of: Event.self)
    }

    public func start() { if loop == nil, !isStopped { loop = Task { await self.run() } } }

    /// Whether the pictures go straight to the other device now.
    public var isNear: Bool { near != nil }

    /// Leaves the line until the next `start`. The numbers go on, or the other device would take everything after it for old.
    public func pause() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        hasPeer = false
        leaveNear()
    }

    private func leaveNear() {
        nearTask?.cancel(); nearTask = nil
        near?.cancel(); near = nil
        listener?.listener.cancel(); listener = nil
        offer = nil
    }

    /// For good.
    public func stop() {
        isStopped = true
        loop?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        leaveNear()
        yield.finish()
        session.invalidateAndCancel()
    }

    /// The number of the frame. Nil: it did not go out.
    @discardableResult
    public func send(_ packet: LivePacket) async -> UInt64? {
        if let near {
            guard let f = try? cipher.seal(packet) else { return nil }
            if nearAsked == nil { nearAsked = .now }
            LiveNear.send(f.data, over: near)
            return f.number
        }
        guard hasPeer, let socket, let f = try? cipher.seal(packet) else { return nil }
        // Not awaited by whoever captures: the confirmation of the phone tells how the line is.
        socket.send(.data(f.data)) { _ in }
        return f.number
    }

    // MARK: The short way

    private func offerNear(_ port: UInt16, over ws: URLSessionWebSocketTask) {
        let hosts = LiveNear.addresses()
        guard !hosts.isEmpty, let f = try? cipher.seal(.near(hosts, port: port)) else { return }
        ws.send(.data(f.data)) { _ in }
    }

    /// Mac: somebody in the network has connected.
    private func called(_ c: NWConnection) async {
        guard !isStopped, listener != nil, callers < 4 else { return c.cancel() }
        callers += 1
        let late = Task { try await Task.sleep(for: .seconds(3)); c.cancel() }
        let isOpen = await LiveNear.opened(c, within: .seconds(3)), first = isOpen ? await LiveNear.next(from: c, atMost: LiveNear.maxAnswer) : nil
        late.cancel()
        callers -= 1
        guard let first, !isStopped, listener != nil, let f = try? cipher.open(first), case .seen = f.packet else { return c.cancel() }
        adopt(c)
        // What was on the long way counts as lost.
        yield.yield(.peer(true))
        nearTask?.cancel()
        nearTask = Task {
            while !Task.isCancelled, (try? await Task.sleep(for: .milliseconds(250))) != nil {
                if let asked = nearAsked, .now - asked > Self.nearPatience { return closeNear() }
            }
        }
    }

    /// Phone: tries it as long as the Mac is there. The user may allow it only later, or come home during the call.
    private func take(_ hosts: [String], _ port: UInt16) {
        let hosts = hosts.filter { LiveNear.isPrivate($0) }
        guard usesNear, role == .phone, !hosts.isEmpty, loop != nil else { return }
        offer = (hosts, port)
        guard nearTask == nil else { return }
        nearTask = Task {
            var delay = 3.0
            while !Task.isCancelled {
                if near == nil, let offer, let c = await LiveNear.connect(offer.hosts, offer.port) {
                    // Only the Mac of this pairing can open it, and only then it says anything.
                    guard !Task.isCancelled, !isStopped, let f = try? cipher.seal(.seen(0, isBroken: false)) else { return c.cancel() }
                    LiveNear.send(f.data, over: c)
                    adopt(c)
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = near == nil ? min(delay * 2, 30) : 3
            }
        }
    }

    private func adopt(_ c: NWConnection) {
        near?.cancel()
        near = c; nearSince = .now; nearAsked = nil
        Task {
            while let d = await LiveNear.next(from: c, atMost: role == .mac ? LiveNear.maxAnswer : LiveCipher.maxFrame), near === c {
                nearAsked = nil
                if let f = try? cipher.open(d) { yield.yield(.packet(f.packet, number: f.number)) }
            }
            if near === c { closeNear() } else { c.cancel() }
        }
    }

    /// The relay takes over at once, with a key frame.
    private func closeNear() {
        guard let c = near else { return }
        near = nil; nearAsked = nil
        c.cancel()
        if role == .mac, !isStopped { yield.yield(hasPeer ? .peer(true) : .lost) }
    }

    private func run() async {
        var delay = 0.3
        if usesNear, role == .mac, listener == nil {
            listener = await LiveNear.listen { [weak self] c in Task { if let self { await self.called(c) } else { c.cancel() } } }
            // Stopped meanwhile.
            if Task.isCancelled || isStopped { return leaveNear() }
        }
        while !Task.isCancelled {
            let began = Date(), refused = await connect()
            if Task.isCancelled { return }
            hasPeer = false
            if let refused { yield.yield(.refused(refused)); return yield.finish() }
            if near == nil { yield.yield(.lost) }
            if Date().timeIntervalSince(began) > 10 { delay = 0.3 }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 5)
        }
    }

    private func heard() { heardAt = .now }

    private func connect() async -> Int? {
        guard var url = URLComponents(string: address.relay) else { return 400 }
        url.scheme = url.scheme == "http" ? "ws" : "wss"
        url.path = "/v1/rooms/\(address.room)/live"
        guard let u = url.url else { return 400 }
        var r = URLRequest(url: u)
        r.timeoutInterval = 10
        r.setValue("Bearer \(address.token)", forHTTPHeaderField: "Authorization")
        let ws = session.webSocketTask(with: r)
        ws.maximumMessageSize = LiveCipher.maxFrame
        socket = ws
        ws.resume()
        heard()
        let ping = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(5))
                // On a slow line the answer to a ping stands behind pictures, so whatever comes counts.
                if .now - heardAt > .seconds(9) { return ws.cancel(with: .abnormalClosure, reason: nil) }
                ws.sendPing { e in if e == nil { Task { await self.heard() } } }
            }
        }
        defer { ping.cancel(); ws.cancel(with: .goingAway, reason: nil) }
        struct Frame: Decodable { var t: String; var peer: Bool }
        do {
            while !Task.isCancelled {
                let message = try await ws.receive()
                heard()
                switch message {
                case .string(let s):
                    guard let f = try? EraJSON.decode(Frame.self, from: Data(s.utf8)), f.t == "live" else { continue }
                    hasPeer = f.peer
                    wasConnected = true
                    // The pictures do not go this way now.
                    if near != nil { continue }
                    if f.peer, let listener { offerNear(listener.port, over: ws) }
                    yield.yield(.peer(f.peer))
                case .data(let d):
                    guard let f = try? cipher.open(d) else { continue }
                    if case .near(let hosts, let port) = f.packet { take(hosts, port); continue }
                    // The Mac has given the short way up. In the first moment these are only the last ones on the long way.
                    if role == .phone, near != nil, .now - nearSince > .seconds(3) { closeNear() }
                    yield.yield(.packet(f.packet, number: f.number))
                @unknown default: continue
                }
            }
        } catch {
            let status = (ws.response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || ws.closeCode.rawValue == 4001 { return 401 }
            // Once it was connected, a 404 comes from the proxy in front of a relay that is just starting again.
            if status == 404, !wasConnected { return 404 }
            if ws.closeCode.rawValue == 4000 {
                // Two that both came back would push each other out for ever. The one that was there first is the first to give up.
                timesReplaced += 1
                if timesReplaced > 1 { return 4000 }
            }
        }
        return nil
    }
}

/// Decides on the phone when a picture is shown. They are taken in even steps and arrive in uneven ones, so each waits a little:
/// as long as the slower ones of the last seconds needed, and never longer than a moment.
public struct LivePlayout: Sendable {
    /// Milliseconds that a picture waits at least and at most.
    static let waits = 12.0...600.0
    /// One step of a screen with 60 pictures a second.
    static let step = 1000.0 / 60

    /// How much longer than the fastest one a picture takes, for nearly all of them.
    public private(set) var wait = 100.0
    /// The latest picture of the last 30 to 60 s. Radio stalls come again and again, some seconds apart, and each one that is not waited for is seen.
    private var latest: (now: Double, before: Double, since: Double)?
    /// The shortest way in the last 5 to 10 s, clocks included: that of the Mac is another one.
    private var lowest: (now: Double, before: Double, since: Double)?
    private var last: (at: UInt64, even: Double, shown: Double)?

    public init() {}

    /// When to show it, in milliseconds on the clock of `now`. `at`: when it was taken, on the clock of the Mac. Rises with every picture.
    public mutating func due(at: UInt64, now: Double) -> Double {
        let way = now - Double(at)
        var l = lowest ?? (way, way, now)
        if now - l.since >= 5_000 { l = (way, l.now, now) }
        l.now = min(l.now, way)
        lowest = l
        let base = min(l.now, l.before), late = way - base + 6
        var h = latest ?? (late, late, now)
        if now - h.since >= 30_000 { h = (late, h.now, now) }
        h.now = max(h.now, late)
        latest = h
        // More at once, less only little by little.
        let need = max(h.now, h.before)
        wait = min(max(late > wait ? late : wait - (wait - need) * 0.002, Self.waits.lowerBound), Self.waits.upperBound)

        var even = Double(at)
        if let last, at > last.at {
            // The clock of the Mac counts whole milliseconds, and its timers are not exact either.
            let steps = ((Double(at) - last.even) / Self.step).rounded()
            let planned = last.even + steps * Self.step
            if steps >= 1, steps <= 6, abs(Double(at) - planned) < 7 { even = planned + (Double(at) - planned) * 0.05 }
        }
        let shown = max(even + base + wait, (last?.shown ?? -.infinity) + 1)
        last = (at, even, shown)
        return shown
    }
}
