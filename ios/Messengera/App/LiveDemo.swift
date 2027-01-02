#if DEBUG
import EraCore
import UIKit
import VideoToolbox

/// The live picture of a call without a relay and without a Mac: call-live, call-live-wide (a game that lies on its side), call-live-full, call-live-wide-full, call-live-still, call-live-loading,
/// call-live-question, call-live-switch (from voice to the picture and back), call-live-offer (a voice call in which the button appears and is pressed), call-live-off, and with the phone on its side call-live-turned, call-live-wide-turned.
/// Whose turn it is: call-live-thinking, call-live-speaking, call-live-muted, call-live-muted-full.
extension Demo {
    static func liveLine(_ stream: String) -> (any LiveLine)? {
        guard let screen, screen.hasPrefix("call-live") else { return nil }
        return DemoLine(isWide: screen.hasPrefix("call-live-wide"), frames: screen == "call-live-still" ? 90 : screen == "call-live-loading" ? 0 : .max)
    }

    /// Turns the phone where the demo wants that. Returns whether the picture is to fill the screen, a moment after it was there.
    @MainActor static func watch() async -> Bool {
        guard let screen, screen.hasPrefix("call-live") else { return false }
        try? await Task.sleep(for: .seconds(1.5))
        if screen.hasSuffix("turned") {
            for s in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) { s.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) }
        }
        return screen.hasSuffix("full")
    }
}

/// Draws a small app that does not exist and compresses it as the Mac would.
final class DemoFilm: @unchecked Sendable {
    let size: CGSize
    private var session: VTCompressionSession?
    private var count = 0

    /// In the simulator the encoder is that of the Mac, and the one in its chip can bring down the whole system, see `SafeEncoder` in the service.
    private static var encoder: CFDictionary? {
        #if targetEnvironment(simulator)
        if #available(iOS 17.4, *) { return [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false] as CFDictionary }
        #endif
        return nil
    }

    init(isWide: Bool) {
        size = isWide ? CGSize(width: 1280, height: 592) : CGSize(width: 592, height: 1280)
        VTCompressionSessionCreate(allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: kCMVideoCodecType_H264, encoderSpecification: Self.encoder, imageBufferAttributes: nil,
                                   compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard let session else { return }
        for (key, value) in [(kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_AllowFrameReordering, false), (kVTCompressionPropertyKey_AverageBitRate, 1_200_000),
                             (kVTCompressionPropertyKey_MaxKeyFrameInterval, 100_000)] as [(CFString, Any)] {
            VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
        }
    }

    func next(isKey: Bool) async -> LivePacket? {
        guard let session, let picture = draw(Double(count) / 60) else { return nil }
        let at = UInt64(count * 1000 / 60)
        count += 1
        return await withCheckedContinuation { done in
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: picture, presentationTimeStamp: CMTime(value: Int64(at), timescale: 1000), duration: .invalid,
                                                         frameProperties: isKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { _, _, sample in
                done.resume(returning: sample.flatMap { Self.packet($0, at) })
            }
            // Otherwise it waits for more pictures.
            if status == noErr { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) } else { print("demo film: \(status)"); done.resume(returning: nil) }
        }
    }

    private static func packet(_ s: CMSampleBuffer, _ at: UInt64) -> LivePacket? {
        guard let block = s.dataBuffer, let units = try? block.dataBytes(), let format = s.formatDescription else { return nil }
        let isKey = s.sampleAttachments.first?[.notSync] as? Bool != true
        return .video(units, sets: isKey ? format.parameterSets.map { Data($0) } : [], at: at)
    }

