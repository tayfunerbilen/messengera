// Draws the mascot of the app at rest: as the two layers of AppIcon.icon (look at it with Icon Composer), as the CallKit glyph, and with its background as the icon of the plugin. Run from ios/: swift Tools/make-icon.swift
import AppKit

/// The same numbers as in Views/Shared/Mascot.swift, on a canvas of side 1024 where y counts from the top: a circle that runs out into one soft corner.
func bubble() -> CGPath {
    let c = CGPoint(x: 512, y: 512), r: CGFloat = 314, k: CGFloat = 150
    let p = CGMutablePath()
    p.move(to: CGPoint(x: c.x - r, y: c.y))
    p.addArc(center: c, radius: r, startAngle: .pi, endAngle: 2.5 * .pi, clockwise: false)
    p.addLine(to: CGPoint(x: c.x - r + k, y: c.y + r))
    p.addCurve(to: CGPoint(x: c.x - r, y: c.y + r - k), control1: CGPoint(x: c.x - r + k * 0.28, y: c.y + r), control2: CGPoint(x: c.x - r, y: c.y + r - k * 0.28))
    p.closeSubpath()
    return p
}

/// Two eyes and a nose, which are also a voice.
func face() -> CGPath {
    let p = CGMutablePath()
    for (x, height) in [(372.0, 160.0), (512, 312), (652, 160)] { p.addRoundedRect(in: CGRect(x: x - 44, y: 512 - height / 2, width: 88, height: height), cornerWidth: 44, cornerHeight: 44) }
    return p
}

func svg(_ path: CGPath) -> String {
    var d = ""
    func p(_ p: CGPoint) -> String { String(format: "%.1f %.1f", p.x, p.y) }
    path.applyWithBlock { e in
        let e = e.pointee
        switch e.type {
        case .moveToPoint: d += "M" + p(e.points[0])
        case .addLineToPoint: d += "L" + p(e.points[0])
        case .addQuadCurveToPoint: d += "Q" + p(e.points[0]) + " " + p(e.points[1])
        case .addCurveToPoint: d += "C" + p(e.points[0]) + " " + p(e.points[1]) + " " + p(e.points[2])
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    return #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><path fill="white" d="\#(d)"/></svg>"# + "\n"
}

for (name, path) in [("bubble", bubble()), ("face", face())] {
    try svg(path).write(toFile: "EraMessenger/Resources/AppIcon.icon/Assets/\(name).svg", atomically: true, encoding: .utf8)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ top: UInt32, _ bottom: UInt32) -> CGGradient {
    CGGradient(colorsSpace: space, colors: [top, bottom].map { CGColor(srgbRed: CGFloat($0 >> 16 & 0xFF) / 255, green: CGFloat($0 >> 8 & 0xFF) / 255, blue: CGFloat($0 & 0xFF) / 255, alpha: 1) } as CFArray, locations: [0, 1])!
}

/// `zoom` 1 leaves the margin that an app icon has.
func png(side: Int, zoom: CGFloat, to file: String, draw: (CGContext) -> Void) throws {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(side) / 1024
    c.translateBy(x: 0, y: CGFloat(side))
    c.scaleBy(x: s, y: -s)
    c.translateBy(x: 512 * (1 - zoom), y: 512 * (1 - zoom))
    c.scaleBy(x: zoom, y: zoom)
    draw(c)
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
}

// iOS gives it one colour, so the face is cut out.
try png(side: 120, zoom: 1.5, to: "EraMessenger/Resources/Assets.xcassets/CallKitIcon.imageset/callkit@3x.png") { c in
    c.setFillColor(.white)
    c.addPath(bubble().subtracting(face()))
    c.fillPath()
}

// The colours of AppIcon.icon.
try png(side: 512, zoom: 1, to: "../plugin/.claude-plugin/icon.png") { c in
    c.drawLinearGradient(gradient(0x1D1E22, 0x08090A), start: .zero, end: CGPoint(x: 0, y: 1024), options: [])
    c.saveGState()
    c.addPath(bubble())
    c.clip()
    c.drawLinearGradient(gradient(0x4DB2FF, 0x0A5BFF), start: CGPoint(x: 0, y: 198), end: CGPoint(x: 0, y: 826), options: [])
    c.restoreGState()
    c.setFillColor(.white)
    c.addPath(face())
    c.fillPath()
}
