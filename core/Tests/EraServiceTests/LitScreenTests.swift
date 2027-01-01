import EraSim
import Foundation
import IOSurface
import Testing

/// A folding device has two screens and says of both that they are on.
@Suite struct LitScreenTests {
    private func screen(_ lights: [(x: Int, y: Int)] = [], width: Int = 400, height: Int = 600) throws -> IOSurface {
        let s = try #require(IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241 as UInt32]))
        s.lock(options: [], seed: nil)
        for y in 0..<height { for x in 0..<width { s.baseAddress.storeBytes(of: 0xFF00_0000, toByteOffset: y * s.bytesPerRow + x * 4, as: UInt32.self) } }
        // As large as a letter.
        for l in lights { for y in l.y..<l.y + 24 { for x in l.x..<l.x + 6 { s.baseAddress.storeBytes(of: 0xFFFF_FFFF, toByteOffset: y * s.bytesPerRow + x * 4, as: UInt32.self) } } }
        s.unlock(options: [], seed: nil)
        return s
    }

    @Test func theOneThatShowsSomethingIsInUse() throws {
        let black = try screen(), app = try screen([(200, 300)])
        #expect(EraSimLitSurface([black, app], 0) == 1)
        #expect(EraSimLitSurface([app, black], 1) == 0)
        #expect(EraSimLitSurface([app, black], 0) == 0)
    }

    @Test func aBlackAppChangesNothing() throws {
        let black = try screen(), other = try screen()
        #expect(EraSimLitSurface([black, other], 1) == 1 && EraSimLitSurface([black], 0) == 0)
        // While it is folded both show something for a moment.
        #expect(EraSimLitSurface([try screen([(10, 10)]), try screen([(50, 90)])], 1) == 1)
    }
}
