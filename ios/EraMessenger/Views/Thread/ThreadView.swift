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
            .threadHeader(thread) { isInfoShown = true }
            .modifier(InfoPresentation(session: thread.id, isPresented: $isInfoShown))
            // A pinned message was chosen there, a notification was tapped, or "Mesaj" in a call.
            .onChange(of: model.chatRequests) { isInfoShown = false }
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
            .modifier(ComposerBar {
                if let bar = thread.bar {
                    ClosedBar(text: bar, isRefused: thread.status.kind == .refused)
                } else {
                    Composer(thread: thread, draft: model.store.draft(thread.id), hold: $hold)
                }
            })
            .onChange(of: thread.bar == nil) {
                guard thread.bar != nil else { return }
                // What was said until now waits for the field to come back.
                hold = HoldToRecord()
                model.recorder.interrupt()
            }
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
