import Foundation
import Network
import Testing
@testable import EraCore

struct LiveTests {
    private func pair(_ stream: String = "s") throws -> (LiveCipher, LiveCipher) {
        let key = Data(repeating: 7, count: 32)
        return (try LiveCipher(key: key, stream: stream, role: .mac), try LiveCipher(key: key, stream: stream, role: .phone))
    }

    @Test func framesArriveAsTheyWere() throws {
        var (mac, phone) = try pair()
        let key = LivePacket.video(Data([1, 2, 3]), sets: [Data([9]), Data([8, 8])], at: 1 << 40), delta = LivePacket.video(Data([4]), sets: [], at: 5)
        let a = try mac.seal(key), b = try mac.seal(delta)
        #expect(a.data[0] == 1 && b.data[0] == 0)
        let first = try phone.open(a.data), second = try phone.open(b.data)
        #expect(first.packet == key && second.packet == delta)
        let back = try phone.seal(.seen(1 << 33, isBroken: true))
        let answer = try mac.open(back.data)
        #expect(answer.packet == .seen(1 << 33, isBroken: true))
    }

    @Test func nothingForeignOldOrChangedIsOpened() throws {
        var (mac, phone) = try pair()
        var (_, other) = try pair("another")
        let f = try mac.seal(.seen(1, isBroken: false)).data
        #expect(throws: LiveError.badFrame) { var c = other; _ = try c.open(f) }
        var changed = f
        changed[0] = 1
        #expect(throws: LiveError.badFrame) { var c = phone; _ = try c.open(changed) }
        _ = try phone.open(f)
        #expect(throws: LiveError.old) { var c = phone; _ = try c.open(f) }
        // What it sent itself does not come back as the word of the other one.
        #expect(throws: LiveError.badFrame) { var c = mac; _ = try c.open(f) }
        #expect(throws: LiveError.badFrame) { var c = phone; _ = try c.open(Data([1, 2])) }
    }

    @Test func aPhoneThatOpensTheStreamAnewIsHeard() async throws {
        var (mac, phone) = try pair()
        for n in 1...3 { _ = try mac.open(phone.seal(.seen(UInt64(n), isBroken: false)).data) }
        try await Task.sleep(for: .milliseconds(2))
        var (_, again) = try pair()
        let f = try mac.open(again.seal(.seen(3, isBroken: true)).data)
        #expect(f.packet == .seen(3, isBroken: true))
    }

    @Test func onlyAddressesOfAHomeAreTriedForTheShortWay() throws {
        #expect(["10.0.0.4", "192.168.1.20", "172.16.0.1", "172.31.9.9"].allSatisfy { LiveNear.isPrivate($0) })
        #expect(!["8.8.8.8", "172.32.0.1", "127.0.0.1", "192.168.1", "192.168.1.300", "example.com", "169.254.1.1", ""].contains { LiveNear.isPrivate($0) })
        var (mac, phone) = try pair()
        let offer = LivePacket.near(["10.0.0.4", "192.168.1.20"], port: 50_123)
        #expect(try phone.open(mac.seal(offer).data).packet == offer)
    }

    @Test func aStrangerInTheNetworkHearsNothing() async throws {
        let (callers, caller) = AsyncStream.makeStream(of: NWConnection.self)
        let open = try #require(await LiveNear.listen { caller.yield($0) })
        defer { open.listener.cancel() }
        let c = try #require(await LiveNear.connect(["127.0.0.1"], open.port))
        defer { c.cancel() }
        var all = callers.makeAsyncIterator()
        let other = try #require(await all.next())
        #expect(await LiveNear.opened(other, within: .seconds(2)))
        LiveNear.send(Data([1, 2, 3]), over: c)
        #expect(await LiveNear.next(from: other, atMost: LiveNear.maxAnswer) == Data([1, 2, 3]))
        // Too long for an answer of a phone, so it is none.
        LiveNear.send(Data(count: 5_000), over: c)
        #expect(await LiveNear.next(from: other, atMost: LiveNear.maxAnswer) == nil)
    }

