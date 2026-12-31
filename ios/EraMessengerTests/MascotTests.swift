@testable import EraMessenger
import Testing

@MainActor @Suite struct MascotTests {
    @Test func atRestItIsTheIcon() { #expect(MascotPose.still(.idle) == MascotPose()) }

    /// Whatever it did before, it goes on from there.
    @Test(arguments: MascotMood.allCases) func aNewMoodDoesNotJump(_ before: MascotMood) {
        for after in MascotMood.allCases where after != before {
            let motion = MascotMotion()
            var last = MascotPose()
            for i in 0..<100 { last = motion.pose(before, at: Double(i) / 60, loudness: 0.8) }
            for i in 100..<220 {
                let now = motion.pose(after, at: Double(i) / 60, loudness: 0.8)
                #expect(abs(now.y - last.y) < 40 && abs(now.lean - last.lean) < 9 && abs(now.nose - last.nose) < 90, "\(before) to \(after), picture \(i)")
                last = now
            }
        }
    }

    @Test func aClockThatGoesBackDoesNoHarm() {
        let motion = MascotMotion()
        for t in [100, 103, 103.1] { _ = motion.pose(.calling, at: t, loudness: 0) }
        _ = motion.pose(.idle, at: 98, loudness: 0)
        _ = motion.pose(.calling, at: 98.5, loudness: 0)
        #expect(motion.rings(at: 98.5).allSatisfy { (0...1).contains($0) })
    }

    /// The rings leave with the shaking, also after a short break, and run out after the last ringing.
    @Test func theRingsKeepTime() {
        let motion = MascotMotion()
        _ = motion.pose(.calling, at: 0, loudness: 0)
        _ = motion.pose(.calling, at: 1, loudness: 0)
        #expect(motion.rings(at: 1).count == 2)
        _ = motion.pose(.idle, at: 1.02, loudness: 0)
        #expect(motion.rings(at: 1.1).count == 2 && motion.rings(at: 3).isEmpty)
        _ = motion.pose(.calling, at: 1.2, loudness: 0)
        _ = motion.pose(.calling, at: 1.3, loudness: 0)
        #expect(motion.rings(at: 1.3).contains { abs($0 - 0.04 / MascotMotion.ringLasts) < 0.001 })
    }

    /// A call that was hung up is shown for half a second.
    @Test func theFirstJumpHasLandedBeforeTheScreenCloses() { #expect(MascotPose(.happy, at: 0.46).y == 0 && MascotPose(.happy, at: 1.1).y == 0) }
}
