import SwiftUI

/// The round picture of a chat: the photo, else the emoji, else the initials.
struct Avatar: View {
    enum Presence { case online, offline }

    let id: String
    let name: String
    /// Nil: the one the user chose for this chat.
    var look: ChatAvatar?
    var size: CGFloat = AvatarSize.row
    /// Nil: no dot. While the Mac cannot be reached nothing counts as online.
    var presence: Presence?
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let look = look ?? model?.store.avatars[id]
        AvatarFace(name: name, photo: look?.photo.flatMap { model?.avatars.image($0) }, emoji: look?.emoji, color: AvatarColor.of(id, look: look), size: size)
            // A hole and no ring, so that the row behind it may have any colour.
            .clipShape(AvatarOutline(dot: presence == nil ? nil : size * Self.dot))
            .overlay {
                if let presence {
                    PresenceDot(isOnline: presence == .online && model?.link.problem == nil, size: size * Self.dot)
                        .position(AvatarOutline.dotCenter(in: size))
                }
            }
            .accessibilityHidden(true)
    }

    private static let dot: CGFloat = 0.27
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

/// A circle, with room for the dot at the bottom right.
private struct AvatarOutline: Shape {
    let dot: CGFloat?
    static let gap: CGFloat = 2.5

    /// On the circle, at 45 degrees.
    static func dotCenter(in size: CGFloat) -> CGPoint {
        let at = size / 2 * (1 + 0.5.squareRoot())
        return CGPoint(x: at, y: at)
    }

    func path(in r: CGRect) -> Path {
        let circle = Path(ellipseIn: r)
        guard let dot else { return circle }
        let center = Self.dotCenter(in: r.width), radius = dot / 2 + Self.gap
        return circle.subtracting(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)))
    }
}

private struct PresenceDot: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differs
    let isOnline: Bool
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color.presence).opacity(isOnline ? 1 : 0)
            Circle().strokeBorder(Color.presenceOff, lineWidth: differs ? 2.5 : size / 2).opacity(isOnline ? 0 : 1)
        }
        .frame(width: size, height: size)
        .animation(.fade, value: isOnline)
    }
}
