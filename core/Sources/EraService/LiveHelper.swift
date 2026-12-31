import EraCore
import EraSim
import EraVoice
import Foundation

/// The first line that the helper reads. It holds the key of the pictures, so it is never an argument.
/// Without an address nobody looks: then it only moves a simulator for a session.
private struct LiveOrder: Codable { var target: LiveTarget; var address: LiveSocket.Address? }

/// Every line after it.
struct HandsRequest: Codable, Sendable {
    enum Wish: Codable, Sendable { case look, act(ScreenAct), photo, step(SimulatorStep), forget }
    /// `forget` names the request that nobody waits for any more.
    var id: Int
    var wish: Wish
}

struct HandsAnswer: Codable, Sendable {
    var id: Int
    var state: ScreenState?
    /// The path of a file that belongs to whoever asked.
    var photo: String?
    var problem: ScreenProblem?
    /// Of a `step`.
    var outcome: SimulatorOutcome?
}

/// Every line that the helper writes: news, or the answer to a request.
private struct LiveLine: Codable {
    var isReady: Bool?
    /// It has hands. Comes with `isReady`.
    var canMove: Bool?
    var problem: LiveProblem?
    var answer: HandsAnswer?

    init(_ n: LiveNews, canMove: Bool = false) {
        switch n {
        case .ready: isReady = true; self.canMove = canMove
        case .failed(let p): problem = p
        }
    }
    init(_ a: HandsAnswer) { answer = a }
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

    /// The same helper for a session's own tool: it encodes and sends nothing.
    func move(_ udid: String) -> any SimulatorLine {
        SimulatorProcess(LiveProcess(program ?? Bundle.main.executableURL, LiveOrder(target: .simulator(udid: udid, name: "", app: nil), address: nil)))
    }
}

private final class SimulatorProcess: SimulatorLine {
    private let process: LiveProcess
    /// Nil: it is ready.
    private let opening: Task<LiveProblem?, Never>

    init(_ p: LiveProcess) {
        process = p
        opening = Task {
            for await n in p.news { if case .failed(let why) = n { return why } else { break } }
            return p.hands == nil ? .broken : nil
        }
    }

    func opened() async -> LiveProblem? { await opening.value }
    var isOver: Bool { process.isEnded }
    func take(_ step: SimulatorStep) async -> HandsAnswer? { await process.ask(.step(step), patience: step.patience) }
    func stop() async { await process.stop() }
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
    /// Requests whose task ended before they were sent.
    private var forgotten: Set<Int> = []
    private var asked: [Int: CheckedContinuation<HandsAnswer?, Never>] = [:]
    private var lastAsked = 0
    private let lock = NSLock()
    private var canMove = false
    var isEnded: Bool { q.sync { isOver } }

