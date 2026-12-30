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

/// Finds the list behind a SwiftUI `List`.
struct Marker: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ view: UIView, context: Context) {}
}

extension UIView {
    // Loops: `lazy.compactMap` looks into a view twice, so the time doubles with every level, up to a second.
    var nearestList: UICollectionView? {
        for view in sequence(first: self, next: \.superview) { if let list = view.listInside { return list } }
        return nil
    }
    private var listInside: UICollectionView? {
        if let list = self as? UICollectionView { return list }
        for view in subviews { if let list = view.listInside { return list } }
        return nil
    }
}

extension UICollectionView {
    /// How far a swipe has pushed its row to the side.
    var swipedAside: Double { visibleCells.first { $0.configurationState.isSwiped }.map { Double($0.frame.minX) } ?? 0 }
}
