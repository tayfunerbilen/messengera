import SwiftUI

extension View {
    /// The large title of a tab, in the same place on all three. Since iOS 26 it stands in the bar, next to the buttons:
    /// above a search field that always stays the other one opens small and centred.
    func tabTitle(_ title: LocalizedStringKey) -> some View { modifier(TabTitle(title: title)) }

    /// The sides are the system's: wider on an iPhone Duo, in line with the title and the search field.
    @ViewBuilder func rowInsets(vertical: CGFloat) -> some View {
        if #available(iOS 26, *) {
            listRowInsets(.vertical, vertical)
        } else {
            listRowInsets(.init(top: vertical, leading: Space.xl, bottom: vertical, trailing: Space.xl))
        }
    }
}

extension View {
    /// Behind the cards of a list: the same as behind the messages.
    func onCanvas() -> some View { scrollContentBackground(.hidden).background { Color.canvas.ignoresSafeArea() } }
}

private struct TabTitle: ViewModifier {
    let title: LocalizedStringKey
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        let titled = content.navigationTitle(title)
        if #available(iOS 26, *) {
            // With the soft edge names show through the small title; the hard one draws a line, also when nothing is under it.
            titled.toolbarTitleDisplayMode(.inlineLarge)
                .scrollEdgeEffectStyle(isScrolled ? .hard : .soft, for: .top)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { isScrolled = $1 }
        } else {
            titled.navigationBarTitleDisplayMode(.large)
        }
    }
}
