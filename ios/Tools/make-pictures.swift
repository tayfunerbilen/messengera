// Puts screenshots into the frame of an iPhone and draws the banner of the README. Run from ios/, with a folder that holds the screenshots of an iPhone 17 Pro:
//   swift Tools/make-pictures.swift <folder> ../docs/images
// The folder needs chats, call, chat, new-chat, settings and question as .png. How they are taken: Tools/screenshots.sh
import AppKit
import SwiftUI

let arguments = CommandLine.arguments
guard arguments.count == 3 else { print("make-pictures.swift <screenshots> <pictures>"); exit(1) }
let (source, target) = (URL(filePath: arguments[1]), URL(filePath: arguments[2]))
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
}

/// The corners of the system, not those of a circle.
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: r).cgPath }

func draw(_ width: Int, _ height: Int, isOpaque: Bool = false, _ body: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: (isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    c.interpolationQuality = .high
    body(c)
    // Gradients of the system carry a noise of one step that nobody sees and that doubles the size of the file.
    let p = c.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        let row = p + y * c.bytesPerRow
        for x in stride(from: 4, to: width * 4, by: 4) where (0..<4).allSatisfy({ abs(Int(row[x + $0]) - Int(row[x + $0 - 4])) <= 1 }) {
            for i in 0..<4 { row[x + i] = row[x + i - 4] }
        }
    }
    return c.makeImage()!
}

func save(_ image: CGImage, _ name: String) {
    let url = target.appending(path: name + ".png")
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    try! data.write(to: url)
    print("\(name).png \(image.width)x\(image.height), \(data.count / 1024) KB")
}

/// The whole phone in points of the iPhone 17 Pro, whose screen has 402 of them.
let screen = CGSize(width: 402, height: 874), bezel: CGFloat = 9, edge: CGFloat = 2.5
let phone = CGSize(width: screen.width + 2 * (bezel + edge), height: screen.height + 2 * (bezel + edge))

func phone(_ name: String, in c: CGContext, at origin: CGPoint, width: CGFloat) {
    guard let picture = NSImage(contentsOf: source.appending(path: name + ".png"))?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("\(name).png is missing"); exit(1) }
    c.saveGState()
    c.translateBy(x: origin.x, y: origin.y)
    c.scaleBy(x: width / phone.width, y: width / phone.width)
    let whole = CGRect(origin: .zero, size: phone), glass = whole.insetBy(dx: edge, dy: edge), inner = glass.insetBy(dx: bezel, dy: bezel), radius: CGFloat = 60
    // The metal, a little lighter at the sides.
    c.saveGState()
    c.addPath(rounded(whole, radius + bezel + edge))
    c.clip()
    let metal = CGGradient(colorsSpace: space, colors: [color(0x70757D), color(0x3A3E45), color(0x3A3E45), color(0x70757D)] as CFArray, locations: [0, 0.04, 0.96, 1])!
    c.drawLinearGradient(metal, start: .zero, end: CGPoint(x: phone.width, y: 0), options: [])
    c.restoreGState()
    c.addPath(rounded(glass, radius + bezel))
    c.setFillColor(color(0x07080A))
    c.fillPath()
    c.saveGState()
    c.addPath(rounded(inner, radius))
    c.clip()
    c.draw(picture, in: inner)
    c.restoreGState()
    // A screenshot leaves out the Dynamic Island.
    c.addPath(rounded(CGRect(x: phone.width / 2 - 62.5, y: inner.maxY - 14 - 37, width: 125, height: 37), 18.5))
    c.setFillColor(color(0x000000))
    c.fillPath()
    c.restoreGState()
}

let width: CGFloat = 780, height = (width * phone.height / phone.width).rounded()
for name in ["chats", "call", "chat", "new-chat", "settings", "question"] {
    save(draw(Int(width), Int(height)) { phone(name, in: $0, at: .zero, width: width) }, name)
}

// MARK: The banner

func write(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ ink: CGColor, in box: CGRect, spacing: CGFloat = 0, _ c: CGContext) {
    let style = NSMutableParagraphStyle()
    style.lineHeightMultiple = 1.05
    let all = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(cgColor: ink)!, .paragraphStyle: style, .kern: spacing])
    CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(all), CFRange(), CGPath(rect: box, transform: nil), nil), c)
}

save(draw(1600, 800, isOpaque: true) { c in
    let sky = CGGradient(colorsSpace: space, colors: [color(0xE4EFFF), color(0x9CC3FF), color(0x4A8DFA)] as CFArray, locations: [0, 0.55, 1])!
    c.drawLinearGradient(sky, start: CGPoint(x: 0, y: 800), end: CGPoint(x: 1600, y: 0), options: [])
    // The mark of the app.
    let icon = CGRect(x: 100, y: 498, width: 92, height: 92)
    c.saveGState()
    c.addPath(rounded(icon, 21))
    c.clip()
    let blue = CGGradient(colorsSpace: space, colors: [color(0x3B8BFF), color(0x0866FF)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(blue, start: CGPoint(x: 0, y: icon.maxY), end: CGPoint(x: 0, y: icon.minY), options: [])
    c.restoreGState()
    if let mark = NSImage(contentsOf: URL(filePath: "EraMessenger/Resources/AppIcon.icon/Assets/mark.svg"))?.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: AffineTransform(scale: 4)]) { c.draw(mark, in: icon) }
    write("Messengera", 84, .bold, color(0x0B1B33), in: CGRect(x: 96, y: 350, width: 620, height: 124), spacing: -2, c)
    write("Your iPhone rings\nwhen Claude Code needs you.", 37, .medium, color(0x24426E), in: CGRect(x: 100, y: 220, width: 560, height: 120), c)
    let all: [(String, CGFloat, CGFloat, CGFloat)] = [("chats", 680, -120, 300), ("chat", 1250, -120, 300), ("call", 949, -60, 332)]
    for (name, x, y, w) in all {
        let size = CGSize(width: w, height: w * phone.height / phone.width)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -14), blur: 44, color: color(0x0A2A5E, 0.38))
        c.addPath(rounded(CGRect(origin: CGPoint(x: x, y: y), size: size).insetBy(dx: 1, dy: 1), 71 * w / phone.width))
        c.setFillColor(color(0x07080A))
        c.fillPath()
        c.restoreGState()
        phone(name, in: c, at: CGPoint(x: x, y: y), width: w)
    }
}, "hero")
