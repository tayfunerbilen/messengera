import Foundation

public struct RelayConfig: Codable, Sendable, Hashable {
    /// http(s) origin, without a trailing slash.
    public var relay: String
    public var room: String
    public var token: String
    /// 32 bytes, base64url.
    public var rootKey: String
    public init(relay: String, room: String, token: String, rootKey: String) {
        self.relay = relay; self.room = room; self.token = token; self.rootKey = rootKey
    }
    public func channel(role: Role) throws -> SecureChannel {
        guard let k = Data(base64url: rootKey) else { throw EraError.badKey }
        return try SecureChannel(rootKey: k, room: room, role: role)
    }
}

public enum RelayError: Error, Sendable, Equatable {
    case http(Int), badURL, badResponse, offline
}

public enum RelayEvent: Sendable {
    case connected
    case disconnected
    /// The other device opened or closed its connection to the relay.
    case peer(online: Bool)
    case message(Message)
    /// The relay has the envelope with this id, so it has left this device. Not repeated, and an answer that got lost on the way brings it later.
    case stored(id: String)
    /// This envelope will never arrive. `reason`: `too_large`, `bad_request` or `wrong_role` from the relay, `expired` when its time ran out before it could leave.
    case refused(id: String, reason: String)
    /// The relay refused our token: the pairing was replaced or revoked.
    case unauthorized
}

