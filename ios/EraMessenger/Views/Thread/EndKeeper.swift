import SwiftUI
import UIKit

/// Holds the list at its very end while a chat opens.
/// SwiftUI goes to the end before the page knows its bars, and corrects that some frames later: the messages would slide in too high and then jump.
/// This corrects it in the same moment, before anything is drawn.
struct EndKeeper: UIViewRepresentable {
    let isOn: Bool
    /// Older entries that are not there yet. When some of them come, they move everything down, and the list goes along.
    let hidden: Int

    func makeUIView(context: Context) -> Keeper { Keeper() }

    func updateUIView(_ view: Keeper, context: Context) {
        view.isOn = isOn
        view.expect(hidden)
        view.keep()
    }

    final class Keeper: UIView {
        fileprivate var isOn = true
        private var older: Int?
        /// How far the list was from its end before older entries came.
        private var distance: CGFloat?
        private weak var list: UIScrollView?
        private var watches: [NSKeyValueObservation] = []

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watches = []
            guard window != nil else { return }
            list = sequence(first: self as UIView, next: \.superview).lazy.compactMap { $0 as? UIScrollView }.first
            guard let list else { return }
            // Bars change the offset or the size of what is seen, so these two tell of everything.
            watches = [
                list.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.keep() } },
                list.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.keep(); self?.goAlong() } },
            ]
            keep()
        }

        fileprivate func expect(_ new: Int) {
            if let older, new < older, !isOn, let list { distance = list.contentSize.height - list.contentOffset.y }
            older = new
        }

        private func goAlong() {
            guard let list, let distance else { return }
            self.distance = nil
            let y = list.contentSize.height - distance
            if abs(list.contentOffset.y - y) > 0.5 { list.contentOffset.y = y }
        }

        fileprivate func keep() {
            guard isOn, let list, !list.isTracking, !list.isDecelerating else { return }
            let space = list.adjustedContentInset, end = list.contentSize.height + space.bottom - list.bounds.height
            // What fits on the screen has no end to go to.
            guard end > -space.top, abs(list.contentOffset.y - end) > 0.5 else { return }
            list.contentOffset.y = end
        }
    }
}
