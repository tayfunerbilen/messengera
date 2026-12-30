import SwiftUI

extension View {
    /// A tap on the tab that is already open leads back to the first row.
    func scrollsToTop(_ tab: Tab) -> some View { modifier(ScrollsToTop(tab: tab)) }
}

/// Through UIKit: `ScrollViewReader` does not move this list on iOS 26.
private struct ScrollsToTop: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tab: Tab
    @State private var marker = UIView()

    func body(content: Content) -> some View {
        content
            .background { Marker(view: marker).accessibilityHidden(true) }
            .onChange(of: model.tabTaps) {
                guard model.tab == tab, let list = marker.nearestList else { return }
                list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: !reduceMotion)
            }
    }
}

private struct Marker: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ view: UIView, context: Context) {}
}

private extension UIView {
    var nearestList: UICollectionView? { sequence(first: self, next: \.superview).lazy.compactMap(\.listInside).first }
    var listInside: UICollectionView? { self as? UICollectionView ?? subviews.lazy.compactMap(\.listInside).first }
}
