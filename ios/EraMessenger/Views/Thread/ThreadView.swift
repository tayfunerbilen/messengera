import EraCore
import SwiftUI

struct ThreadView: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadModel
    @Binding var isInfoShown: Bool

    var body: some View {
        MessageList(thread: thread)
            .background { Color.canvas.ignoresSafeArea() }
            .background { BackFromEdgeOnly() }
            .modifier(Writing(thread: thread))
            .navigationTitle(Text(verbatim: thread.name))
            .navigationBarTitleDisplayMode(.inline)
            .solidHeader()
            .toolbar {
                ToolbarItem(placement: .principal) { ThreadTitle(thread: thread) { isInfoShown = true } }
                callButton
            }
            .modifier(InfoPresentation(session: thread.id, isPresented: $isInfoShown))
            // A pinned message was chosen there, a notification was tapped, or "Mesaj" in a call.
            .onChange(of: model.chatRequests) { isInfoShown = false }
    }

    @ToolbarContentBuilder private var callButton: some ToolbarContent {
        let item = ToolbarItem(placement: .topBarTrailing) {
            // During a call it leads back to it, whichever chat is open.
            Button("Ara", systemImage: "phone") { model.call(thread.id) }.disabled(!thread.canCall && model.calls.call == nil)
        }
        if #available(iOS 27, *) { item.visibilityPriority(.high) } else { item }
    }
}

/// The composer below the messages, and the large microphone over both. Inside the bar it would blur the messages behind it.
private struct Writing: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let thread: ThreadModel
    @State private var hold = HoldToRecord()

    init(thread: ThreadModel) {
        self.thread = thread
        #if DEBUG
        if Demo.screen == "recording" {
            var held = HoldToRecord()
            held.down()
            _ = held.hold(at: CGSize(width: -24, height: 0))
            _hold = State(initialValue: held)
        }
        #endif
    }

    func body(content: Content) -> some View {
        content
            .modifier(ComposerBar { Composer(thread: thread, draft: model.store.draft(thread.id), hold: $hold) })
            .overlay(alignment: .bottomTrailing) {
                ZStack { if let drag = hold.drag { HeldMic(drag: drag) } }
                    .padding(.horizontal, Space.l).padding(.vertical, Space.m)
                    .animation(Motion.quick(reduceMotion), value: hold.drag == nil)
            }
    }
}

/// Beside the chat there is room for a sheet; on a narrow window it is the next page.
private struct InfoPresentation: ViewModifier {
    @Environment(\.horizontalSizeClass) private var width
    let session: String
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .navigationDestination(isPresented: isPresented(on: .compact)) { ChatInfoView(session: session).toolbar(.hidden, for: .tabBar) }
            .sheet(isPresented: isPresented(on: .regular)) { NavigationStack { ChatInfoView(session: session, isSheet: true) } }
    }

    private func isPresented(on size: UserInterfaceSizeClass) -> Binding<Bool> {
        Binding { isPresented && (width == .compact) == (size == .compact) } set: { isPresented = $0 }
    }
}

/// Who it is and whether they can be reached. Opens the chat info.
private struct ThreadTitle: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                Avatar(id: thread.id, name: thread.name, size: AvatarSize.header)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: thread.name).font(.header).foregroundStyle(Color(.label)).lineLimit(1)
                    Text(verbatim: model.status(of: thread)).font(.headerStatus).foregroundStyle(Color.meta).lineLimit(1)
                }
            }
            .frame(minHeight: Hit.min)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: thread.name))
        .accessibilityValue(Text(verbatim: model.status(of: thread)))
        .accessibilityAddTraits(.isButton)
        .accessibilityShowsLargeContentViewer { Text(verbatim: thread.name) }
    }
}
