import SwiftUI

extension View {
    func deleteChatDialog(_ chat: Binding<ChatRow?>, delete: @escaping (ChatRow) -> Void) -> some View {
        confirmationDialog("Delete this chat?", isPresented: chat.isSet, titleVisibility: .visible, presenting: chat.wrappedValue) { row in
            Button("Delete chat", role: .destructive) { delete(row) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The messages will be deleted from this iPhone.")
        }
    }

    /// An empty name brings back the one of the session.
    func renameAlert(_ chat: Binding<ChatRow?>, rename: @escaping (ChatRow, String) -> Void) -> some View { modifier(RenameAlert(chat: chat, rename: rename)) }
}

private struct RenameAlert: ViewModifier {
    @Binding var chat: ChatRow?
    let rename: (ChatRow, String) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: chat?.id, initial: true) { if let chat { name = chat.name } }
            .alert("Rename", isPresented: $chat.isSet, presenting: chat) { row in
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") { rename(row, name) }
            }
    }
}

private extension Binding where Value == ChatRow? {
    var isSet: Binding<Bool> { Binding<Bool> { wrappedValue != nil } set: { if !$0 { wrappedValue = nil } } }
}

/// In the menu of a chat and in its info. Nil: it sounds again.
struct MuteMenu: View {
    let isMuted: Bool
    let set: (Date?) -> Void

    var body: some View {
        if isMuted {
            Button("Unmute", systemImage: "bell") { set(nil) }
        } else {
            Menu("Mute notifications", systemImage: "bell.slash") { MuteChoices(set: set) }
        }
    }
}

/// How long. Also for the action sheet of the swipe in the chat list.
struct MuteChoices: View {
    let set: (Date) -> Void

    var body: some View {
        Button("1 hour") { set(.now + 3600) }
        Button("8 hours") { set(.now + 8 * 3600) }
        Button("Always") { set(.distantFuture) }
    }
}
