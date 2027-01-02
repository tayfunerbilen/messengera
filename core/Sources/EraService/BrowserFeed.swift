import CoreText
import CoreVideo
import EraCore
import EraVoice
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A page that this Mac serves itself, as a phone would show it.
final class BrowserFeed: LiveFeed {
    private let chrome: BrowserChrome
    private let screen: BrowserScreen
    private let page: BrowserPage
    let hands: (any Hands)?

    /// `relay`: its address, for a page of it is never shown.
    init(url: URL, relay: String?, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) throws {
        let service = getppid()
        let isAllowed: @Sendable (URL) -> Bool = { BrowserAddress.isAllowed($0, relay: relay, service: service) }
        guard isAllowed(url) else { throw Self.problem("this page is not shown") }
        let screen = BrowserScreen(waitsFor: BrowserAddress.name(url), changed: { queue.async(execute: changed) })
        self.screen = screen
        do { chrome = try BrowserChrome { screen.take($0) } } catch BrowserChrome.Failure.missing { throw Self.problem("Google Chrome is not installed") }
        let chrome = chrome
        screen.confirm = { number, session in chrome.tell("Page.screencastFrameAck", ["sessionId": number], to: session) }
        page = BrowserPage(home: url, chrome: chrome, screen: screen, isAllowed: isAllowed)
        hands = page
        Task { [page] in await page.run() }
    }

    /// Its words stand in the log.
    private static func problem(_ s: String) -> NSError { NSError(domain: "live", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    func picture() -> LivePicture? { screen.picture().map { LivePicture(pixels: $0) } }
    var isRunning: Bool { chrome.isRunning }
    func stop() { chrome.stop() }
}

/// A question of the page (`alert`, `confirm`, `prompt`). Chrome does not draw it without a window, so it is drawn here.
struct BrowserDialog: Sendable, Equatable {
    enum Kind: String, Sendable { case alert, confirm, prompt, beforeunload }
    var kind: Kind
    var message: String
    var input = ""

    var yes: String { kind == .beforeunload ? tx("Leave", tr: "Ayrıl") : tx("OK", tr: "Tamam") }
    var no: String? { kind == .alert ? nil : kind == .beforeunload ? tx("Stay", tr: "Kal") : tx("Cancel", tr: "İptal") }

    static let font: CGFloat = 16, line: CGFloat = 22
    private static let padding: CGFloat = 20, button: CGFloat = 46

    /// In points of a screen of this size.
    func frames(on size: CGSize) -> (card: CGRect, text: CGRect, field: CGRect?, no: CGRect?, yes: CGRect) {
        let width = min(300, size.width - 40), inner = width - 2 * Self.padding
        let setter = CTFramesetterCreateWithAttributedString(BrowserScreen.words(message, Self.font, 0))
        let needed = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: inner, height: .greatestFiniteMagnitude), nil).height
        let text = min(max(needed.rounded(.up), Self.line), size.height - 200), field: CGFloat = kind == .prompt ? 36 : 0
        let height = Self.padding * 2 + text + (field > 0 ? field + 14 : 0) + Self.button
        let card = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
        let bottom = CGRect(x: card.minX, y: card.maxY - Self.button, width: width, height: Self.button), halves = bottom.divided(atDistance: width / 2, from: .minXEdge)
        return (card, CGRect(x: card.minX + Self.padding, y: card.minY + Self.padding, width: inner, height: text),
                field > 0 ? CGRect(x: card.minX + Self.padding, y: card.minY + Self.padding + text + 14, width: inner, height: field) : nil,
                no == nil ? nil : halves.slice, no == nil ? bottom : halves.remainder)
    }

    func elements(on size: CGSize) -> [ScreenElement] {
        let f = frames(on: size)
        func frame(_ r: CGRect) -> ScreenElement.Frame { .init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
        var all = [ScreenElement(.text, message, frame: frame(f.text), isInAlert: true)]
        if let r = f.field { all.append(ScreenElement(.field, tx("Answer", tr: "Cevap"), value: input, frame: frame(r), isInAlert: true)) }
        if let r = f.no, let no { all.append(ScreenElement(.button, no, frame: frame(r), isInAlert: true)) }
        all.append(ScreenElement(.button, yes, frame: frame(f.yes), isInAlert: true))
        return all
    }
}

/// The newest picture of the page, and what lies over it. For any thread.
final class BrowserScreen: @unchecked Sendable {
    enum Cover: Equatable { case waiting(String), dialog(BrowserDialog) }

    /// Told to Chrome when a picture has come through. It leaves out what happens while three are not confirmed, so this keeps it at a pace that is of use.
    var confirm: @Sendable (Int, String) -> Void = { _, _ in }
    /// Makes Chrome send the picture as it is now.
    private var refresh: @Sendable () -> Void = {}
    private let changed: @Sendable () -> Void
    private let queue = DispatchQueue(label: "live.browser", qos: .userInteractive)
    private let lock = NSLock()
    private var newest: Data?
    private var cover: Cover?
    /// It is not known yet whether anything answers.
    private var isBefore = true
    private let beganAt = BrowserScreen.now
    private var size = CGSize(width: 390, height: 844), scale: CGFloat = 2
    private var session = ""
    private var owed: [Int] = []
    private var isPacing = false
    /// When somebody has looked last. While nobody does, Chrome need not draw.
    private var lookedAt: UInt64 = 0
    private var cameAt: UInt64 = 0, heardAt: UInt64 = 0, drawnAt = 0.0
    private var count = 0
    private var pool: (CVPixelBufferPool, Int, Int)?

