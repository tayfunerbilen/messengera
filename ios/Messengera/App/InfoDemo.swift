#if DEBUG
import EraCore
import SwiftUI

/// The info of a chat by itself, as the chat and the call list open it: `-demo info`, `info-<edit|emoji|crop|pins|photos|calls|files|all-files|git|git-changes|project…>`.
struct InfoDemo: View {
    static var isOn: Bool { Demo.screen?.hasPrefix("info") == true }
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Color.canvas.navigationDestination(isPresented: .constant(true)) { if let chat = model.chat { page(model.store.thread(chat)) } }
        }
    }

    @ViewBuilder private func page(_ thread: ThreadModel) -> some View {
        switch Demo.screen {
        case "info-pins": AllPinsView(thread: thread) { _ in }
        case "info-photos": ChatMediaView(thread: thread)
        case "info-git-changes": GitChangesView(session: thread.id)
        case "info-git-file": GitFileView(path: tx("src/pages/refund.ts", tr: "src/pages/iade.ts"), session: thread.id)
        case let s? where s.hasPrefix("info-project"): ProjectFilesView(session: thread.id)
        case "info-all-files": ChatMediaView(thread: thread, page: .files)
        default: ChatInfoView(session: thread.id, showsMessage: Demo.screen == "info-calls")
        }
    }

    /// Enough for the pages behind its rows.
    static func fill(_ model: AppModel, _ chat: String) {
        let texts = [tx("I compressed the images. The page now loads in 1.2 seconds.", tr: "Görselleri sıkıştırdım, sayfa artık 1,2 saniyede açılıyor."), tx("Use the white version of the logo.", tr: "Logo için beyaz sürümü kullan."), tx("The contact page has a new address.", tr: "İletişim sayfasının adresi değişti."), tx("We go live on Friday morning.", tr: "Yayın cuma sabahı.")]
        model.store.update { s in
            for (i, t) in texts.enumerated() {
                let photos = (0..<4).map { n in
                    Attachment(id: "00000000-0000-4000-8000-000000001\(i)\(n)\((i + n) % 3 + 1)", number: n + 1, name: tx("draft.png", tr: "taslak.png"), mime: "image/png", size: 1, width: 1200, height: 900)
                }
                s.add(ChatMessage(id: "i\(i)", sessionId: chat, author: i == 1 ? .user : .agent, text: t, attachments: photos, delivery: .delivered, createdAt: .now - Int64(9 - i) * 3_600_000))
            }
        }
        for i in texts.indices { model.setPinned(true, message: "i\(i)", in: chat) }
    }
}
#endif
