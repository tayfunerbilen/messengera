import EraCore
import SwiftUI

/// What the Mac shows live. Beside the buttons nothing of it is covered; without them it fills the window.
struct LivePicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let player: LivePlayer
    let isFull: Bool
    let onTap: () -> Void
    /// Of the place that waits for the first picture: a phone is what is shown most.
    private static let phone = CGSize(width: 9, height: 19.5)

    var body: some View {
        ZStack {
            LiveScreen(player: player).opacity(player.size == nil ? 0 : 1)
            if player.size == nil {
                LiveLoading(name: player.source?.name).transition(.opacity)
            } else if player.isStill {
                LiveStill().transition(.opacity)
            }
        }
        .aspectRatio(player.size ?? Self.phone, contentMode: .fit)
        .clipShape(LiveShape(rounding: isFull ? 0 : 1))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .onTapGesture(perform: onTap)
        .animation(Motion.settle(reduceMotion), value: player.size)
        .animation(.fade, value: player.isStill)
        .accessibilityElement()
        .accessibilityLabel(player.source.map { Text("Live picture: \($0.name)") } ?? Text("Live picture"))
        .accessibilityValue(player.size == nil ? Text("Opening…") : player.isStill ? Text("Picture is not moving") : Text(verbatim: ""))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The corners of a small phone, and smaller ones for a picture that lies on its side.
private struct LiveShape: Shape {
    /// From 0 to 1, so that the corners go while the picture grows.
    var rounding: CGFloat
    var animatableData: CGFloat { get { rounding } set { rounding = newValue } }

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(Radius.card, min(rect.width, rect.height) * 0.09) * rounding, style: .continuous)
    }
}

private struct LiveLoading: View {
    let name: String?

    var body: some View {
        Color.white.opacity(0.07).overlay {
            VStack(spacing: Space.l) {
                ProgressView().controlSize(.large)
                (name.map { Text("Opening \($0)…") } ?? Text("Opening the picture…")).font(.subheadline).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
            }
            .padding(Space.l)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }
}

/// The last picture stays below it, darker, so that nobody takes it for the present.
private struct LiveStill: View {
    var body: some View {
        Color.black.opacity(0.5).overlay {
            Label("Picture is not moving", systemImage: "pause.fill")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
                .floatingOverPhoto(in: .capsule)
                .padding(Space.l)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }
}