    private static let pace = 12, rest = 250

    init(waitsFor name: String, changed: @escaping @Sendable () -> Void) { cover = .waiting(name); self.changed = changed }

    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    /// On the reading thread of Chrome. Decoded only when somebody looks: of several the last one counts.
    func take(_ r: ChromeReply) {
        guard let number = r.int("sessionId"), let d = r.text("data").flatMap({ Data(base64Encoded: $0) }) else { return }
        let shape = r["metadata"]
        let (isNew, mine) = lock.withLock { () -> (Bool, Int) in
            owed.append(number)
            // One of the layout before this one may still be on its way.
            guard shape.int("deviceWidth") == Int(size.width), shape.int("deviceHeight") == Int(size.height) else { return (false, 0) }
            heardAt = Self.now
            drawnAt = shape.number("monotonicTimestamp") ?? .greatestFiniteMagnitude
            guard d != newest else { return (false, 0) }
            newest = d
            cameAt = Self.now
            count += 1
            return (true, count)
        }
        pay()
        guard isNew, lock.withLock({ !isBefore }) else { return }
        changed()
        // The last one of a movement may have been left out.
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.rest)) { [self] in
            if let r = lock.withLock({ count == mine && isWatched ? again() : nil }) { r() }
        }
    }

    private var isWatched: Bool { Self.now - lookedAt < 1_500 }
    /// The numbers begin anew with it.
    private func again() -> @Sendable () -> Void { owed = []; return refresh }

    private func pay() {
        let due = lock.withLock { () -> (Int, String)? in
            guard !isPacing, isWatched, !owed.isEmpty else { return nil }
            isPacing = true
            return (owed.removeFirst(), session)
        }
        guard let due else { return }
        confirm(due.0, due.1)
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.pace)) { [self] in
            lock.withLock { isPacing = false }
            pay()
        }
    }

    /// Somebody wants to see it. After a time in which nobody did, the newest picture is an old one.
    func look() {
        let r = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { lookedAt = Self.now }
            return isWatched ? nil : again()
        }
        r?()
    }

    /// Has it sent anew.
    func renew() { lock.withLock { again() }() }

    func shows(_ size: CGSize, scale: CGFloat, on session: String, refresh: @escaping @Sendable () -> Void) {
        lock.withLock { self.size = size; self.scale = scale; self.session = session; self.refresh = refresh; owed = [] }
    }
    func cover(_ c: Cover?) {
        let (isNew, r) = lock.withLock { () -> (Bool, (@Sendable () -> Void)?) in
            defer { cover = c; isBefore = false }
            // What came while nothing answered was an empty page.
            guard case .waiting? = cover, c == nil else { return (cover != c || isBefore, nil) }
            newest = nil
            return (true, again())
        }
        r?()
        if isNew { changed() }
    }
    /// The picture as it came, to compare, and when that was. Then when the last one came, even the same again, and when Chrome drew that on its own clock.
    var state: (picture: Data?, at: UInt64, heardAt: UInt64, drawnAt: Double) { lock.withLock { (newest, cameAt, heardAt, drawnAt) } }

    func picture() -> CVPixelBuffer? {
        look()
        let (data, cover, size, scale, isBefore) = lock.withLock { () -> (Data?, Cover?, CGSize, CGFloat, Bool) in (self.newest, self.cover, self.size, self.scale, self.isBefore) }
        // The first picture should be the page itself. A slow server is waited for in sight.
        if isBefore ? Self.now - beganAt < 3_000 : cover == nil && data == nil { return nil }
        var image: CGImage?
        if case .waiting = cover {} else if let data, let s = CGImageSourceCreateWithData(data as CFData, nil) { image = CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCache: false] as CFDictionary) }
        let width = image?.width ?? Int(size.width * scale), height = image?.height ?? Int(size.height * scale)
        guard let made = empty(width, height) else { return nil }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: CVPixelBufferGetBaseAddress(made), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        if let image { c.interpolationQuality = CGInterpolationQuality.none; c.draw(image, in: all) } else { c.setFillColor(CGColor(gray: 0.07, alpha: 1)); c.fill(all) }
        guard let cover else { return made }
        // In points from the top left, as everywhere else.
        c.translateBy(x: 0, y: CGFloat(height)); c.scaleBy(x: CGFloat(width) / size.width, y: -CGFloat(height) / size.height)
        switch cover {
        case .waiting(let name):
            Self.write(tx("Waiting for \(name)", tr: "\(name) bekleniyor"), 20, 1, in: CGRect(x: 20, y: size.height / 2 - 34, width: size.width - 40, height: 30), c, size)
            Self.write(tx("The page appears as soon as it answers.", tr: "Sayfa açılır açılmaz burada görünecek."), 14, 0.6, in: CGRect(x: 20, y: size.height / 2 + 4, width: size.width - 40, height: 40), c, size)
        case .dialog(let d): Self.draw(d, c, size)
        }
        return made
    }

    private func empty(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        if pool?.1 != width || pool?.2 != height {
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, LiveEncoder.pixels(kCVPixelFormatType_32BGRA, width, height), &p)
            pool = p.map { ($0, width, height) }
        }
        var b: CVPixelBuffer?
        return pool.flatMap { CVPixelBufferPoolCreatePixelBuffer(nil, $0.0, &b) == 0 ? b : nil }
    }

    /// To the eye. The same page does not always come as the same bytes.
    static func looksSame(_ a: Data?, _ b: Data?) -> Bool {
        if a == b { return true }
        func gray(_ d: Data?) -> (Int, [UInt8])? {
            guard let d, let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
            var pixels = [UInt8](repeating: 0, count: i.width / 2 * (i.height / 2))
            guard let c = CGContext(data: &pixels, width: i.width / 2, height: i.height / 2, bitsPerComponent: 8, bytesPerRow: i.width / 2, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            c.draw(i, in: CGRect(x: 0, y: 0, width: i.width / 2, height: i.height / 2))
            return (i.width, pixels)
        }
        guard let a = gray(a), let b = gray(b), a.0 == b.0, a.1.count == b.1.count else { return false }
        // At the edge the scroll bar comes and goes.
        let width = a.0 / 2, height = a.1.count / max(width, 1), edge = 8
        var count = 0
        for y in 0..<max(height - edge, 0) {
            for n in y * width..<y * width + max(width - edge, 0) where abs(Int(a.1[n]) - Int(b.1[n])) > 16 {
                count += 1
                if count == 8 { return false }
            }
        }
        return true
    }

    // MARK: What lies over it

    static func words(_ s: String, _ size: CGFloat, _ gray: CGFloat, isBold: Bool = false) -> NSAttributedString {
        var alignment = CTTextAlignment.center
        let style = withUnsafeBytes(of: &alignment) { CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: $0.count, value: $0.baseAddress!)], 1) }
        return NSAttributedString(string: s, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateUIFontForLanguage(isBold ? .emphasizedSystem : .system, size, nil) as Any,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
        ])
    }

    private static func write(_ s: String, _ font: CGFloat, _ gray: CGFloat, isBold: Bool = false, in r: CGRect, _ c: CGContext, _ size: CGSize) {
        write(words(s, font, gray, isBold: isBold), in: r, c, size)
    }

    private static func write(_ s: NSAttributedString, in r: CGRect, _ c: CGContext, _ size: CGSize) {
        c.saveGState(); defer { c.restoreGState() }
        // Text is drawn from the bottom.
        c.translateBy(x: 0, y: size.height); c.scaleBy(x: 1, y: -1)
        c.textMatrix = .identity
        CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(s), CFRange(), CGPath(rect: CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height), transform: nil), nil), c)
    }

    private static func draw(_ d: BrowserDialog, _ c: CGContext, _ size: CGSize) {
        let f = d.frames(on: size), line = CGColor(gray: 0.8, alpha: 1)
        c.setFillColor(CGColor(gray: 0, alpha: 0.45)); c.fill(CGRect(origin: .zero, size: size))
        c.addPath(CGPath(roundedRect: f.card, cornerWidth: 14, cornerHeight: 14, transform: nil))
        c.setFillColor(CGColor(gray: 0.97, alpha: 1)); c.fillPath()
        // A little room, or the last line does not fit for a rounding.
        write(d.message, BrowserDialog.font, 0, in: f.text.insetBy(dx: 0, dy: -2), c, size)
        if let r = f.field {
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(r)
            c.setStrokeColor(line); c.stroke(r)
            write(d.input, 15, 0, in: r.insetBy(dx: 6, dy: 8), c, size)
        }
        c.setFillColor(line)
        c.fill(CGRect(x: f.card.minX, y: f.yes.minY, width: f.card.width, height: 0.5))
        if let no = f.no, let label = d.no {
            c.fill(CGRect(x: no.maxX, y: no.minY, width: 0.5, height: no.height))
            write(label, 17, 0.25, in: no.insetBy(dx: 0, dy: 12), c, size)
        }
        write(d.yes, 17, 0.25, isBold: true, in: f.yes.insetBy(dx: 0, dy: 12), c, size)
    }

    /// As a JPEG file that belongs to the caller. Just as the user sees it.
    func photo() -> URL? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("era-screen-\(UUID().uuidString.lowercased()).jpg")
        let (data, cover) = lock.withLock { (newest, self.cover) }
        if cover == nil { return data.flatMap { (try? $0.write(to: file)) != nil ? file : nil } }
        guard let p = picture() else { return nil }
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: CVPixelBufferGetBaseAddress(p), width: CVPixelBufferGetWidth(p), height: CVPixelBufferGetHeight(p), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(p),
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let image = c.makeImage(), let to = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(to) ? file : nil
    }
}