    @Test func picturesWaitInsteadOfQueueingUp() {
        var p = LivePacer()
        p.sent(1, bytes: 100, now: 0); p.seen(1, now: 60)
        #expect(p.trip == 60)
        p.sent(2, bytes: 100, now: 100); p.sent(3, bytes: 100, now: 133)
        #expect(p.maySend(now: 200))
        #expect(!p.maySend(now: 400))
        #expect(!p.isSilent(now: 5_000) && p.isSilent(now: 5_200))
        p.seen(3, now: 5_200)
        // A big one is enough by itself.
        p.sent(4, bytes: 20_000, now: 5_300)
        #expect(!p.maySend(now: 5_301) && !p.maySharpen)
    }

    /// One picture every `gap` ms, each confirmed after `trip` and, unless told otherwise, as large as the bitrate allows. Returns the time afterwards.
    private func run(_ p: inout LivePacer, from start: UInt64, for time: UInt64, gap: UInt64 = 17, bytes: Int? = nil, trip: (UInt64) -> UInt64) -> UInt64 {
        var under: [(number: UInt64, due: UInt64)] = [], next = start
        for t in start...(start + time) {
            while let f = under.first, f.due <= t { under.removeFirst(); p.seen(f.number, now: t) }
            if t >= next { p.sent(t, bytes: bytes ?? p.bitrate / 8_000 * Int(gap), now: t); under.append((t, max(t + trip(t), under.last?.due ?? 0))); next += gap }
        }
        for f in under { p.seen(f.number, now: f.due) }
        return max(start + time, under.last?.due ?? 0) + 1
    }

    @Test func aLineThatCarriesMoreGetsBetterPicturesUpToALimit() {
        var p = LivePacer()
        var t = run(&p, from: 1, for: 30_000) { _ in 60 }
        #expect(p.bitrate == LivePacer.bitrates.upperBound)
        // One stall is no reason to change anything, a queue is.
        t = run(&p, from: t, for: 30_000) { $0 % 3_000 < 50 ? 260 : 60 }
        #expect(p.bitrate == LivePacer.bitrates.upperBound)
        // Nor does a small new picture after a pause, when it comes as fast as anything.
        p.sent(t + 1_000, bytes: 7_000, now: t + 1_000); p.seen(t + 1_000, now: t + 1_065)
        #expect(p.bitrate == LivePacer.bitrates.upperBound)
        t += 2_000
        // The same line, now with next to nothing on it.
        _ = stream(&p, line: 250_000, way: 60, least: 1_500, from: t)
        #expect(p.bitrate < 300_000 && p.fps == 15)
    }

    @Test func aStillScreenSaysNothingAboutTheLine() {
        var p = LivePacer()
        let before = p.bitrate
        _ = run(&p, from: 1, for: 60_000, gap: 1_000, bytes: 60) { _ in 60 }
        #expect(p.bitrate == before)
    }

    @Test func oneBigPictureTellsHowFastTheLineIs() {
        var p = LivePacer()
        #expect(p.sizing == LivePacer.bitrates.lowerBound)
        // The first one took as long as the way and its own bytes. Which is which, the next one shows.
        p.sent(1, bytes: 10_000, now: 1_000); p.seen(1, now: 1_320)
        #expect(p.bitrate == LivePacer.usual)
        p.sent(2, bytes: 60, now: 1_400); p.seen(2, now: 1_460)
        #expect(p.bitrate == 307_692 && p.sizing == p.bitrate)
        // In another cell the line is a good one again.
        p.sent(3, bytes: 10_000, now: 9_000); p.seen(3, now: 9_100)
        #expect(p.bitrate == LivePacer.usual)
    }

    @Test func movementIsGivenUpLast() {
        var p = LivePacer()
        #expect(p.fps == 60)
        var seen: [Int: Int] = [:], t: UInt64 = 2_000
        // The line has shown that it carries no more.
        p.sent(1, bytes: 60, now: 1); p.seen(1, now: 61); p.sent(2, bytes: 60, now: 100); p.sent(3, bytes: 60, now: 200)
        p.seen(2, now: 1_000); p.seen(3, now: 1_400)
        seen[p.fps] = p.bitrate
        // A fifth of the pictures finds no room. Each time all of them get smaller, and only then there are fewer.
        while p.bitrate > LivePacer.bitrates.lowerBound, t < 60_000 {
            for i in 0..<60 { p.sent(t, bytes: 60, now: t - 60); p.seen(t, now: t); p.tried(isHeld: i % 5 == 0, now: t); t += 17 }
            seen[p.fps] = max(seen[p.fps] ?? 0, p.bitrate)
        }
        #expect(p.bitrate == LivePacer.bitrates.lowerBound && p.fps == 15)
        #expect(seen.keys.sorted() == [15, 30, 60] && seen[30]! < 750_000 && seen[15]! < 300_000)
    }

