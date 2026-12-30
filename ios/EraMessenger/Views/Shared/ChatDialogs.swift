import SwiftUI

extension View {
    func deleteChatDialog(_ chat: Binding<ChatRow?>, delete: @escaping (ChatRow) -> Void) -> some View {
        confirmationDialog("Sohbet silinsin mi?", isPresented: chat.isSet, titleVisibility: .visible, presenting: chat.wrappedValue) { row in
            Button("Sohbeti sil", role: .destructive) { delete(row) }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in
            Text("Mesajlar bu iPhone'dan silinir.")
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
            .alert("Adı değiştir", isPresented: $chat.isSet, presenting: chat) { row in
                TextField("Ad", text: $name)
                Button("Vazgeç", role: .cancel) {}
                Button("Kaydet") { rename(row, name) }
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
            Button("Sesi aç", systemImage: "bell") { set(nil) }
        } else {
            Menu("Sessize al", systemImage: "bell.slash") { MuteChoices(set: set) }
        }
    }
}

/// How long. Also for the action sheet of the swipe in the chat list.
struct MuteChoices: View {
    let set: (Date) -> Void

    var body: some View {
        Button("1 saat") { set(.now + 3600) }
        Button("8 saat") { set(.now + 8 * 3600) }
        Button("Her zaman") { set(.distantFuture) }
    }
}