/// One device's connection to the relay: encrypts, retries, keeps order, survives restarts.
public actor RelayClient {
    private struct State: Codable {
        var outSeq: Int64 = 0
        var inSeq: Int64 = 0
        var outbox: [Envelope] = []
    }
    private struct ServerFrame: Decodable {
        var t: String
        var cursor: Int64?
        var env: Envelope?
        var id: String?
        var peer: Bool?
        var online: Bool?
        var code: String?
    }

    public nonisolated let events: AsyncStream<RelayEvent>
    private let yield: AsyncStream<RelayEvent>.Continuation
    private let config: RelayConfig
    private let channel: SecureChannel
    private let stateURL: URL
    private let session: URLSession
    private var state: State
    private var socket: URLSessionWebSocketTask?
    private var isConnected = false
    /// Envelopes the relay has not answered yet, in their order. It answers in the same order.
    private var inFlight: [String] = []
    /// So many leave without waiting while the other device takes them at once: in a call every wait would be a round trip before the first sound.
    /// Otherwise one by one, because the relay may run out of room, and then a later one would overtake the one it refused.
    private var window: Int { isPeerOnline && !isCrowded ? 8 : 1 }
    private var isPeerOnline = false
    /// The relay had no room; true until everything is out.
    private var isCrowded = false
    private var isFlushing = false
    private var loop: Task<Void, Never>?
    private var retryWait: Task<Void, Error>?
    /// Unsent messages that may still be withdrawn, by envelope.
    private var groups: [String: String] = [:]
    /// Set while the relay has no room; sending goes on when it ends.
    private var pause: Task<Void, Never>?
    private let log: @Sendable (String) -> Void
    private var isSaveFailing = false

    /// The relay takes 256 KB for the whole envelope; the rest of it is far below 1 KB.
    static let maxBox = 256 * 1024 - 1024
    /// How far the clocks of the two devices may differ. The relay has already dropped what is too old by its own.
    public static let clockSlack: Millis = 60_000

    /// `stateURL` keeps sequence numbers and unsent messages. Use one file per room. It is written at once when missing,
    /// so a pairing without the file means that the app's data was deleted.
    /// `log` gets English lines without message text or keys.
    public init(config: RelayConfig, role: Role, stateURL: URL, log: @escaping @Sendable (String) -> Void = { _ in }) throws {
        self.config = config
        self.channel = try config.channel(role: role)
        self.stateURL = stateURL
        self.log = log
        if FileManager.default.fileExists(atPath: stateURL.path) {
            do { state = try EraJSON.decode(State.self, from: Data(contentsOf: stateURL)) }
            catch { state = State(); log("relay state could not be read, unsent messages are lost") }
        } else {
            state = State()
            do { try Self.write(state, to: stateURL) } catch { log("relay state could not be saved: \(error)") }
        }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.waitsForConnectivity = false
        session = URLSession(configuration: c)
        (events, yield) = AsyncStream.makeStream(of: RelayEvent.self)
    }

    // MARK: Connection

    public func start() {
        if loop == nil { loop = Task { await self.run() } } else { retryWait?.cancel() }
    }

    public func stop() {
        loop?.cancel(); loop = nil
        retryWait?.cancel()
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        markDisconnected()
    }

    private func run() async {
        var delay = 0.5
        while !Task.isCancelled {
            let began = Date()
            await connectOnce()
            // After `stop()` a new loop may already be connected; this one has no say any more.
            if Task.isCancelled { return }
            markDisconnected()
            if Date().timeIntervalSince(began) > 30 { delay = 0.5 }
            let wait = Task { [delay] in try await Task.sleep(for: .seconds(delay * Double.random(in: 0.8...1.2))) }
            retryWait = wait
            if case .failure = await wait.result { delay = 0.5 } else { delay = min(delay * 2, 15) }
        }
    }

    private func markDisconnected() {
        pause?.cancel(); pause = nil
        guard isConnected else { return }
        isConnected = false
        yield.yield(.disconnected)
    }

    private func connectOnce() async {
        guard var url = URLComponents(string: config.relay) else { return }
        url.scheme = url.scheme == "http" ? "ws" : "wss"
        url.path = "/v1/rooms/\(config.room)/ws"
        guard let u = url.url else { return }
        var r = URLRequest(url: u)
        r.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        let ws = session.webSocketTask(with: r)
        ws.maximumMessageSize = 4 << 20
        socket = ws
        ws.resume()
        let ping = Task { [weak self] in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(20))
                await self?.ping(ws)
            }
        }
        defer { ping.cancel(); ws.cancel(with: .goingAway, reason: nil); if socket === ws { socket = nil } }
        do {
            while !Task.isCancelled {
                let data: Data
                switch try await ws.receive() {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                if Task.isCancelled { return }
                guard let f = try? EraJSON.decode(ServerFrame.self, from: data) else { continue }
                await handle(f, on: ws)
            }
        } catch {
            if (ws.response as? HTTPURLResponse)?.statusCode == 401 { yield.yield(.unauthorized) }
        }
    }

    private func ping(_ ws: URLSessionWebSocketTask) async {
        // A missing pong means a dead connection (sleep, network change): drop it and reconnect.
        let alive = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let once = Once(c)
            ws.sendPing { once.resume($0 == nil) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { once.resume(false) }
        }
        if !alive { ws.cancel(with: .abnormalClosure, reason: nil) }
    }

    private func handle(_ f: ServerFrame, on ws: URLSessionWebSocketTask) async {
        switch f.t {
        case "hello":
            isConnected = true
            yield.yield(.connected)
            isPeerOnline = f.peer ?? false
            yield.yield(.peer(online: isPeerOnline))
            let now = Millis.now
            // Older versions queued envelopes that the relay answers by closing the connection.
            let hopeless = state.outbox.filter { $0.expiresAt <= now || $0.box.utf8.count > Self.maxBox }
            state.outbox.removeAll { e in hopeless.contains { $0.id == e.id } }
            for e in hopeless { yield.yield(.refused(id: e.id, reason: e.expiresAt <= now ? "expired" : "too_large")) }
            inFlight = []
            await flush()
        case "peer":
            isPeerOnline = f.online ?? false
            yield.yield(.peer(online: isPeerOnline))
        case "sent":
            if let i = state.outbox.firstIndex(where: { $0.id == f.id }) {
                let refused = Array(state.outbox[..<i])
                state.outbox.removeSubrange(...i)
                renumber(refused)
                save()
                yield.yield(.stored(id: f.id ?? ""))
            }
            inFlight.removeAll { $0 == f.id }
            groups = groups.filter { g in state.outbox.contains { $0.id == g.key } }
            if state.outbox.isEmpty { isCrowded = false }
            await flush()
        case "error":
            await refused(f.id ?? inFlight.first, f.code)
        case "msg":
            guard let e = f.env, let cursor = f.cursor else { return }
            // Undecryptable or replayed envelopes are acknowledged too, or they would block the queue forever.
            do {
                let m = try channel.open(e, lastSeq: state.inSeq)
                state.inSeq = e.seq
                save()
                if e.expiresAt + Self.clockSlack > .now { yield.yield(.message(m)) }
            } catch EraError.replayed {
                log("envelope \(e.seq) dropped as a repeat, already at \(state.inSeq)")
            } catch {
                log("envelope \(e.seq) could not be opened")
            }
            try? await ws.send(.string("{\"t\":\"ack\",\"cursor\":\(cursor)}"))
        default: break
        }
    }

    // MARK: Messages

    /// Whether `send` takes a message of this size.
    public static func fits(_ message: Message) -> Bool {
        // Nonce and tag take 28 bytes, and base64 makes four out of three.
        ((try? EraJSON.encode(message))?.count).map { ($0 + 28 + 2) / 3 * 4 <= maxBox } ?? false
    }

    /// Queues the message; it is sent now or after the next reconnect, until `ttl` seconds have passed.
    /// Throws `RelayError.http(413)` when it is too large for the relay.
    /// Returns the id of the envelope, which `stored` and `refused` name later. They may come before this returns: who needs to know it by then gives the id.
    /// `group`: what `withdraw` takes back together.
    @discardableResult
    public func send(_ message: Message, ttl: TimeInterval = 7 * 86_400, id: String = UUID().uuidString.lowercased(), group: String? = nil) async throws -> String {
        // The clock keeps the numbers rising even when the state file was lost or restored from a backup.
        let seq = max(state.outSeq + 1, .now)
        let e = try channel.seal(message, seq: seq, ttl: ttl, id: id)
        guard e.box.utf8.count <= Self.maxBox else { throw RelayError.http(413) }
        state.outSeq = seq
        state.outbox.append(e)
        if let group { groups[e.id] = group }
        save()
        await flush()
        return id
    }

    /// Takes back what the relay has not confirmed yet. Some of it may be there all the same.
    public func withdraw(_ group: String) {
        let ids = Set(groups.filter { $0.value == group }.keys)
        guard !ids.isEmpty else { return }
        state.outbox.removeAll { ids.contains($0.id) }
        ids.forEach { groups[$0] = nil }
        save()
    }

    /// True once the relay has stored everything that was sent, false when that takes longer.
    public func waitUntilSent(timeoutSeconds: Double) async -> Bool {
        let end = ContinuousClock.now + .seconds(timeoutSeconds)
        while !state.outbox.isEmpty {
            guard ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(20))) != nil else { return false }
        }
        return true
    }

    /// The only place that sends envelopes, strictly in order.
    private func flush() async {
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }
        while isConnected, pause == nil, inFlight.count < window, let ws = socket, let e = state.outbox.first(where: { !inFlight.contains($0.id) }) {
            inFlight.append(e.id)
            await transmit(e, on: ws)
        }
    }

    /// The relay had no room for these, but took one behind them. The other device refuses what comes with a lower number, so they get new ones.
    private func renumber(_ refused: [Envelope]) {
        for e in refused {
            let seq = max(state.outSeq + 1, .now)
            guard let new = try? channel.renumber(e, seq: seq) else { continue }
            state.outSeq = seq
            state.outbox.append(new)
            groups[new.id] = groups[e.id]
        }
    }

    private func refused(_ id: String?, _ code: String?) async {
        guard let id else { return }
        guard state.outbox.contains(where: { $0.id == id }) else {
            // Withdrawn meanwhile.
            inFlight.removeAll { $0 == id }
            return await flush()
        }
        switch code {
        case "too_large", "bad_request", "wrong_role":
            // It will never be accepted, and would be sent again on every connect.
            log("the relay refused an envelope: \(code ?? "")")
            state.outbox.removeAll { $0.id == id }
            save()
            inFlight.removeAll { $0 == id }
            yield.yield(.refused(id: id, reason: code ?? ""))
            await flush()
        default:
            // The relay is full; the same envelope goes out again.
            isCrowded = true
            inFlight.removeAll { $0 == id }
            guard pause == nil else { return }
            pause = Task {
                guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
                pause = nil
                await flush()
            }
        }
    }

    private func transmit(_ e: Envelope, on ws: URLSessionWebSocketTask) async {
        struct Frame: Encodable { let t = "send"; let env: Envelope }
        guard let d = try? EraJSON.encode(Frame(env: e)) else { return }
        try? await ws.send(.string(String(decoding: d, as: UTF8.self)))
    }

    private func save() {
        do {
            try Self.write(state, to: stateURL)
            isSaveFailing = false
        } catch {
            if !isSaveFailing { log("relay state could not be saved: \(error)") }
            isSaveFailing = true
        }
    }

    private static func write(_ state: State, to url: URL) throws {
        let d = try EraJSON.encode(state)
        #if os(iOS)
        try d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try SafeFile.write(d, to: url)
        #endif
    }

    // MARK: Files

    /// Encrypts and uploads. Returns the blob id.
    public func upload(_ data: Data) async throws -> String {
        let id = UUID().uuidString.lowercased()
        var r = try request("blobs/\(id)", method: "PUT")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, resp) = try await session.upload(for: r, from: channel.sealBlob(data, id: id))
        try Self.check(resp)
        return id
    }

    public func download(_ id: String) async throws -> Data {
        let (d, resp) = try await session.data(for: request("blobs/\(id)", method: "GET"))
        try Self.check(resp)
        return try channel.openBlob(d, id: id)
    }

    public func deleteBlob(_ id: String) async throws {
        let (_, resp) = try await session.data(for: request("blobs/\(id)", method: "DELETE"))
        try Self.check(resp)
    }

    private func request(_ path: String, method: String) throws -> URLRequest {
        guard let u = URL(string: "\(config.relay)/v1/rooms/\(config.room)/\(path)") else { throw RelayError.badURL }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        return r
    }

    private static func check(_ r: URLResponse) throws {
        guard let h = r as? HTTPURLResponse else { throw RelayError.badResponse }
        guard (200..<300).contains(h.statusCode) else { throw RelayError.http(h.statusCode) }
    }

    // MARK: Pairing

    public struct NewRoom: Codable, Sendable { public var room: String; public var macToken: String; public var code: String }

    /// Mac: creates a room. `secret` is the relay owner's secret.
    public static func createRoom(relay: String, secret: String) async throws -> NewRoom {
        try await post("\(relay)/v1/rooms", bearer: secret, body: [String: String]())
    }

    /// Mac: a fresh one-time code for an existing room. Claiming it replaces the paired phone.
    public static func newCode(relay: String, room: String, macToken: String) async throws -> String {
        struct R: Decodable { let code: String }
        return (try await post("\(relay)/v1/rooms/\(room)/code", bearer: macToken, body: [String: String]()) as R).code
    }

    /// Mac: removes a room with everything in it. Both tokens stop working.
    public static func deleteRoom(_ c: RelayConfig) async throws {
        guard let u = URL(string: "\(c.relay)/v1/rooms/\(c.room)") else { throw RelayError.badURL }
        var r = URLRequest(url: u)
        r.httpMethod = "DELETE"
        r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
        let (_, resp) = try await URLSession.shared.data(for: r)
        try check(resp)
    }

    /// Phone: exchanges the scanned code for a token.
    public static func claim(_ p: PairingCode) async throws -> RelayConfig {
        struct R: Decodable { let phoneToken: String }
        let r: R = try await post("\(p.relay)/v1/rooms/\(p.room)/claim", bearer: nil, body: ["code": p.code])
        return RelayConfig(relay: p.relay, room: p.room, token: r.phoneToken, rootKey: p.key)
    }

    private static func post<B: Encodable, R: Decodable>(_ url: String, bearer: String?, body: B) async throws -> R {
        guard let u = URL(string: url) else { throw RelayError.badURL }
        var r = URLRequest(url: u)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearer { r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        r.httpBody = try EraJSON.encode(body)
        let (d, resp) = try await URLSession.shared.data(for: r)
        try check(resp)
        return try EraJSON.decode(R.self, from: d)
    }
}

/// Resumes a continuation exactly once from whichever callback comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var c: CheckedContinuation<Bool, Never>?
    init(_ c: CheckedContinuation<Bool, Never>) { self.c = c }
    func resume(_ v: Bool) {
        lock.lock(); let k = c; c = nil; lock.unlock()
        k?.resume(returning: v)
    }
}
