import SwiftUI

/// The round picture of a chat: the photo, else the emoji, else the initials.
struct Avatar: View {
    enum Presence: Sendable { case online, working, offline }

    let id: String
    let name: String
    /// Nil: the one the user chose for this chat.
    var look: ChatAvatar?
    var size: CGFloat = AvatarSize.row
    /// Nil: no dot. While the Mac cannot be reached nothing counts as online.
    var presence: Presence?
    /// An orange question mark at the top: something waits for the user.
    var isAsking = false
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let look = look ?? model?.store.avatars[id]
        AvatarFace(name: name, photo: look?.photo.flatMap { model?.avatars.image($0) }, emoji: look?.emoji, color: AvatarColor.of(id, look: look), size: size)
            // A hole and no ring, so that the row behind it may have any colour.
            .clipShape(AvatarOutline(dot: presence == nil ? nil : dot, mark: isAsking ? mark : nil))
            .overlay {
                if let presence {
                    PresenceDot(presence: model?.link.problem == nil ? presence : .offline, size: dot)
                        .position(AvatarOutline.dotCenter(in: size))
                }
            }
            .overlay {
                if isAsking {
                    Image(systemName: "questionmark").font(.system(size: mark * 0.62, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        .frame(width: mark, height: mark)
                        .background(Color.asked, in: .circle)
                        .position(AvatarOutline.markCenter(in: size))
                }
            }
            .accessibilityHidden(true)
    }

    /// On a small avatar large enough to see the ring turn.
    private var mark: CGFloat { max(size * 0.36, 16) }
    private var dot: CGFloat { max(size * 0.27, 12) }
}

private struct AvatarFace: View {
    let name: String
    let photo: UIImage?
    let emoji: String?
    let color: Color
    let size: CGFloat

    var body: some View {
        ZStack {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
            } else {
                color
                if let emoji, !emoji.isEmpty {
                    Text(verbatim: emoji).font(.system(size: size * 0.55))
                } else {
                    Text(verbatim: Initials.of(name)).font(.system(size: size * 0.4, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// A circle, with room for the dot at the bottom right and the question mark at the top right.
private struct AvatarOutline: Shape {
    let dot: CGFloat?
    var mark: CGFloat?
    static let gap: CGFloat = 2.5

    /// On the circle, at 45 degrees.
    static func dotCenter(in size: CGFloat) -> CGPoint {
        let at = size / 2 * (1 + 0.5.squareRoot())
        return CGPoint(x: at, y: at)
    }

    static func markCenter(in size: CGFloat) -> CGPoint {
        let c = dotCenter(in: size)
        return CGPoint(x: c.x, y: size - c.y)
    }

    func path(in r: CGRect) -> Path {
        var out = Path(ellipseIn: r)
        for (size, center) in [(dot, Self.dotCenter(in: r.width)), (mark, Self.markCenter(in: r.width))] {
            guard let size else { continue }
            let radius = size / 2 + Self.gap
            out = out.subtracting(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)))
        }
        return out
    }
}

private struct PresenceDot: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differs
    let presence: Avatar.Presence
    let size: CGFloat

    var body: some View {
        let isOnline = presence == .online
        ZStack {
            if presence == .working { WorkingRing(size: size).transition(.opacity) }
            Circle().fill(Color.presence).opacity(isOnline ? 1 : 0)
            Circle().strokeBorder(Color.presenceOff, lineWidth: differs ? 2.5 : size / 2).opacity(presence == .offline ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(.fade, value: presence)
    }
}

/// Claude works there. With Reduce Motion it breathes in place of turning.
private struct WorkingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat
    @State private var isMoving = false

    var body: some View {
        let width = max(2, size * 0.18)
        ZStack {
            Circle().strokeBorder(Color.presence.opacity(0.25), lineWidth: width)
            Circle().inset(by: width / 2).trim(from: 0, to: 0.32).stroke(Color.presence, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(isMoving && !reduceMotion ? 360 : 0))
                .opacity(isMoving && reduceMotion ? 0.35 : 1)
                .animation(.linear(duration: 0.9).repeatForever(autoreverses: reduceMotion), value: isMoving)
        }
        .frame(width: size, height: size)
        .onAppear { isMoving = true }
    }
}
