import CoreVideo
import EraCore
import Foundation
import Testing
@testable import EraService

/// The real `era live-helper`, which stands beside the test bundle. Nobody answers at the address of the relay.
@Suite struct LiveHelperTests {
    private final class Marker {}
    private let era = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("era")

    private func show(_ target: LiveTarget, program: URL? = nil) throws -> any LiveShow {
        let key = SecureChannel.newRootKey().base64url
        return LiveHelper(program: program ?? era).show(target, to: try LiveSocket.Address(RelayConfig(relay: "http://127.0.0.1:9", room: "r", token: "t", rootKey: key), stream: "s"))
    }

    private func all(_ s: any LiveShow) async -> [LiveNews] { await s.news.reduce(into: []) { $0.append($1) } }

    @Test func aSimulatorThatIsNotThereIsNamedAsSuch() async throws {
        let news = await all(try show(.simulator(udid: UUID().uuidString, name: "X", app: nil)))
        // Without Xcode there are no simulators to look through.
        #expect(news == [.failed(.notRunning)] || news == [.failed(.noPicture)])
    }

    @Test func aHelperThatDiesEndsTheShow() async throws {
        #expect(await all(try show(.test, program: URL(fileURLWithPath: "/usr/bin/false"))) == [.failed(.broken)])
        #expect(await all(try show(.test, program: URL(fileURLWithPath: "/nowhere/era"))) == [.failed(.broken)])
    }

    @Test func itIsReadyAndStopsQuietly() async throws {
        let s = try show(.test)
        var news: [LiveNews] = []
        for await n in s.news { news.append(n); await s.stop() }
        #expect(news == [.ready])
    }

    @Test func picturesKeepTheirShape() {
        #expect(LiveEncoder.size(1206, 2622) == (588, 1280))
        #expect(LiveEncoder.size(2752, 2064) == (1280, 960))
        #expect(LiveEncoder.size(401, 300) == (402, 300))
    }

    /// Something like a page of text, another one for every `page`.
    private func page(_ page: UInt64) throws -> LivePicture {
        let width = 588, height = 1280
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, LiveEncoder.pixels(kCVPixelFormatType_32BGRA, width, height), &b)
        let made = try #require(b)
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(made)), row = CVPixelBufferGetBytesPerRow(made)
        memset(base, 255, row * height)
        var random = page
        for line in stride(from: 40, to: height - 40, by: 40) {
            for x in stride(from: 30, to: width - 40, by: 12) {
                random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                for y in 0..<Int(4 + random >> 60) { memset(base + (line + y) * row + x * 4, Int32(random >> 56), 4 * 8) }
            }
        }
        return LivePicture(pixels: made)
    }

    @Test func aNewScreenAfterAPauseDoesNotFillAWeakLine() async throws {
        #expect(LiveEncoder.finest(for: 250_000) == 44 && LiveEncoder.finest(for: 1_500_000) == 28)
        let encoder = LiveEncoder(), pages = try [page(1), page(2)]
        var at: UInt64 = 0
        func bytes(_ page: Int, isKey: Bool = false, finest: Int?) async throws -> Int {
            at += 1_000
            let r = await withCheckedContinuation { c in encoder.encode(pages[page], isKey: isKey, finest: finest, bitrate: 600_000, fps: 30, at: at) { c.resume(returning: $0) } }
            if case .frame(let f) = r { return f.units.count }
            return 0
        }
        _ = try await bytes(0, isKey: true, finest: 44)
        for _ in 0..<8 { _ = try await bytes(0, finest: nil) }
        let coarse = try await bytes(1, finest: 44)
        for _ in 0..<8 { _ = try await bytes(1, finest: nil) }
        let free = try await bytes(0, finest: nil)
        #expect(coarse > 0 && coarse * 4 < free * 3, "\(coarse) \(free)")
    }
}
