import CoreText
import CoreVideo
import EraSim
import EraVoice
import Foundation

/// Where the live pictures come from. Used only on the queue it was made with.
protocol LiveFeed: AnyObject {
    /// As it looks now. Nil: there is none at the moment.
    func picture() -> LivePicture?
    var isRunning: Bool { get }
    /// Nil when it can only be looked at. They keep to their own queue.
    var hands: (any Hands)? { get }
    func stop()
}
extension LiveFeed { var hands: (any Hands)? { nil } }

/// The pixels are only read, by whoever has them.
struct LivePicture: @unchecked Sendable {
    var pixels: CVPixelBuffer
    /// Quarter turns to the right that make it upright.
    var turns = 0
}

/// The screen of a simulator.
final class SimulatorFeed: LiveFeed {
    private let screen: EraSimScreen
    let eyes: SimulatorEyes
    /// Put in when they are connected. Without them it can still be looked at.
    var hands: (any Hands)?

    init(udid: String, developerFolder: String, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) throws {
        let eyes = SimulatorEyes(queue)
        self.eyes = eyes
        screen = try EraSimScreen(device: udid, developerFolder: developerFolder, queue: queue) { eyes.changed(); changed() }
        eyes.feed = self
    }

    func picture() -> LivePicture? {
        guard let surface = screen.surface else { return nil }
        var pixels: Unmanaged<CVPixelBuffer>?
        CVPixelBufferCreateWithIOSurface(nil, surface, nil, &pixels)
        return (pixels?.takeRetainedValue()).map { LivePicture(pixels: $0, turns: screen.turns) }
    }

    var isRunning: Bool { screen.isRunning }
    func stop() { screen.stop() }

    /// The Xcode that `xcrun simctl` uses too.
    static func developerFolder() async -> String {
        let r = await Tools.run("/usr/bin/xcode-select", ["-p"], timeout: 5), path = String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? "/Applications/Xcode.app/Contents/Developer" : path
    }
}

/// What the hands may know of the picture. They work elsewhere, so the pictures never wait for them.
final class SimulatorEyes: @unchecked Sendable {
    private let queue: DispatchQueue, lock = NSLock()
    private var at: UInt64 = 0
    /// Only on its queue.
    fileprivate weak var feed: SimulatorFeed?

    fileprivate init(_ queue: DispatchQueue) { self.queue = queue }

    fileprivate func changed() { let now = Self.now; lock.withLock { at = now } }
    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
    /// Milliseconds, as `now`.
    var changedAt: UInt64 { lock.withLock { at } }
    func picture() async -> LivePicture? { await withCheckedContinuation { c in queue.async { c.resume(returning: self.feed?.picture()) } } }
}

/// A disc that goes round, and the time of the Mac, so that the delay can be read off.
final class TestFeed: LiveFeed {
    private static let width = 720, height = 1280
    private let timer: any DispatchSourceTimer
    private var pool: CVPixelBufferPool?
    private let clock = DateFormatter()

    init(queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "HH:mm:ss.SSS"
        CVPixelBufferPoolCreate(nil, nil, LiveEncoder.pixels(kCVPixelFormatType_32BGRA, Self.width, Self.height), &pool)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .milliseconds(1))
        timer.setEventHandler(handler: changed)
        timer.resume()
    }

    /// Drawn only when somebody looks.
    func picture() -> LivePicture? {
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == 0, let made else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let w = CGFloat(Self.width), h = CGFloat(Self.height), now = Date()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: CVPixelBufferGetBaseAddress(made), width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.setFillColor(CGColor(srgbRed: 0.06, green: 0.06, blue: 0.08, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Once round in 4 s.
        let angle = -now.timeIntervalSince1970.truncatingRemainder(dividingBy: 4) / 4 * 2 * .pi, r: CGFloat = 220, size: CGFloat = 120
        c.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0.2, alpha: 1))
        c.fillEllipse(in: CGRect(x: w / 2 + r * cos(angle) - size / 2, y: h * 0.42 + r * sin(angle) - size / 2, width: size, height: size))
        let text = NSAttributedString(string: clock.string(from: now), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Menlo-Bold" as CFString, 76, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(text)
        c.textPosition = CGPoint(x: (w - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y: h * 0.78)
        CTLineDraw(line, c)
        return LivePicture(pixels: made)
    }

    var isRunning: Bool { true }
    func stop() { timer.cancel() }
}
