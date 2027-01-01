import EraCore
import SwiftUI

extension View {
    /// The header of a chat: who it is on the left, the calls on the right, and the messages run beneath both.
    func threadHeader(_ thread: ThreadModel, onInfo: @escaping () -> Void) -> some View { modifier(ThreadHeader(thread: thread, onInfo: onInfo)) }
}

private struct ThreadHeader: ViewModifier {
    let thread: ThreadModel
    let onInfo: () -> Void
    /// For the capsule, beside the buttons of the bar.
    @State private var room: CGFloat = 220

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { g in
                // A folded iPhone Duo has the way back in the strip at its side.
                let hasBack = g.safeAreaInsets.leading == g.safeAreaInsets.trailing
                return max(120, g.size.width - (hasBack ? 204 : 140))
            } action: { room = $0 }
            .navigationTitle(Text(verbatim: thread.name))
            .navigationBarTitleDisplayMode(.inline)
            .modifier(NoTitle())
            .toolbar { items }
            .modifier(HeaderEdge())
    }

    @ToolbarContentBuilder private var items: some ToolbarContent {
        let title = ToolbarItem(placement: .topBarLeading) { AtMost(width: room) { ThreadTitle(thread: thread, action: onInfo) } }
        if #available(iOS 27, *) {
            title.sharedBackgroundVisibility(.hidden)
            // Never in a menu, however long the name is.
            ToolbarItem(placement: .topBarPinnedTrailing) { CallButtons(thread: thread) }.sharedBackgroundVisibility(.hidden)
        } else if #available(iOS 26, *) {
            title.sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) { CallButtons(thread: thread) }.sharedBackgroundVisibility(.hidden)
        } else {
            title
            ToolbarItem(placement: .topBarTrailing) { CallButtons(thread: thread) }
        }
    }
}

/// As wide as it likes to be, up to a limit. The bar itself would press the name together until nothing of it is left.
private struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        return view.sizeThatFits(.init(width: min(width, view.sizeThatFits(.unspecified).width), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The capsule says the name already.
private struct NoTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.toolbar(removing: .title) } else { content.toolbar { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) } } }
    }
}

/// Before iOS 26 a bar of thin material stands behind the header.
private struct HeaderEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27, *) {
            // A new message scrolls the chat too, and must not take the header away.
            content.scrollEdgeEffectStyle(.soft, for: .top).toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else if #available(iOS 26, *) { content.scrollEdgeEffectStyle(.soft, for: .top) } else { content.toolbarBackground(.visible, for: .navigationBar) }
    }
}

/// Who it is and whether they can be reached. Opens the chat info.
private struct ThreadTitle: View {
    let thread: ThreadModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                Avatar(id: thread.id, name: thread.name, size: AvatarSize.header, presence: thread.status.presence)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: thread.name).font(.header).foregroundStyle(Color(.label))
                    // Without a connection it may be long out of date.
                    let word = thread.status.word, git = thread.status.isOnline ? thread.git : nil
                    if word != nil || git != nil {
                        HStack(spacing: Space.s) {
                            if let word { Text(verbatim: git == nil ? word : word + " ·").contentTransition(.opacity).layoutPriority(1) }
                            if let git { GitGlance(git: git) }
                        }
                        .font(.headerStatus).foregroundStyle(Color.meta)
                        .transition(.opacity)
                    }
                }
                .lineLimit(1)
            }
            .padding(.leading, Space.s).padding(.trailing, Space.xl)
            .frame(minHeight: Hit.min)
            .floating(in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .animation(.fade, value: thread.status.header)
        .animation(.fade, value: thread.git)
        // The bar does not grow.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: thread.name))
        .accessibilityValue(Text(verbatim: [thread.status.header, thread.git?.spoken].compactMap(\.self).joined(separator: ", ")))
        .accessibilityAddTraits(.isButton)
        .accessibilityShowsLargeContentViewer { Text(verbatim: thread.name) }
    }
}

private struct CallButtons: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadModel

    var body: some View {
        HStack(spacing: Space.s) {
            button("Video call", "video", isVideo: true)
            button("Call", "phone", isVideo: false)
        }
    }

    /// During a call it leads back to it, whichever chat is open.
    private func button(_ title: LocalizedStringKey, _ symbol: String, isVideo: Bool) -> some View {
        Button { model.call(thread.id, isVideo: isVideo) } label: { ComposerSymbol(name: symbol).foregroundStyle(Color.accentColor) }
            .buttonStyle(.plain)
            .disabled(!thread.canCall && model.calls.call == nil)
            .accessibilityLabel(title)
            .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}
