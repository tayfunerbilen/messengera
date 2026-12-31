import Foundation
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

    /// One picture every `gap` ms, each confirmed after `trip`. Returns the time afterwards.
    private func run(_ p: inout LivePacer, from start: UInt64, for time: UInt64, gap: UInt64 = 33, bytes: Int = 4_000, trip: (UInt64) -> UInt64) -> UInt64 {
        var under: [(number: UInt64, due: UInt64)] = [], next = start
        for t in start...(start + time) {
            while let f = under.first, f.due <= t { under.removeFirst(); p.seen(f.number, now: t) }
            if t >= next { p.sent(t, bytes: bytes, now: t); under.append((t, max(t + trip(t), under.last?.due ?? 0))); next += gap }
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
        _ = run(&p, from: t, for: 8_000) { _ in 400 }
        #expect(p.bitrate == LivePacer.bitrates.lowerBound && p.fps == 15)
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
        #expect(p.bitrate == 600_000)
        p.sent(2, bytes: 60, now: 1_400); p.seen(2, now: 1_460)
        #expect(p.bitrate == 307_692 && p.sizing == p.bitrate)
        // In another cell the line is a good one again.
        p.sent(3, bytes: 10_000, now: 9_000); p.seen(3, now: 9_100)
        #expect(p.bitrate == 600_000)
    }

    @Test func aLongerWayIsLearnedWithinALimit() {
        var p = LivePacer()
        var t = run(&p, from: 1, for: 30_000) { _ in 60 }
        t = run(&p, from: t, for: 50_000) { _ in 260 }
        #expect(p.trip == 260 && p.bitrate == LivePacer.bitrates.upperBound)
        _ = run(&p, from: t, for: 50_000) { _ in 900 }
        #expect(p.trip == 360 && p.bitrate == LivePacer.bitrates.lowerBound)
    }
}
