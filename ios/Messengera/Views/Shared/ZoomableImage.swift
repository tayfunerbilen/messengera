import SwiftUI

/// UIScrollView still gives the best pinch, pan and bounce for pictures.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var onTap: () -> Void = {}

    func makeUIView(context: Context) -> ZoomView { ZoomView(image: image) }
    func updateUIView(_ view: ZoomView, context: Context) {
        view.show(image)
        view.onTap = onTap
    }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        private let picture = UIImageView()
        private var fittedSize = CGSize.zero
        var onTap: () -> Void = {}

        init(image: UIImage) {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 6
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            addSubview(picture)
            show(image)
            let twice = UITapGestureRecognizer(target: self, action: #selector(doubleTapped)), once = UITapGestureRecognizer(target: self, action: #selector(tapped))
            twice.numberOfTapsRequired = 2
            once.require(toFail: twice)
            addGestureRecognizer(twice)
            addGestureRecognizer(once)
        }
        required init?(coder: NSCoder) { nil }

        func show(_ image: UIImage) {
            guard picture.image !== image else { return }
            picture.image = image
            fittedSize = .zero
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if fittedSize != bounds.size, let size = picture.image?.size, size.width > 0, size.height > 0, bounds.width > 0 {
                fittedSize = bounds.size
                zoomScale = 1
                let s = min(bounds.width / size.width, bounds.height / size.height)
                picture.frame = CGRect(x: 0, y: 0, width: size.width * s, height: size.height * s)
                contentSize = picture.frame.size
            }
            picture.center = CGPoint(x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        @objc private func tapped() { onTap() }

        @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
            if zoomScale > 1 { return setZoomScale(1, animated: true) }
            let p = g.location(in: picture), side = picture.bounds.width / 3
            zoom(to: CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side), animated: true)
        }
    }
}
