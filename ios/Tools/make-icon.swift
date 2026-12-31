// Draws the mark of the app: as the layer of AppIcon.icon (look at it with Icon Composer), as the CallKit glyph, and with its background as the icon of the plugin. Run from ios/: swift Tools/make-icon.swift
import AppKit

/// A speech bubble with a voice waveform cut out of it, on a square canvas of side 1.
func mark() -> CGPath {
    let body = CGRect(x: 0.19, y: 0.30, width: 0.62, height: 0.47)
    let bubble = CGMutablePath()
    bubble.addRoundedRect(in: body, cornerWidth: 0.17, cornerHeight: 0.17)
    let tail = CGMutablePath()
    tail.move(to: CGPoint(x: 0.30, y: 0.36))
    tail.addCurve(to: CGPoint(x: 0.255, y: 0.195), control1: CGPoint(x: 0.305, y: 0.28), control2: CGPoint(x: 0.29, y: 0.23))
    tail.addCurve(to: CGPoint(x: 0.50, y: 0.31), control1: CGPoint(x: 0.36, y: 0.20), control2: CGPoint(x: 0.44, y: 0.25))
    tail.closeSubpath()

    let bars = CGMutablePath()
    let heights: [CGFloat] = [0.10, 0.22, 0.29, 0.17, 0.08]
    let w = 0.048, gap = 0.042, total = w * 5 + gap * 4
    for (i, h) in heights.enumerated() {
        bars.addRoundedRect(in: CGRect(x: 0.5 - total / 2 + CGFloat(i) * (w + gap), y: body.midY - h / 2, width: w, height: h), cornerWidth: w / 2, cornerHeight: w / 2)
    }
    return bubble.union(tail).subtracting(bars)
}

/// SVG counts y from the top.
func svg(_ path: CGPath, side: CGFloat) -> String {
    var d = ""
    func p(_ p: CGPoint) -> String { String(format: "%.1f %.1f", p.x * side, (1 - p.y) * side) }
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
    return #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \#(Int(side)) \#(Int(side))"><path fill="white" fill-rule="evenodd" d="\#(d)"/></svg>"# + "\n"
}

try svg(mark(), side: 1024).write(toFile: "EraMessenger/Resources/AppIcon.icon/Assets/mark.svg", atomically: true, encoding: .utf8)

/// `zoom` 1 leaves the margin that an app icon has.
func png(side: Int, zoom: CGFloat, background: CGGradient? = nil, to file: String) throws {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(side)
    if let background { c.drawLinearGradient(background, start: CGPoint(x: 0, y: s), end: .zero, options: []) }
    c.translateBy(x: s * (1 - zoom) / 2, y: s * (1 - zoom) / 2)
    c.scaleBy(x: zoom * s, y: zoom * s)
    c.setFillColor(.white)
    c.addPath(mark())
    c.fillPath(using: .evenOdd)
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
}

try png(side: 120, zoom: 1.36, to: "EraMessenger/Resources/Assets.xcassets/CallKitIcon.imageset/callkit@3x.png")
// The colours of AppIcon.icon.
let blue = CGGradient(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colorComponents: [0.098, 0.659, 1, 1, 0.039, 0.333, 0.961, 1], locations: [0, 1], count: 2)!
try png(side: 512, zoom: 1, background: blue, to: "../plugin/.claude-plugin/icon.png")
