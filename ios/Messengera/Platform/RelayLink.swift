import EraCore
import Foundation
import Network
import Observation

/// The connection as the app sees it: a few observable facts and a stream of messages.
@MainActor @Observable
final class RelayLink {
    enum Status: Equatable { case offline, connecting, connected, refused }
    enum Sent: Equatable { case queued, tooLong, failed }

    private(set) var status: Status = .offline
    private(set) var isMacOnline = false
    /// False: the phone itself has no way out.
    private(set) var hasNetwork = true
    /// The Mac has told how everything stands since it can be reached. Before that nothing is known to be still true.
    private(set) var isUpToDate = false
    var isMacReachable: Bool { status == .connected && isMacOnline }
    @ObservationIgnored var onMessage: (Message) -> Void = { _ in }
    /// The relay has the envelope with this id.
    @ObservationIgnored var onStored: (String) -> Void = { _ in }
    /// This one will never arrive, and why.
    @ObservationIgnored var onRefused: (String, String) -> Void = { _, _ in }
    /// One of the facts above is another one now.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onConnected: () -> Void = {}
    @ObservationIgnored var onMacReachable: () -> Void = {}
    @ObservationIgnored private var client: RelayClient?
    @ObservationIgnored private var config: RelayConfig?
    @ObservationIgnored private var reader: Task<Void, Never>?
    /// Sending from one task keeps the order of messages.
    @ObservationIgnored private var lastSend: Task<Sent, Never>?
    @ObservationIgnored private var network: NWPathMonitor?
    /// Asks again for what the Mac has not told.
    @ObservationIgnored private var asking: Task<Void, Never>?
    /// The hello of this connection, until the relay has it. A snapshot before that lay at the relay and may be old.
    @ObservationIgnored private var greeting: String?
    @ObservationIgnored private var isRunning = false
    static let patience = 10.0
    /// The Mac has left while the phone was connected.
    @ObservationIgnored private var wasGone = false

    init() {}
    /// For demo screens.
    init(status: Status, isMacOnline: Bool, hasNetwork: Bool = true) {
        self.status = status; self.isMacOnline = isMacOnline; self.hasNetwork = hasNetwork
        isUpToDate = isMacOnline
    }

    func configure(_ config: RelayConfig, folder: URL) throws {
        let c = try RelayClient(config: config, role: .phone, stateURL: Self.stateURL(config.room, folder)) { Log.app.notice("\($0, privacy: .public)") }
        client = c
        self.config = config
        reader?.cancel()
        reader = Task { [weak self] in
            for await e in c.events { self?.handle(e) }
        }
    }

    func start() async {
        guard let client else { return }
        isRunning = true
        watchNetwork()
        if status == .offline { status = .connecting }
        onChange()
        await client.start()
    }

    func stop() async {
        isRunning = false
        await client?.stop()
        if status != .refused { status = .offline }
        lostMac()
        onChange()
    }

