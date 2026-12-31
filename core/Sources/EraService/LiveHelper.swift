import EraCore
import Foundation

/// The first line that the helper reads. It holds the key of the pictures, so it is never an argument.
private struct LiveOrder: Codable { var target: LiveTarget; var address: LiveSocket.Address }

/// Every line that it writes.
private struct LiveLine: Codable {
    var isReady: Bool?
    var problem: LiveProblem?

    init(_ n: LiveNews) {
        switch n {
        case .ready: isReady = true
        case .failed(let p): problem = p
        }
    }
    var news: LiveNews? { problem.map { .failed($0) } ?? (isReady == true ? .ready : nil) }
}

/// Captures in a process of its own: `era live-helper`.
public struct LiveHelper: LiveStage {
    private let program: URL?
    /// `program`: this one, unless told otherwise.
    public init(program: URL? = nil) { self.program = program }

    public func show(_ target: LiveTarget, to address: LiveSocket.Address) -> any LiveShow {
        LiveProcess(program ?? Bundle.main.executableURL, LiveOrder(target: target, address: address))
    }
}

private final class LiveProcess: LiveShow, @unchecked Sendable {
    /// A simulator service that hangs must not leave the user waiting for ever.
    private static let patience: TimeInterval = 20

    let news: AsyncStream<LiveNews>
    private let yield: AsyncStream<LiveNews>.Continuation
    private let q = DispatchQueue(label: "live.helper")
    private let process = Process()
    private let input = Pipe()
    private var buffer = Data()
    private var isReady = false, isOver = false, hasEnded = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ program: URL?, _ order: LiveOrder) {
        (news, yield) = AsyncStream.makeStream(of: LiveNews.self)
        q.async { self.start(program, order) }
    }

    private func start(_ program: URL?, _ order: LiveOrder) {
        guard !isOver else { hasEnded = true; return }
        let out = Pipe()
        process.executableURL = program
        process.arguments = ["live-helper"]
        process.standardInput = input
        process.standardOutput = out
        process.terminationHandler = { _ in self.q.async { self.ended(out.fileHandleForReading) } }
        // Without it a helper that ends early would take the service with it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            guard program != nil else { throw EraFailure("the program cannot find itself") }
            var line = try EraJSON.encode(order)
            line.append(0x0a)
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: line)
        } catch {
            if !process.isRunning { hasEnded = true }
            return finish(.broken)
        }
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { self.q.async { self.read(d) } }
        }
        q.asyncAfter(deadline: .now() + Self.patience) { if !self.isReady { self.finish(.noPicture) } }
    }

    private func read(_ d: Data) {
        buffer.append(d)
        while let end = buffer.firstIndex(of: 0x0a) {
            let line = Data(buffer[..<end])
            buffer = Data(buffer[(end + 1)...])
            guard !isOver, let n = (try? EraJSON.decode(LiveLine.self, from: line))?.news else { continue }
            if case .failed(let p) = n { return finish(p) }
            isReady = true
            yield.yield(n)
        }
    }

    private func ended(_ out: FileHandle) {
        // Its last words may still be in the pipe.
        if out.readabilityHandler != nil {
            out.readabilityHandler = nil
            if let d = try? out.readToEnd() { read(d) }
        }
        hasEnded = true
        finish(.broken)
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// The first end counts. Nil: it was wanted.
    private func finish(_ problem: LiveProblem?) {
        guard !isOver else { return }
        isOver = true
        if let problem { yield.yield(.failed(problem)) }
        yield.finish()
        try? input.fileHandleForWriting.close()
        guard !hasEnded else { return }
        q.asyncAfter(deadline: .now() + 1) { if !self.hasEnded { self.process.terminate() } }
        q.asyncAfter(deadline: .now() + 2) { if !self.hasEnded { kill(self.process.processIdentifier, SIGKILL) } }
    }

    /// Returns when the process has ended, after 2 s at the latest.
    func stop() async {
        await withCheckedContinuation { c in
            q.async {
                self.finish(nil)
                if self.hasEnded { c.resume() } else { self.waiting.append(c) }
            }
        }
    }
}

/// `era live-helper`: the other side. One order on stdin, one line for every news on stdout. It ends when stdin does.
enum LiveWorker {
    static func run() async -> Int32 {
        let parent = CLI.exitWithParent()
        defer { parent?.cancel() }
        let (ends, end) = AsyncStream.makeStream(of: Void.self)
        let signals = [SIGTERM, SIGINT].map { s in
            signal(s, SIG_IGN)
            let d = DispatchSource.makeSignalSource(signal: s)
            d.setEventHandler { end.yield() }
            d.resume()
            return d
        }
        defer { signals.forEach { $0.cancel() } }
        let (lines, line) = AsyncStream.makeStream(of: String.self)
        Thread.detachNewThread {
            while let l = readLine() { line.yield(l) }
            line.finish(); end.yield()
        }
        guard let first = await lines.first(where: { _ in true }), let order = try? EraJSON.decode(LiveOrder.self, from: Data(first.utf8)),
              let streamer = try? LiveStreamer(address: order.address, tell: { n in
                  if let d = try? EraJSON.encode(LiveLine(n)) { Terminal.out(String(decoding: d, as: UTF8.self)) }
              }) else {
            Terminal.error("live: no order")
            return CLI.Code.error
        }
        let show = Task { await streamer.run(order.target); end.yield() }
        for await _ in ends { break }
        await streamer.stop()
        show.cancel()
        return CLI.Code.ok
    }
}