    @Test func aFewThatWaitChangeNothing() {
        var p = LivePacer(), t: UInt64 = 1
        for i in 0..<600 { p.tried(isHeld: i % 10 == 0, now: t); t += 17 }
        #expect(p.bitrate == LivePacer.usual)
    }

    /// A whole stream over a line that is `way` ms long there and back and carries `line` bits a second: a picture is due every 17 ms and, however few bits it gets, no smaller than `least` bytes.
    /// Returns what the last ten seconds were like: pictures a second, and how long one waited behind others at most.
    private func stream(_ p: inout LivePacer, line: Int, way: UInt64, least: Int, uneven: UInt64 = 0, seconds: UInt64 = 20, from start: UInt64 = 1_000) -> (fps: Int, queue: UInt64) {
        var under: [(number: UInt64, due: UInt64)] = [], free = 0.0, slot: UInt64 = 0, sent = 0, queue: UInt64 = 0, number: UInt64 = start * 10, dice: UInt64 = 7
        for t in start..<(start + seconds * 1_000) {
            while let f = under.first, f.due <= t { under.removeFirst(); p.seen(f.number, now: t) }
            guard t >= slot + UInt64(1_000 / p.fps) else { continue }
            let hasRoom = p.maySend(now: t)
            p.tried(isHeld: !hasRoom, now: t)
            guard hasRoom else { slot = t; continue }
            slot = t; number += 1
            let bytes = max(least, p.bitrate / 8 / p.fps), before = max(free, Double(t))
            free = before + Double(bytes * 8_000) / Double(line)
            dice = dice &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            // Everything comes in order, so what is late holds up what follows.
            let late = uneven > 0 && dice >> 60 == 0 ? (dice >> 20) % uneven : 0
            under.append((number, max(UInt64(free) + way + late, under.last?.due ?? 0)))
            p.sent(number, bytes: bytes, now: t)
            if t >= start + (seconds - 10) * 1_000 { sent += 1; queue = max(queue, UInt64(before) - t) }
        }
        return (sent / 10, queue)
    }

    @Test(arguments: [60, 120, 250, 350] as [UInt64]) func aFarPhoneOnAGoodLineGetsEveryPicture(way: UInt64) {
        // Confetti: even the poorest picture is a big one. No room because of the pacer itself is not taken for a slow line.
        var p = LivePacer()
        #expect(stream(&p, line: 30_000_000, way: way, least: 9_000).fps >= 56)
        p = LivePacer()
        #expect(stream(&p, line: 30_000_000, way: way, least: 9_000, uneven: 120).fps >= 50)
    }

    @Test func aSlowLineGetsWhatItCarriesAndNoQueue() {
        for line in [700_000, 1_500_000, 4_000_000] {
            var p = LivePacer()
            let r = stream(&p, line: line, way: 120, least: 3_000, seconds: 40)
            #expect(r.fps >= min(50, line * 6 / 10 / 24_000) && r.queue < 450, "\(line): \(r)")
        }
    }

    @Test func oneLateAnswerIsNoSlowLine() {
        var p = LivePacer()
        p.sent(1, bytes: 20_000, now: 1_000); p.seen(1, now: 1_100)
        p.sent(2, bytes: 9_000, now: 1_400); p.seen(2, now: 1_500)
        let before = p.bitrate
        p.sent(3, bytes: 9_000, now: 1_800); p.seen(3, now: 2_100)
        #expect(p.bitrate == before)
        p.sent(4, bytes: 9_000, now: 2_400); p.seen(4, now: 2_700)
        #expect(p.bitrate < before)
    }