    private func watchNetwork() {
        guard network == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let isThere = path.status != .unsatisfied
            Task { @MainActor in self?.networkChanged(isThere) }
        }
        monitor.start(queue: .main)
        network = monitor
    }

    func networkChanged(_ isThere: Bool) {
        guard isThere != hasNetwork else { return }
        hasNetwork = isThere
        onChange()
        guard isThere, isRunning, let client else { return }
        // The old connection may look alive for another half a minute, and the next try may be as far away.
        Task {
            await client.stop()
            if isRunning { await client.start() }
        }
    }

    private func lostMac() {
        isMacOnline = false
        isUpToDate = false
        asking?.cancel()
    }

    /// False when the pairing in the keychain is left over from an earlier installation of the app: iOS keeps the keychain, but not the files.
    static func hasState(room: String, folder: URL) -> Bool { FileManager.default.fileExists(atPath: stateURL(room, folder).path) }

    func forget(room: String, folder: URL) async {
        await client?.stop()
        reader?.cancel()
        client = nil
        config = nil
        isRunning = false
        network?.cancel()
        network = nil
        status = .offline
        hasNetwork = true
        lostMac()
        onChange()
        try? FileManager.default.removeItem(at: Self.stateURL(room, folder))
    }

    /// Queued on disk until the relay has it. `id` is the one that `onStored` and `onRefused` name; the relay takes each only once.
    @discardableResult
    func send(_ message: Message, ttl: TimeInterval = 7 * 86_400, id: String = UUID().uuidString.lowercased(), group: String? = nil) -> Task<Sent, Never> {
        let before = lastSend
        let t = Task { [client] in
            _ = await before?.value
            guard let client else { return Sent.failed }
            do { try await client.send(message, ttl: ttl, id: id, group: group) }
            catch RelayError.http(413) { return .tooLong }
            catch { return .failed }
            return .queued
        }
        lastSend = t
        return t
    }

    /// Says hello; the Mac answers with everything.
    func greet(_ hello: Message) {
        let id = UUID().uuidString.lowercased()
        greeting = id
        send(hello, ttl: 86_400, id: id)
    }

    /// Takes back what was sent with this `group` and has not reached the relay.
    func withdraw(_ group: String) {
        let before = lastSend
        lastSend = Task { [client] in
            _ = await before?.value
            await client?.withdraw(group)
            return .queued
        }
    }

    /// Whether the relay has taken everything within this time.
    @discardableResult
    func waitUntilSent(seconds: Double) async -> Bool {
        _ = await lastSend?.value
        return await client?.waitUntilSent(timeoutSeconds: seconds) ?? false
    }

    func upload(_ data: Data) async throws -> String {
        guard let client else { throw RelayError.offline }
        return try await client.upload(data)
    }
    func download(_ id: String) async throws -> Data {
        guard let client else { throw RelayError.offline }
        return try await client.download(id)
    }

    func handle(_ e: RelayEvent) {
        switch e {
        case .connected:
            status = .connected
            wasGone = false
            greeting = nil
            lostMac()
            // Whether the Mac is there follows at once.
            return onConnected()
        case .disconnected:
            if status == .connected { status = .connecting }
            lostMac()
        case .peer(let online):
            let wasUpToDate = isUpToDate
            if !online { lostMac() }
            isMacOnline = online
            if online {
                onMacReachable()
                if !wasUpToDate { ask(atOnce: wasGone) }
            }
            wasGone = !online
        case .message(let m):
            let isAll = if case .snapshot = m { greeting == nil } else { false }
            if isAll { isUpToDate = true; asking?.cancel() }
            onMessage(m)
            if !isAll { return }
        case .stored(let id):
            if id == greeting { greeting = nil }
            return onStored(id)
        case .refused(let id, let reason): return onRefused(id, reason)
        case .unauthorized: status = .refused
        }
        onChange()
    }

    /// The first time the hello of the phone asks already. A Mac that comes back does not know what this phone has missed.
    private func ask(atOnce: Bool) {
        asking?.cancel()
        asking = Task {
            if !atOnce { try? await Task.sleep(for: .seconds(Self.patience)) }
            while !Task.isCancelled, isMacReachable, !isUpToDate {
                send(.syncRequest, ttl: 30)
                try? await Task.sleep(for: .seconds(Self.patience))
            }
        }
    }

    /// The second connection, for the live pictures of a call.
    func liveLine(_ stream: String) -> (any LiveLine)? {
        guard let config, let address = try? LiveSocket.Address(config, stream: stream) else { return nil }
        return try? LiveSocket(address, role: .phone, usesNear: true)
    }

    private static func stateURL(_ room: String, _ folder: URL) -> URL { folder.appending(path: "relay-\(room).json") }
}

extension RelayLink.Sent {
    var failure: ChatMessage.Failure? { self == .tooLong ? .tooLarge : nil }
}
