import SwiftUI

/// The mark of the app, as in its icon.
struct AppMark: View {
    var side: CGFloat = 96

    var body: some View {
        MarkShape().fill(.white, style: FillStyle(eoFill: true))
            .frame(width: side, height: side)
            .background(Self.ground, in: .rect(cornerRadius: side * 0.225, style: .continuous))
            .accessibilityHidden(true)
    }

    /// The colours of AppIcon.icon.
    private static let ground = LinearGradient(colors: [Color(red: 0.0549, green: 0.56863, blue: 0.49804), Color(red: 0.02353, green: 0.36078, blue: 0.31373)], startPoint: .top, endPoint: .bottom)
}

/// A speech bubble with a voice waveform cut out of it. The same numbers as in Tools/make-icon.swift, where y counts from the bottom.
private struct MarkShape: Shape {
    func path(in r: CGRect) -> Path {
        let body = CGRect(x: 0.19, y: 0.30, width: 0.62, height: 0.47)
        var tail = Path()
        tail.move(to: CGPoint(x: 0.30, y: 0.36))
        tail.addCurve(to: CGPoint(x: 0.255, y: 0.195), control1: CGPoint(x: 0.305, y: 0.28), control2: CGPoint(x: 0.29, y: 0.23))
        tail.addCurve(to: CGPoint(x: 0.50, y: 0.31), control1: CGPoint(x: 0.36, y: 0.20), control2: CGPoint(x: 0.44, y: 0.25))
        tail.closeSubpath()
        var bars = Path()
        for (i, height) in [0.10, 0.22, 0.29, 0.17, 0.08].enumerated() {
            bars.addRoundedRect(in: CGRect(x: 0.296 + Double(i) * 0.09, y: body.midY - height / 2, width: 0.048, height: height), cornerSize: CGSize(width: 0.024, height: 0.024))
        }
        return Path(roundedRect: body, cornerRadius: 0.17, style: .circular).union(tail).subtracting(bars)
            .applying(CGAffineTransform(a: r.width, b: 0, c: 0, d: -r.height, tx: r.minX, ty: r.maxY))
    }
}