    @Test func picturesThatArriveUnevenlyAreShownInEvenSteps() {
        var p = LivePlayout(), shown: [Double] = [], late = 0
        for i in 0..<1_200 {
            // Taken 60 times a second by a clock of whole milliseconds, 5 to 45 ms on the way.
            let at = UInt64(1_000_000 + (Double(i) * 1000 / 60).rounded()), way = 5 + Double(i * 7919 % 41), now = Double(at) - 900_000 + way
            let due = p.due(at: at, now: now)
            if i >= 300 { shown.append(due); if due < now { late += 1 } }
        }
        let steps = zip(shown.dropFirst(), shown).map { $0 - $1 }
        #expect(steps.allSatisfy { $0 > 0 } && late == 0)
        #expect(steps.count { abs($0 - 1000.0 / 60) < 2 } * 100 > steps.count * 97)
        #expect(p.wait < 60)
    }

    @Test func aStallIsWaitedForOnlySoLong() {
        var p = LivePlayout()
        for i in 0..<60 { _ = p.due(at: UInt64(i * 17), now: Double(i * 17) + 50) }
        let due = p.due(at: 1_037, now: 1_037 + 2_000)
        #expect(p.wait == 600 && due > 1_037)
    }

    @Test func aStallThatComesAgainIsNotSeenAgain() {
        var p = LivePlayout(), late = 0
        // Every four seconds nothing comes for 250 ms.
        for i in 0..<1_800 {
            let at = UInt64((Double(i) * 1000 / 60).rounded()), t = Double(at) + 50, phase = t.truncatingRemainder(dividingBy: 4_000)
            let now = phase < 250 ? t + 250 - phase : t
            if p.due(at: at, now: now) < now, i > 300 { late += 1 }
        }
        #expect(late == 0)
    }

    @Test func oneStallDoesNotMakeALineASlowOne() {
        var p = LivePacer()
        let t = run(&p, from: 1, for: 20_000) { _ in 100 }
        // 800 ms long, and everything behind it comes at once.
        let end = run(&p, from: t, for: 3_000) { let at = $0 - t; return at < 700 ? 800 - at + 100 : 100 }
        #expect(p.bitrate == LivePacer.bitrates.upperBound && p.maySend(now: end))
    }

    @Test func aShortWayWithStallsKeepsEveryPicture() {
        // A home: 15 ms there and back, and every few seconds nothing for half a second.
        var p = LivePacer()
        p.reset(isStraight: true)
        #expect(p.bitrate == LivePacer.bitrates.upperBound)
        var held = 0, under: [(number: UInt64, due: UInt64)] = [], number: UInt64 = 0
        for t in UInt64(1_000)..<61_000 {
            let phase = t % 3_500, isOpen = phase >= 500
            while isOpen, let f = under.first, f.due <= t { under.removeFirst(); p.seen(f.number, now: t) }
            guard t % 17 == 0 else { continue }
            let hasRoom = p.maySend(now: t)
            p.tried(isHeld: !hasRoom, now: t)
            guard hasRoom else { held += 1; continue }
            number += 1
            p.sent(number, bytes: 9_000, now: t); under.append((number, t + 15))
        }
        #expect(held == 0 && p.bitrate == LivePacer.bitrates.upperBound && p.fps == 60)
        // Over the relay again, nothing of that counts.
        p.reset()
        #expect(p.bitrate == LivePacer.usual)
    }

    @Test func whatHasArrivedTheLineHasCarried() {
        var p = LivePacer()
        // The first big picture came late, so the line is taken for a slow one. The next ones show that it is not.
        p.sent(1, bytes: 60, now: 1_000); p.seen(1, now: 1_016)
        p.sent(2, bytes: 8_000, now: 1_200); p.seen(2, now: 1_500)
        #expect(p.bitrate < 300_000)
        _ = run(&p, from: 1_520, for: 4_000, gap: 66, bytes: 7_000) { $0 % 700 < 70 ? 250 : 40 }
        #expect(p.bitrate > 700_000)
    }

    @Test func aLongerWayIsLearnedWithinALimit() {
        var p = LivePacer()
        var t = run(&p, from: 1, for: 30_000) { _ in 60 }
        t = run(&p, from: t, for: 50_000) { _ in 260 }
        #expect(p.trip == 260 && p.bitrate == LivePacer.bitrates.upperBound)
        _ = run(&p, from: t, for: 50_000) { _ in 900 }
        #expect(p.trip == 360)
    }
}
