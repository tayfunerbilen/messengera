import EraCore
import EraSim
import EraVoice
import Foundation

/// One show, inside its own process: takes the newest picture whenever the line has room, and sends it.
actor LiveStreamer {
    /// The feeds call back on it too.
    private let queue = DispatchSerialQueue(label: "live", qos: .userInteractive)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// A still picture goes out again in such steps, so that the phone knows that it is not the line that stands still.
    private static let step: UInt64 = 1_000
    /// Before that it gets sharp, in small steps right after the last change: so voice finds its way between them.
    private static let quickStep: UInt64 = 100, quickSteps = 10
    /// A key frame that is not confirmed is still under way. Another one goes out only after so long, in case the relay has left it out.
    private static let keyPatience: UInt64 = 10_000
    /// Whoever asks for a key frame again and again gets no more than two a second.
    private static let keyGap: UInt64 = 500

    /// The second is whether it can be moved, for `ready`.
    private let tell: @Sendable (LiveNews, Bool) -> Void
    /// Its address, for a page of the relay is never shown.
    private let relay: String
    private let socket: LiveSocket
    private let encoder = LiveEncoder()
    private let alarm: any DispatchSourceTimer
    private var feed: (any LiveFeed)?
    private var pacer = LivePacer()
    private var isOver = false
    private var hasPeer = false
    private var isEncoding = false
    /// The feed has shown something since the last picture that was taken.
    private var isDirty = true
    private var needsKey = true
    /// How often the picture has gone out again since it changed.
    private var repeats = 0
    private var failures = 0
    /// When the last picture was due, and when it was taken.
    private var slot: UInt64 = 0, takenAt: UInt64 = 0, triedAt: UInt64 = 0
    private var last: UInt64 = 0, seen: UInt64 = 0
    private var key: (number: UInt64, at: UInt64) = (0, 0)
    /// The phone has not confirmed anything for long. One key frame at a time asks whether it is back.
    private var isAsking = false

    init(address: LiveSocket.Address, tell: @escaping @Sendable (LiveNews, Bool) -> Void) throws {
        self.tell = tell
        relay = address.relay
        socket = try LiveSocket(address, role: .mac)
        alarm = DispatchSource.makeTimerSource(queue: queue)
    }

    private static var now: UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    /// Of what is shown. Nil before it is ready, after its end, and when it can only be looked at.
    var hands: (any Hands)? { isOver ? nil : feed?.hands }

    /// Runs until the show is over.
    func run(_ target: LiveTarget) async {
        alarm.setEventHandler { [weak self] in Task { await self?.pump() } }
        alarm.resume()
        let changed: @Sendable () -> Void = { [weak self] in Task { await self?.changed() } }
        do {
            switch target {
            case .test: feed = TestFeed(queue: queue, changed: changed)
            case .browser(let url, _): feed = try BrowserFeed(url: url, relay: relay, queue: queue, changed: changed)
            case .simulator(let udid, _, let app):
                let folder = await SimulatorFeed.developerFolder(), f = try SimulatorFeed(udid: udid, developerFolder: folder, queue: queue, changed: changed)
                feed = f
                f.hands = await SimulatorHands.connect(udid: udid, app: app, developerFolder: folder, eyes: f.eyes)
            }
        } catch {
            return fail((error as? EraSimError)?.code == .notRunning ? .notRunning : .noPicture, error.localizedDescription)
        }
        // A simulator that is just starting has no picture yet.
        for _ in 0..<50 where feed?.picture() == nil && !isOver { try? await Task.sleep(for: .milliseconds(100)) }
        guard !isOver else { return }
        guard let first = feed?.picture() else { return fail(.noPicture, "the screen stays empty") }
        tell(.ready, hands != nil)
        await socket.start()
        encoder.warmUp(first)
        let watch = Task { while !isOver { try await Task.sleep(for: .seconds(1)); check() } }
        defer { watch.cancel() }
        for await e in socket.events {
            switch e {
            case .peer(let isThere):
                hasPeer = isThere
                if isThere { begin() }
            case .packet(.seen(let number, let isBroken), _): confirm(number, isBroken: isBroken)
            case .packet: continue
            case .lost: hasPeer = false
            case .refused(let status): fail(status == 404 ? .oldRelay : .broken, "the relay refuses: \(status)")
            }
        }
    }

    func stop() async {
        guard !isOver else { return }
        isOver = true
        alarm.cancel()
        await (feed?.hands as? SimulatorHands)?.letGo()
        feed?.stop()
        encoder.close()
        await socket.stop()
    }

    private func fail(_ problem: LiveProblem, _ reason: String) {
        guard !isOver else { return }
        Terminal.error("live: \(reason)")
        tell(.failed(problem), false)
        Task { await stop() }
    }

    private func check() { if let feed, !feed.isRunning { fail(.notRunning, "the simulator was switched off") } }

    private func changed() { isDirty = true; pump() }

    /// The phone has come, or come back. What was on its way to it is lost.
    private func begin() {
        pacer.reset()
        seen = last
        isAsking = false
        needsKey = true
        pump()
    }

    private func confirm(_ number: UInt64, isBroken: Bool) {
        let now = Self.now
        seen = max(seen, number)
        if number >= key.number { isAsking = false }
        pacer.seen(number, now: now)
        // Said before the key frame that is on its way to it: that one is the answer.
        if isBroken, number >= key.number || now - key.at > 1_000 { needsKey = true }
        pump()
    }

    /// Takes a picture if one is wanted now and the line has room. Otherwise nothing is taken, and the next look is when that can change.
    private func pump() {
        guard hasPeer, !isEncoding, !isOver, let feed else { return }
        let now = Self.now, gap = UInt64(1000 / pacer.fps)
        if pacer.isSilent(now: now) {
            pacer.slow(now: now)
            guard key.number <= seen || now - key.at > Self.keyPatience else { return wake(now + 1_000) }
            pacer.reset(); seen = last; isAsking = true; needsKey = true
        }
        let isNew = needsKey || isDirty
        let due = needsKey ? max(slot + gap, key.at + Self.keyGap) : isDirty ? slot + gap : takenAt + (repeats < Self.quickSteps ? Self.quickStep : Self.step)
        guard now >= due || takenAt == 0 else { return wake(due) }
        let hasRoom = isNew ? pacer.maySend(now: now) : pacer.maySharpen
        if isNew, now >= triedAt + gap { triedAt = now; pacer.tried(isHeld: !hasRoom, now: now) }
        guard hasRoom, !(isAsking && seen < last) else { return wake(now + (isNew ? gap : 1_000)) }
        guard let picture = feed.picture() else { return wake(now + 500) }
        // In step, so that a late timer does not cost frames.
        slot = now - slot < 2 * gap ? slot + gap : now
        takenAt = now
        isEncoding = true; isDirty = false
        let isKey = needsKey, at = UInt64(Millis.now)
        needsKey = false
        encoder.encode(picture, isKey: isKey, bitrate: pacer.bitrate, fps: pacer.fps, at: now) { r in Task { await self.encoded(r, at: at, wasKey: isKey, wasNew: isNew) } }
    }

    private func encoded(_ r: LiveEncoder.Result, at: UInt64, wasKey: Bool, wasNew: Bool) async {
        defer { isEncoding = false; pump() }
        switch r {
        case .frame(let f):
            failures = 0
            guard let number = await socket.send(.video(f.units, sets: f.sets, at: at)) else {
                // The next ones would refer to it.
                needsKey = true
                return
            }
            last = number
            repeats = wasNew ? 0 : repeats + 1
            if !f.sets.isEmpty { key = (number, Self.now) }
            pacer.sent(number, bytes: f.units.count, now: Self.now)
            // The answer was faster than this.
            if seen >= number { pacer.seen(number, now: Self.now) }
        case .dropped:
            if wasNew { isDirty = true }
            if wasKey { needsKey = true }
        case .failed(let status):
            failures += 1
            isDirty = true; needsKey = true
            if failures >= 5 { fail(.broken, "the pictures cannot be encoded: \(status)") }
        }
    }

    private func wake(_ at: UInt64) { alarm.schedule(deadline: DispatchTime(uptimeNanoseconds: at * 1_000_000), leeway: .milliseconds(1)) }
}
