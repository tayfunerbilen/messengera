import EraCore
import Foundation

struct SocketCommand: Codable, Sendable { var cmd: String; var args: JSONValue? }

struct SocketReply: Sendable {
    var body: JSONValue
    /// Told whether the answer reached the socket of a client that was still there.
    var finished: (@Sendable (Bool) async -> Void)?
    init(_ body: JSONValue = .object([:]), finished: (@Sendable (Bool) async -> Void)? = nil) { self.body = body; self.finished = finished }
}

private func socketAddress(_ path: String) throws -> sockaddr_un {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8), room = MemoryLayout.size(ofValue: a.sun_path)
    guard bytes.count < room else { throw EraFailure(tx("The path of ERA_HOME is too long: \(path)", tr: "ERA_HOME yolu çok uzun: \(path)")) }
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
    a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return a
}

private func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
    var a = try socketAddress(path)
    return withUnsafePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        var sent = 0
        while sent < raw.count {
            let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
            if n > 0 { sent += n } else if n < 0, errno == EINTR { continue } else { return false }
        }
        return true
    }
}

private func isSameUser(_ fd: Int32) -> Bool {
    var uid = uid_t.max, gid = gid_t.max
    return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
}

/// One JSON object per line in both directions, only for processes of the same user.
final class SocketServer: @unchecked Sendable {
    typealias Handler = @Sendable (SocketCommand) async throws -> SocketReply
    private let path: String
    private let handler: Handler
    private let queue = DispatchQueue(label: "era.socket")
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var connections: [ObjectIdentifier: Connection] = [:]

    init(path: String, handler: @escaping Handler) { self.path = path; self.handler = handler }

    /// The caller holds the service lock, so an existing socket file is a leftover.
    func start() throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw EraFailure(tx("The socket couldn't be opened.", tr: "Soket açılamadı.")) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        unlink(path)
        let bound = try withAddress(path) { bind(fd, $0, $1) }
        // Nobody can connect before `listen`.
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else { throw EraFailure(tx("The socket couldn't be opened: \(path)", tr: "Soket açılamadı: \(path)")) }
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in self?.accept() }
        s.setCancelHandler { [fd] in close(fd) }
        s.resume()
        source = s
    }

    func stop() {
        queue.sync {
            source?.cancel(); source = nil
            unlink(path)
            connections.values.forEach { $0.close() }
            connections = [:]
        }
    }

    private func accept() {
        let c = Darwin.accept(fd, nil, nil)
        guard c >= 0 else { return }
        guard isSameUser(c) else { close(c); return }
        _ = fcntl(c, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1, limit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let k = Connection(fd: c, handler: handler)
        connections[ObjectIdentifier(k)] = k
        k.start { [weak self] k in
            guard let self else { return }
            queue.async { self.connections[ObjectIdentifier(k)] = nil }
        }
    }

    /// Runs the commands of one client one after the other. When the client goes away, the running one is cancelled.
    private final class Connection: @unchecked Sendable {
        private let fd: Int32
        private let handler: Handler
        private let queue = DispatchQueue(label: "era.socket.client")
        private var source: DispatchSourceRead?
        private var buffer = Data()
        private var lines: [Data] = []
        private var running: Task<Void, Never>?
        private var isOpen = true
        private var onClose: (@Sendable (Connection) -> Void)?
        private static let maxLine = 32 << 20

        init(fd: Int32, handler: @escaping Handler) { self.fd = fd; self.handler = handler }

        func start(onClose: @escaping @Sendable (Connection) -> Void) {
            queue.async { [self] in
                self.onClose = onClose
                let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                s.setEventHandler { [weak self] in self?.read() }
                s.setCancelHandler { [fd] in Darwin.close(fd) }
                source = s
                s.resume()
            }
        }

        func close() { queue.async { self.end() } }

        private func end() {
            guard isOpen else { return }
            isOpen = false
            running?.cancel()
            source?.cancel(); source = nil
            onClose?(self); onClose = nil
        }

        private func read() {
            guard isOpen else { return }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR || errno == EAGAIN { return }
            guard n > 0, buffer.count + n <= Self.maxLine else { return end() }
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: 10) {
                lines.append(Data(buffer[buffer.startIndex..<nl]))
                buffer = Data(buffer[(nl + 1)...])
            }
            next()
        }

        private func next() {
            guard isOpen, running == nil, !lines.isEmpty else { return }
            let line = lines.removeFirst()
            running = Task { [self] in
                var reply = SocketReply(), out: JSONValue
                do {
                    guard let c = try? EraJSON.decode(SocketCommand.self, from: line) else { throw EraFailure(tx("The command wasn't understood.", tr: "Komut anlaşılamadı.")) }
                    reply = try await handler(c)
                    out = .object(["ok": .bool(true), "result": reply.body])
                } catch let e as EraFailure {
                    out = .object(["ok": .bool(false), "error": .string(e.message)])
                } catch let e as DecodingError {
                    out = .object(["ok": .bool(false), "error": .string(Self.explain(e))])
                } catch {
                    out = .object(["ok": .bool(false), "error": .string(tx("Unexpected error: \(error.localizedDescription)", tr: "Beklenmeyen hata: \(error.localizedDescription)"))])
                }
                let finished = reply.finished
                let data = ((try? EraJSON.encode(out)) ?? Data("{\"ok\":false}".utf8)) + [10]
                queue.async { [self] in
                    let sent = isOpen && writeAll(fd, data)
                    if let finished { Task { await finished(sent) } }
                    running = nil
                    if sent { next() } else { end() }
                }
            }
        }

        private static func explain(_ e: DecodingError) -> String {
            switch e {
            case .keyNotFound(let k, _): tx("Missing field: \(k.stringValue)", tr: "Eksik alan: \(k.stringValue)")
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
                tx("Invalid field: ", tr: "Geçersiz alan: ") + c.codingPath.map(\.stringValue).joined(separator: ".")
            @unknown default: tx("Invalid request.", tr: "Geçersiz istek.")
            }
        }
    }
}

/// The CLI's side: one command per connection.
struct SocketClient: Sendable {
    enum Failure: Error { case notRunning, disconnected, refused(String) }
    let path: String

    func call(_ cmd: String, _ args: JSONValue = .object([:])) throws -> JSONValue {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.notRunning }
        defer { close(fd) }
        guard try withAddress(path, { connect(fd, $0, $1) }) == 0, isSameUser(fd) else { throw Failure.notRunning }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard writeAll(fd, try EraJSON.encode(SocketCommand(cmd: cmd, args: args)) + [10]) else { throw Failure.disconnected }
        var data = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
        while data.last != 10 {
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw Failure.disconnected }
            data.append(contentsOf: chunk[0..<n])
        }
        let reply = try EraJSON.decode(JSONValue.self, from: data)
        guard reply["ok"] == .bool(true) else { throw Failure.refused(reply["error"]?.string ?? tx("Unknown error", tr: "Bilinmeyen hata")) }
        return reply["result"] ?? .object([:])
    }

    var isRunning: Bool { (try? call("ping")) != nil }

    /// For long waits: a restart of the service in the middle is bridged for a few seconds.
    func patientCall(_ cmd: String, _ args: JSONValue) throws -> JSONValue {
        var lostAt: Date?
        while true {
            do { return try call(cmd, args) }
            catch Failure.disconnected where lostAt == nil || Date().timeIntervalSince(lostAt!) < 15 { lostAt = lostAt ?? Date() }
            catch Failure.notRunning where lostAt != nil && Date().timeIntervalSince(lostAt!) < 15 {}
            usleep(500_000)
        }
    }
}
