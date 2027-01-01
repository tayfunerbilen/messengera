import SwiftUI

/// A photo is moved and scaled below a round hole; what is seen in it becomes the picture of the chat.
struct RoundCrop: View {
    @Environment(\.dismiss) private var dismiss
    let onDone: (UIImage) -> Void
    @State private var scroll: CropScrollView

    init(image: UIImage, onDone: @escaping (UIImage) -> Void) {
        self.onDone = onDone
        _scroll = State(initialValue: CropScrollView(image: image))
    }

    var body: some View {
        ZStack {
            CropScroll(view: scroll)
                .accessibilityElement()
                .accessibilityLabel("Photo")
                .accessibilityAddTraits(.isImage)
            GeometryReader { g in
                let hole = CropScrollView.hole(in: g.size)
                Path { $0.addRect(CGRect(origin: .zero, size: g.size)); $0.addEllipse(in: hole) }
                    .fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
                Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1).frame(width: hole.width, height: hole.height).position(x: hole.midX, y: hole.midY)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .background(.black)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Choose") {
                    onDone(scroll.cropped())
                    dismiss()
                }
            }
            .buttonStyle(CropButtonStyle())
            .padding(.horizontal, Space.xl)
            .padding(.vertical, Space.m)
        }
        .preferredColorScheme(.dark)
    }
}

private struct CropButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.action).foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(minHeight: Hit.min)
            .floatingOverPhoto(in: .capsule)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.capsule)
    }
}

private struct CropScroll: UIViewRepresentable {
    let view: CropScrollView
    func makeUIView(context: Context) -> CropScrollView { view }
    func updateUIView(_ view: CropScrollView, context: Context) {}
}

/// The photo always covers the hole, so there is no part without a picture.
final class CropScrollView: UIScrollView, UIScrollViewDelegate {
    private let picture: UIImageView
    private var laidOut = CGSize.zero

    init(image: UIImage) {
        picture = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        alwaysBounceVertical = true
        alwaysBounceHorizontal = true
        addSubview(picture)
    }
    required init?(coder: NSCoder) { nil }

    /// Large, with room for the buttons below it.
    static func hole(in size: CGSize) -> CGRect {
        let side = max(1, min(size.width - 2 * Space.xl, size.height - 240, 480))
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = picture.bounds.size
        guard laidOut != bounds.size, bounds.width > 0, size.width > 0, size.height > 0 else { return }
        // After folding or turning, the same part stays in the hole.
        let kept = laidOut == .zero ? nil : visible
        laidOut = bounds.size
        let hole = Self.hole(in: bounds.size)
        contentInset = UIEdgeInsets(top: hole.minY, left: hole.minX, bottom: bounds.height - hole.maxY, right: bounds.width - hole.maxX)
        let least = hole.width / min(size.width, size.height)
        minimumZoomScale = least
        maximumZoomScale = least * 5
        let side = kept?.width ?? min(size.width, size.height)
        zoomScale = hole.width / side
        let origin = kept?.origin ?? CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
        contentOffset = CGPoint(x: origin.x * zoomScale - hole.minX, y: origin.y * zoomScale - hole.minY)
    }

    /// The part of the picture inside the hole, in the points of the picture.
    var visible: CGRect {
        let side = (bounds.width - contentInset.left - contentInset.right) / zoomScale
        return CGRect(x: (contentOffset.x + contentInset.left) / zoomScale, y: (contentOffset.y + contentInset.top) / zoomScale, width: side, height: side)
    }

    func cropped() -> UIImage {
        // It may still be bouncing back.
        let size = picture.bounds.size, seen = visible, side = min(seen.width, size.width, size.height)
        let x = min(max(0, seen.minX), size.width - side), y = min(max(0, seen.minY), size.height - side), scale = AvatarStore.side / side
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: AvatarStore.side, height: AvatarStore.side), format: format).image { _ in
            picture.image?.draw(in: CGRect(x: -x * scale, y: -y * scale, width: size.width * scale, height: size.height * scale))
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
}
