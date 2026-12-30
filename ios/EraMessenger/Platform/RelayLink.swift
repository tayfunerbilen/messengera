import EraCore
import Foundation
import Observation

/// The connection as the app sees it: a few observable facts and a stream of messages.
@MainActor @Observable
final class RelayLink {
    enum Status: Equatable { case offline, connecting, connected, refused }
    enum Sent: Equatable { case queued, tooLong, failed }

    private(set) var status: Status = .offline
    private(set) var isMacOnline = false
    var isMacReachable: Bool { status == .connected && isMacOnline }
    @ObservationIgnored var onMessage: (Message) -> Void = { _ in }
    @ObservationIgnored var onConnected: () -> Void = {}
    @ObservationIgnored var onMacReachable: () -> Void = {}
    @ObservationIgnored private var client: RelayClient?
    @ObservationIgnored private var reader: Task<Void, Never>?
    /// Sending from one task keeps the order of messages.
    @ObservationIgnored private var lastSend: Task<Sent, Never>?

    init() {}
    /// For demo screens.
    init(status: Status, isMacOnline: Bool) { self.status = status; self.isMacOnline = isMacOnline }

    func configure(_ config: RelayConfig, folder: URL) throws {
        let c = try RelayClient(config: config, role: .phone, stateURL: Self.stateURL(config.room, folder)) { Log.app.notice("\($0, privacy: .public)") }
        client = c
        reader?.cancel()
        reader = Task { [weak self] in
            for await e in c.events { self?.handle(e) }
        }
    }

    func start() async {
        guard let client else { return }
        if status == .offline { status = .connecting }
        await client.start()
    }

    func stop() async {
        await client?.stop()
        if status != .refused { status = .offline }
        isMacOnline = false
    }

    /// False when the pairing in the keychain is left over from an earlier installation of the app: iOS keeps the keychain, but not the files.
    static func hasState(room: String, folder: URL) -> Bool { FileManager.default.fileExists(atPath: stateURL(room, folder).path) }

    func forget(room: String, folder: URL) async {
        await client?.stop()
        reader?.cancel()
        client = nil
        status = .offline
        isMacOnline = false
        try? FileManager.default.removeItem(at: Self.stateURL(room, folder))
    }

    /// Queued on disk until the relay has it.
    @discardableResult
    func send(_ message: Message, ttl: TimeInterval = 7 * 86_400) -> Task<Sent, Never> {
        let before = lastSend
        let t = Task { [client] in
            _ = await before?.value
            guard let client else { return Sent.failed }
            do { try await client.send(message, ttl: ttl) }
            catch RelayError.http(413) { return .tooLong }
            catch { return .failed }
            return .queued
        }
        lastSend = t
        return t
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

    private func handle(_ e: RelayEvent) {
        switch e {
        case .connected: status = .connected; onConnected()
        case .disconnected: if status == .connected { status = .connecting }; isMacOnline = false
        case .peer(let online):
            isMacOnline = online
            if online { onMacReachable() }
        case .message(let m): onMessage(m)
        case .unauthorized: status = .refused
        }
    }

    private static func stateURL(_ room: String, _ folder: URL) -> URL { folder.appending(path: "relay-\(room).json") }
}
