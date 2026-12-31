import EraCore
import Foundation

/// Keeps Whisper loaded while there are calls: 0.2 s per recording instead of 1.2 s, most of which `whisper-cli` spends on loading the model.
/// Listens on 127.0.0.1 only. Whoever asks falls back to `whisper-cli` when it gives no answer.
public actor WhisperServer {
    enum Failure: Error { case notReady, refused }

    private struct Running {
        let id = UUID()
        let process: Process
        /// The server lives as long as this is open, so none is left behind when the service dies.
        let leash: Pipe
        let port: Int
        let loading: Task<Bool, Never>
        var isReady = false
        /// Somebody has waited for it in vain. The others go straight to `whisper-cli` until it is ready.
        var isLate = false
    }
    private var running: Running?
    private var place: (program: String, model: String)?
    private var restTimer: Task<Void, Never>?
    private var restarts = 0
    private let restAfter: TimeInterval
    private let session: URLSession

    public init(restAfter: TimeInterval = 300) {
        self.restAfter = restAfter
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c)
    }

    /// Loads the model unless that has been done, and puts off the rest. `whisperPath`: `whisper-cli`; the server comes from the same place.
    public func prepare(whisperPath: String, modelPath: String) {
        let program = URL(fileURLWithPath: whisperPath).deletingLastPathComponent().appendingPathComponent("whisper-server").path
        guard FileManager.default.isExecutableFile(atPath: program) else { return }
        if let place, place != (program, modelPath) { stop() }
        place = (program, modelPath)
        restarts = 0
        stayAwake()
        if running == nil { start() }
    }

    public func stop() {
        restTimer?.cancel(); restTimer = nil
        place = nil
        letGo()
    }

    /// What Whisper makes of a recording. Throws at once when the server is not there.
    func text(of wav: URL, prompt: String, timeout: TimeInterval) async throws -> String {
        guard place != nil else { throw Failure.notReady }
        stayAwake()
        if running == nil { start() }
        guard let r = running else { throw Failure.notReady }
        // Loading takes about a second. When it takes much longer, `whisper-cli` may be the faster one.
        for _ in 0..<150 where !isReady(r.id) && running?.isLate == false { try await Task.sleep(for: .milliseconds(20)) }
        guard isReady(r.id) else {
            if running?.id == r.id { running?.isLate = true }
            throw Failure.notReady
        }
        let boundary = "era-\(UUID().uuidString)"
        var q = URLRequest(url: URL(string: "http://127.0.0.1:\(r.port)/inference")!, timeoutInterval: timeout)
        q.httpMethod = "POST"
        q.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        // The server closes idle connections, and a request on one of those would be lost.
        q.setValue("close", forHTTPHeaderField: "Connection")
        var body = Data()
        // The language of the phone may change while the server runs.
        for (name, value) in ["language": Language.current.rawValue, "prompt": prompt, "temperature": "0.0", "response_format": "text", "no_timestamps": "true"] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(try Data(contentsOf: wav))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        do {
            let (d, response) = try await session.upload(for: q, from: body)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.refused }
            return String(decoding: d, as: UTF8.self)
        } catch {
            // Hanging or gone: the next recording finds a new one.
            if !Task.isCancelled, running?.id == r.id { letGo(); start() }
            throw error
        }
    }

    private func isReady(_ id: UUID) -> Bool { running.map { $0.id == id && $0.isReady } ?? false }

    /// For tests.
    var processId: Int32? { running?.process.processIdentifier }
    var port: Int? { running?.port }

    private func stayAwake() {
        restTimer?.cancel()
        restTimer = Task { [restAfter] in
            guard (try? await Task.sleep(for: .seconds(restAfter))) != nil else { return }
            self.stop()
        }
    }

    private func letGo() {
        guard let r = running else { return }
        running = nil
        r.loading.cancel()
        try? r.leash.fileHandleForWriting.close()
    }

    private func start() {
        // A model that cannot be loaded would be tried forever.
        guard let place, restarts < 5, let port = Self.freePort() else { return }
        restarts += 1
        let p = Process(), leash = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The shell ends the server when our end of the pipe closes, also when we were killed.
        p.arguments = ["-c", "exec 3<&0; \"$@\" </dev/null 3<&- & p=$!; (cat <&3; kill -9 $p) >/dev/null 2>&1 & wait $p", "sh",
                       place.program, "-m", place.model, "-l", Language.current.rawValue, "-nt", "-t", "8", "-bs", "5", "-bo", "5", "--host", "127.0.0.1", "--port", "\(port)"]
        p.standardInput = leash
        // It prints what it understood.
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = .userInteractive
        let session = session
        let loading = Task { () -> Bool in
            let q = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!, timeoutInterval: 2)
            // With the memory full the model can take half a minute.
            for _ in 0..<2400 {
                if Task.isCancelled { return false }
                if (try? await session.data(for: q)) != nil { return true }
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return false }
            }
            return false
        }
        let r = Running(process: p, leash: leash, port: port, loading: loading)
        p.terminationHandler = { [weak self] _ in Task { await self?.ended(r.id) } }
        do { try p.run() } catch { loading.cancel(); return }
        running = r
        // The first recording is slower than the others.
        Task { if await loading.value { await self.rehearse(r.id) } else { self.giveUp(r.id) } }
    }

    private func rehearse(_ id: UUID) async {
        guard running?.id == id else { return }
        running?.isReady = true
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("era-warm-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        guard (try? Wave.write([Int16](repeating: 0, count: 16_000), to: wav)) != nil else { return }
        _ = try? await text(of: wav, prompt: "", timeout: 20)
    }

    /// It will not get ready any more; the next use starts another one.
    private func giveUp(_ id: UUID) { if running?.id == id { letGo() } }

    private func ended(_ id: UUID) {
        guard running?.id == id else { return }
        letGo()
        start()
    }

    private static func freePort() -> Int? {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        defer { close(s) }
        var a = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, size) == 0 && getsockname(s, $0, &size) == 0 }
        } ? Int(UInt16(bigEndian: a.sin_port)) : nil
    }
}
