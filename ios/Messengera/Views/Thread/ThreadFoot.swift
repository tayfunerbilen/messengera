import SwiftUI

/// Below the last message: that something is being written, what Claude does, and why a message waits. `ChatFoot` decides what stands here.
struct ThreadFoot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let thread: ThreadModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if thread.showsDots { TypingBubble().modifier(BubbleSide(isMine: false)).padding(.top, Space.l) }
            // The steps have it as their title.
            if let line = thread.line, thread.group == nil {
                Group { if case .working = thread.status.kind { WorkLine(text: ChatStatus.withoutNow(line)) } else { FootText(text: line).id(line) } }.transition(.opacity).padding(.top, Space.l)
            }
            if !thread.tasks.isEmpty { TasksView(tasks: thread.tasks, thread: thread).transition(.opacity).padding(.top, Space.l) }
            if let waiting = thread.waiting {
                WaitingRow(waiting: waiting, session: thread.id).transition(.opacity).padding(.top, thread.line == nil || !thread.tasks.isEmpty ? Space.l : Space.s)
            }
        }
        .animation(Motion.settle(reduceMotion), value: thread.showsDots)
        .animation(reduceMotion ? nil : .fade, value: thread.line)
        .animation(reduceMotion ? nil : .fade, value: thread.waiting)
        .animation(Motion.settle(reduceMotion), value: thread.tasks.map(\.id))
    }
}

private struct FootText: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.footnote).foregroundStyle(Color.meta)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.l)
    }
}

private struct WaitingRow: View {
    @Environment(AppModel.self) private var model
    let waiting: WaitingLine
    let session: String
    /// Kept while the dialog is open: the row may change below it.
    @State private var asked: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FootText(text: waiting.text)
            if let message = waiting.urgent {
                Button("Read it now") { asked = message }
                    .buttonStyle(.borderless).tint(.accentText).font(.footnote.weight(.semibold))
                    .frame(minHeight: Hit.min).padding(.horizontal, Space.l)
            }
        }
        .alert("Stop the current step?", isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }, presenting: asked) { message in
            Button("Stop and read") { model.readNow(message, in: session) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Claude drops what it's doing and reads your message first. A running command keeps going in the background.")
        }
        #if DEBUG
        .onAppear { if Demo.screen == "wait-hurry-dialog" { asked = waiting.urgent } }
        #endif
    }
}

/// Stands where the message field would be when nothing can be sent.
struct ClosedBar: View {
    let text: String
    let isRefused: Bool

    var body: some View {
        VStack(spacing: Space.m) {
            Text(verbatim: text).font(.rowText).foregroundStyle(Color.meta).multilineTextAlignment(.center)
            if isRefused { ReconnectButton().font(.action).frame(minHeight: Hit.min) }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Space.xl).padding(.vertical, Space.l)
        .floating(in: .rect(cornerRadius: Radius.field, style: .continuous))
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
    }
}

/// What VoiceOver tells by itself: that an answer begins, that the user is needed, and that a message did not get through. Never single steps.
struct Announcing: ViewModifier {
    let thread: ThreadModel

    func body(content: Content) -> some View {
        content
            .onChange(of: thread.status.kind) { if thread.status.kind == .writing { say(String(localized: "typing")) } else if thread.status.needsUser { say(thread.status.line(now: .now) ?? thread.bar ?? thread.status.header) } }
            .onChange(of: thread.items) { old, new in
                let known = Set(old.lazy.filter { $0.tick == .failed }.map(\.id))
                for item in new where item.tick == .failed && !known.contains(item.id) {
                    if case .message(let m, _) = item.kind { say(MessageFailure(m).title) }
                }
            }
    }

    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }
}
