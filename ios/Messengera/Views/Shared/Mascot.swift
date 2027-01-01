import SwiftUI

/// The bubble of the icon, alive: two eyes and a nose, which are also the three bars of a voice and the three dots of somebody who is writing.
/// `size` is the bubble itself; when it jumps or rings it goes past its frame.
struct Mascot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var mood = MascotMood.idle
    var size: CGFloat
    /// Of the voice that is heard, from 0 to 1. Read for every picture and not before.
    var loudness: @MainActor () -> Float = { 0 }
    @State private var motion = MascotMotion()

    var body: some View {
        Group {
            if reduceMotion {
                MascotDrawing(pose: .still(mood), rings: [], isLarge: isLarge).id(mood).transition(.opacity).animation(.fade, value: mood)
            } else {
                // Small ones move little, and a chat scrolls while they do.
                TimelineView(.animation(minimumInterval: isLarge ? 1 / 60 : 1 / 30)) { c in
                    let now = c.date.timeIntervalSinceReferenceDate, pose = motion.pose(mood, at: now, loudness: Double(loudness()))
                    MascotDrawing(pose: pose, rings: motion.rings(at: now), isLarge: isLarge)
                }
            }
        }
        .frame(width: size * MascotDrawing.canvas / MascotDrawing.body, height: size * MascotDrawing.canvas / MascotDrawing.body)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var isLarge: Bool { size >= 64 }
}

/// One picture of it, on the canvas of the icon.
struct MascotDrawing: View {
    let pose: MascotPose
    let rings: [Double]
    let isLarge: Bool

    static let canvas: CGFloat = 1024, body: CGFloat = 2 * radius
    private static let radius: CGFloat = 314, center = CGPoint(x: 512, y: 512), foot = CGPoint(x: 470, y: 826)
    /// The colours of AppIcon.icon.
    private static let blue = Gradient(colors: [Color(red: 0.302, green: 0.698, blue: 1), Color(red: 0.039, green: 0.357, blue: 1)])
    private static let edge = Gradient(colors: [.white.opacity(0.42), .white.opacity(0.05), .white.opacity(0.16)])
    private static let bubble = outline()

    var body: some View {
        Canvas { g, size in
            g.scaleBy(x: size.width / Self.canvas, y: size.height / Self.canvas)
            for age in rings { ring(age, g) }
            g.translateBy(x: Self.foot.x, y: Self.foot.y + pose.y)
            g.rotate(by: .degrees(pose.lean))
            g.scaleBy(x: 1 + pose.squash, y: 1 - pose.squash)
            g.translateBy(x: -Self.foot.x, y: -Self.foot.y)
            let top = CGPoint(x: 512, y: Self.center.y - Self.radius), bottom = CGPoint(x: 512, y: Self.center.y + Self.radius)
            g.fill(Self.bubble, with: .linearGradient(Self.blue, startPoint: top, endPoint: bottom))
            if isLarge {
                var inside = g
                inside.clip(to: Self.bubble)
                inside.stroke(Self.bubble, with: .linearGradient(Self.edge, startPoint: top, endPoint: bottom), lineWidth: 7)
            }
            let eye = asin(140 / Self.radius)
            feature(-eye, pose.left, pose.leftHop, isEye: true, g)
            feature(eye, pose.right, pose.rightHop, isEye: true, g)
            feature(0, pose.nose, pose.noseHop, isEye: false, g)
        }
    }

    private func ring(_ age: Double, _ g: GraphicsContext) {
        var g = g
        let s = 1 + 0.42 * (1 - (1 - age) * (1 - age))
        g.translateBy(x: Self.center.x, y: Self.center.y)
        g.scaleBy(x: s, y: s)
        g.translateBy(x: -Self.center.x, y: -Self.center.y)
        g.opacity = 0.34 * pow(1 - age, 1.6) * Ease.inOut(age / 0.08)
        g.fill(Self.bubble, with: .color(Color(red: 0.24, green: 0.58, blue: 1)))
    }

    /// The face lies on a ball: what turns away becomes narrower, and the nose stands out a little.
    private func feature(_ angle: Double, _ height: Double, _ hop: Double, isEye: Bool, _ g: GraphicsContext) {
        let a = angle + pose.yaw, out = Self.radius * (isEye ? 1 : 1.05)
        let x = 512 + out * sin(a), y = 512 + out * sin(pose.pitch) + hop
        let w = 88 * (0.35 + 0.65 * cos(a) / cos(angle)), h = max(24, height) * (0.6 + 0.4 * cos(pose.pitch))
        let s = isEye ? pose.smile : 0
        guard s > 0.02 else {
            g.fill(Path(roundedRect: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h), cornerRadius: min(w, h) / 2), with: .color(.white))
            return
        }
        let rest = max(0, h - w) * (1 - Ease.inOut(s * 2)) / 2, end = y + 20 * s * s + rest, up = y - 36 * s * s - rest
        var arc = Path()
        arc.move(to: CGPoint(x: x - 46 * s, y: end))
        arc.addCurve(to: CGPoint(x: x + 46 * s, y: end), control1: CGPoint(x: x - 34 * s, y: up), control2: CGPoint(x: x + 34 * s, y: up))
        g.stroke(arc, with: .color(.white), style: StrokeStyle(lineWidth: w * (1 - 0.46 * s), lineCap: .round, lineJoin: .round))
    }

    /// A circle that runs out into one soft corner. The same numbers as in Tools/make-icon.swift.
    private static func outline() -> Path {
        let (c, r, k) = (center, radius, CGFloat(150))
        var p = Path()
        p.move(to: CGPoint(x: c.x - r, y: c.y))
        p.addArc(center: c, radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: c.x - r + k, y: c.y + r))
        p.addCurve(to: CGPoint(x: c.x - r, y: c.y + r - k), control1: CGPoint(x: c.x - r + k * 0.28, y: c.y + r), control2: CGPoint(x: c.x - r, y: c.y + r - k * 0.28))
        p.closeSubpath()
        return p
    }
}

/// Above the title of a screen on which there is nothing else.
struct MascotTitle: View {
    @Environment(\.verticalSizeClass) private var height
    let title: Text
    var mood = MascotMood.idle

    var body: some View {
        // Beside a keyboard on its side the words need the room.
        let isLow = height == .compact
        VStack(spacing: isLow ? Space.m : Space.xxl) {
            Mascot(mood: mood, size: isLow ? MascotSize.small : MascotSize.empty)
            title.font(.title3.bold())
        }
    }
}
