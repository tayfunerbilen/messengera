import EraCore
import Foundation

/// The running service: lock, state, socket.
enum Daemon {
    /// Runs until SIGTERM or SIGINT.
    static func run(home: EraHome, dependencies: Dependencies, echo: Bool) async throws {
        try home.prepare()
        let lock = open(home.lock.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw EraFailure(tx("The service is already running.", tr: "Servis zaten çalışıyor.")) }
        defer { close(lock) }
        signal(SIGPIPE, SIG_IGN)

        let log = EraLog(url: home.log, echo: echo)
        let service: Service, server: SocketServer
        do {
            service = try Service(home: home, dependencies: dependencies, log: log)
            await service.start()
            server = SocketServer(path: home.socket.path) { try await service.handle($0) }
            try server.start()
        } catch {
            log.write("service could not start: \(error)")
            throw error
        }

        let (signals, yield) = AsyncStream.makeStream(of: Int32.self)
        let sources = [SIGTERM, SIGINT].map { s in
            signal(s, SIG_IGN)
            let d = DispatchSource.makeSignalSource(signal: s)
            d.setEventHandler { yield.yield(s) }
            d.resume()
            return d
        }
        for await _ in signals { break }
        sources.forEach { $0.cancel() }
        server.stop()
        await service.stop()
        log.write("service stopped")
    }
}