    /// From `ready` on, until it is over.
    var hands: (any Hands)? { lock.withLock { canMove } ? ProcessHands(process: self) : nil }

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
            guard let l = try? EraJSON.decode(LiveLine.self, from: line) else { continue }
            if let a = l.answer { answered(a); continue }
            guard !isOver, let n = l.news else { continue }
            if case .failed(let p) = n { return finish(p) }
            isReady = true
            lock.withLock { canMove = l.canMove == true }
            yield.yield(n)
        }
    }

    // MARK: Hands

    /// Nil: no answer came in time, nobody waits for it any more, or there is no helper.
    func ask(_ wish: HandsRequest.Wish, patience: TimeInterval) async -> HandsAnswer? {
        let id = q.sync { lastAsked += 1; return lastAsked }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                q.async {
                    // The end of the task may have been told before this.
                    guard !self.isOver, !self.forgotten.contains(id), self.tell(HandsRequest(id: id, wish: wish)) else { return c.resume(returning: nil) }
                    self.asked[id] = c
                    self.q.asyncAfter(deadline: .now() + patience) { self.forget(id) }
                }
            }
        } onCancel: { q.async { self.forgotten.insert(id); self.forget(id) } }
    }

    private func forget(_ id: Int) {
        guard let c = asked.removeValue(forKey: id) else { return }
        c.resume(returning: nil)
        if !isOver { _ = tell(HandsRequest(id: id, wish: .forget)) }
    }

    private func answered(_ a: HandsAnswer) {
        if let c = asked.removeValue(forKey: a.id) { c.resume(returning: a) }
        // Too late, so nobody else would throw it away.
        else if let photo = a.photo { try? FileManager.default.removeItem(atPath: photo) }
    }

    private func tell(_ r: HandsRequest) -> Bool {
        guard var line = try? EraJSON.encode(r) else { return false }
        line.append(0x0a)
        return (try? input.fileHandleForWriting.write(contentsOf: line)) != nil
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
        lock.withLock { canMove = false }
        asked.values.forEach { $0.resume(returning: nil) }
        asked = [:]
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

/// The hands of the helper, for the service.
private struct ProcessHands: Hands {
    /// Reading an app that has just started takes a moment. Scrolling to the end takes the longest.
    static let lookPatience: TimeInterval = 5, actPatience: TimeInterval = 14, photoPatience: TimeInterval = 3
    let process: LiveProcess

    func look() async -> ScreenState? { await process.ask(.look, patience: Self.lookPatience)?.state }

    func act(_ act: ScreenAct) async throws(ScreenProblem) -> ScreenState {
        guard let a = await process.ask(.act(act), patience: Self.actPatience) else { throw .broken }
        guard let state = a.state else { throw a.problem ?? .broken }
        return state
    }

    func photo() async -> URL? { await process.ask(.photo, patience: Self.photoPatience)?.photo.map { URL(fileURLWithPath: $0) } }
}

/// The other end: gives the requests to the hands. One look or act after another, a photo at any time.
actor HandsDesk {
    private let hands: @Sendable () async -> (any Hands)?
    private let answer: @Sendable (HandsAnswer) -> Void
    private var running: [Int: Task<Void, Never>] = [:]
    private var last: Task<Void, Never>?

    init(hands: @escaping @Sendable () async -> (any Hands)?, answer: @escaping @Sendable (HandsAnswer) -> Void) { self.hands = hands; self.answer = answer }

    func take(_ r: HandsRequest) {
        if case .forget = r.wish { running[r.id]?.cancel(); return }
        var before: Task<Void, Never>?
        if case .photo = r.wish {} else { before = last }
        let t = Task {
            await before?.value
            let a = Task.isCancelled ? HandsAnswer(id: r.id, problem: .broken) : await self.does(r)
            self.answer(a)
            self.running[r.id] = nil
        }
        running[r.id] = t
        if case .photo = r.wish { return }
        last = t
    }

    private func does(_ r: HandsRequest) async -> HandsAnswer {
        guard let hands = await hands() else { return HandsAnswer(id: r.id, problem: .broken) }
        switch r.wish {
        case .look: return HandsAnswer(id: r.id, state: await hands.look())
        case .photo: return HandsAnswer(id: r.id, photo: await hands.photo()?.path)
        case .step(let step):
            guard let simulator = hands as? SimulatorHands else { return HandsAnswer(id: r.id, problem: .notPossible) }
            let (outcome, photo) = await simulator.take(step)
            return HandsAnswer(id: r.id, photo: photo?.path, outcome: outcome)
        case .act(let act):
            do { return HandsAnswer(id: r.id, state: try await hands.act(act)) } catch { return HandsAnswer(id: r.id, problem: error) }
        case .forget: return HandsAnswer(id: r.id)
        }
    }
}

/// What the helper does with its order, until it is stopped or cannot go on.
private protocol LiveWork: Actor {
    var hands: (any Hands)? { get }
    func run(_ target: LiveTarget) async
    func stop() async
}
extension LiveStreamer: LiveWork {}

/// Holds a simulator without showing it to anybody.
private actor SimulatorStand: LiveWork {
    private let queue = DispatchSerialQueue(label: "live.stand", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let tell: @Sendable (LiveNews, Bool) -> Void
    private var feed: SimulatorFeed?
    private var isOver = false

    init(tell: @escaping @Sendable (LiveNews, Bool) -> Void) { self.tell = tell }

    var hands: (any Hands)? { isOver ? nil : feed?.hands }

    func run(_ target: LiveTarget) async {
        guard case .simulator(let udid, _, let app) = target else { return tell(.failed(.broken), false) }
        let folder = await SimulatorFeed.developerFolder()
        do {
            let f = try SimulatorFeed(udid: udid, developerFolder: folder, queue: queue, changed: {})
            feed = f
            f.hands = await SimulatorHands.connect(udid: udid, app: app, developerFolder: folder, eyes: f.eyes)
        } catch {
            Terminal.error("live: \(error.localizedDescription)")
            return tell(.failed((error as? EraSimError)?.code == .notRunning ? .notRunning : .noPicture), false)
        }
        guard !isOver else { return }
        tell(.ready, hands != nil)
        while !isOver, feed?.isRunning == true { try? await Task.sleep(for: .seconds(1)) }
        if !isOver { tell(.failed(.notRunning), false) }
    }

    func stop() async {
        guard !isOver else { return }
        isOver = true
        await (feed?.hands as? SimulatorHands)?.letGo()
        feed?.stop()
    }
}

/// `era live-helper`: the other side. One order on stdin and then one line for every request, one line for every news and every answer on stdout. It ends when stdin does.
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
        var incoming = lines.makeAsyncIterator()
        // Long lines of two threads would get mixed up in the pipe.
        let mouth = NSLock()
        let tell: @Sendable (LiveLine) -> Void = { l in if let d = try? EraJSON.encode(l) { mouth.withLock { Terminal.out(String(decoding: d, as: UTF8.self)) } } }
        let news: @Sendable (LiveNews, Bool) -> Void = { n, canMove in tell(LiveLine(n, canMove: canMove)) }
        guard let first = await incoming.next(), let order = try? EraJSON.decode(LiveOrder.self, from: Data(first.utf8)),
              let worker: any LiveWork = if let a = order.address { try? LiveStreamer(address: a, tell: news) } else { SimulatorStand(tell: news) } else {
            Terminal.error("live: no order")
            return CLI.Code.error
        }
        let desk = HandsDesk(hands: { await worker.hands }, answer: { tell(LiveLine($0)) })
        let requests = Task { while let l = await incoming.next() { if let r = try? EraJSON.decode(HandsRequest.self, from: Data(l.utf8)) { await desk.take(r) } } }
        let show = Task { await worker.run(order.target); end.yield() }
        for await _ in ends { break }
        requests.cancel()
        await worker.stop()
        show.cancel()
        return CLI.Code.ok
    }
}