    private func draw(_ t: Double) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let made else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(made), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1.5, y: -1.5)
        UIGraphicsPushContext(c)
        defer { UIGraphicsPopContext() }
        if size.width > size.height { game(t) } else { app(t) }
        return made
    }

    private func fill(_ r: CGRect, _ color: UIColor, _ radius: CGFloat = 0) { color.setFill(); UIBezierPath(roundedRect: r, cornerRadius: radius).fill() }
    private func write(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ weight: UIFont.Weight = .regular, _ color: UIColor = .black) {
        (s as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    private func app(_ t: Double) {
        fill(CGRect(x: 0, y: 0, width: 395, height: 854), UIColor(white: 0.95, alpha: 1))
        write("9:41", 36, 18, 17, .semibold)
        write(tx("Deliveries", tr: "Teslimatlar"), 20, 70, 34, .bold)
        let blue = UIColor(red: 0.03, green: 0.4, blue: 1, alpha: 1), done = CGFloat(t.truncatingRemainder(dividingBy: 12) / 12)
        fill(CGRect(x: 20, y: 128, width: 355, height: 190), .white, 20)
        write(tx("On the way", tr: "Yolda"), 40, 146, 20, .semibold)
        write(tx("\(max(1, Int(12 - 12 * done))) min left", tr: "\(max(1, Int(12 - 12 * done))) dk kaldı"), 40, 174, 16, .regular, .gray)
        fill(CGRect(x: 40, y: 246, width: 315, height: 8), UIColor(white: 0.9, alpha: 1), 4)
        fill(CGRect(x: 40, y: 246, width: max(8, 315 * done), height: 8), blue, 4)
        fill(CGRect(x: 26 + 315 * done, y: 236, width: 28, height: 28), blue, 14)
        let rows = [tx("Books", tr: "Kitaplar"), tx("Coffee", tr: "Kahve"), tx("Lamp", tr: "Lamba"), tx("Plant", tr: "Çiçek"), tx("Shoes", tr: "Ayakkabı"), tx("Headphones", tr: "Kulaklık")]
        for (i, name) in rows.enumerated() {
            let y = 340 + CGFloat(i) * 76
            fill(CGRect(x: 20, y: y, width: 355, height: 64), .white, 16)
            fill(CGRect(x: 34, y: y + 12, width: 40, height: 40), UIColor(hue: CGFloat(i) / 6, saturation: 0.45, brightness: 0.95, alpha: 1), 12)
            write(name, 88, y + 21, 17, .medium)
        }
    }

    private func game(_ t: Double) {
        fill(CGRect(x: 0, y: 0, width: 854, height: 395), UIColor(red: 0.55, green: 0.82, blue: 0.98, alpha: 1))
        fill(CGRect(x: 0, y: 310, width: 854, height: 85), UIColor(red: 0.36, green: 0.7, blue: 0.35, alpha: 1))
        for i in 0..<5 { fill(CGRect(x: (CGFloat(i) * 220 - CGFloat(t * 120).truncatingRemainder(dividingBy: 220)), y: 250, width: 46, height: 60), UIColor(red: 0.55, green: 0.38, blue: 0.24, alpha: 1), 6) }
        fill(CGRect(x: 180, y: 262 - 130 * abs(sin(t * 2.6)), width: 48, height: 48), UIColor(red: 1, green: 0.45, blue: 0.2, alpha: 1), 24)
        write("\(Int(t * 10))", 34, 26, 34, .heavy, .white)
    }
}

actor DemoLine: LiveLine {
    nonisolated let events: AsyncStream<LiveSocket.Event>
    private let yield: AsyncStream<LiveSocket.Event>.Continuation
    private let film: DemoFilm
    private var left: Int
    private var loop: Task<Void, Never>?
    private var number: UInt64 = 0
    private var needsKey = true
    /// What the phone has answered.
    private(set) var seen: [(number: UInt64, isBroken: Bool)] = []

    init(isWide: Bool, frames: Int = .max) {
        film = DemoFilm(isWide: isWide)
        left = frames
        (events, yield) = AsyncStream.makeStream(of: LiveSocket.Event.self)
    }

    func start() {
        needsKey = true
        if loop == nil { loop = Task { await run() } }
    }
    func pause() { loop?.cancel(); loop = nil }
    func stop() { pause(); yield.finish() }

    /// The next picture is lost on its way.
    func lose() { number += 1 }

    func send(_ packet: LivePacket) -> UInt64? {
        guard case .seen(let n, let isBroken) = packet else { return nil }
        seen.append((n, isBroken))
        if isBroken { needsKey = true }
        return n
    }

    private func run() async {
        // As long as a connection takes.
        try? await Task.sleep(for: .seconds(0.6))
        var due = ContinuousClock.now
        while !Task.isCancelled, left > 0 {
            let isKey = needsKey
            needsKey = false
            if let p = await film.next(isKey: isKey) { number += 1; left -= 1; yield.yield(.packet(p, number: number)) }
            due += .nanoseconds(16_666_667)
            try? await Task.sleep(until: max(due, .now), clock: .continuous)
        }
    }
}
#endif
