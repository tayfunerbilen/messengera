#if DEBUG
import EraCore
import SwiftUI

/// Every shared part in every state. `-demo parts` shows all of them below each other, `-demo parts-<section>` only one section:
/// avatars, small, buttons, call, chat, pinned, photo, header, emoji, rename, delete.
struct PartsDemo: View {
    static var section: String? { Demo.screen.flatMap { $0.hasPrefix("parts") ? String($0.dropFirst(6)) : nil } }

    var body: some View {
        switch Self.section {
        case "header": HeaderPart()
        case "emoji": EmojiPart()
        case "rename", "delete": DialogPart()
        default:
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    part("avatars") { AvatarParts() }
                    part("small") { SmallParts() }
                    part("buttons") { ButtonParts() }
                    part("call") { CallParts() }
                    part("chat") { ChatParts() }
                    part("pinned") { PinnedParts() }
                    part("photo") { PhotoParts() }
                }
                .padding(Space.l)
            }
            .background(Color.canvas)
        }
    }

    @ViewBuilder private func part(_ name: String, @ViewBuilder content: () -> some View) -> some View {
        if Self.section == "" || Self.section == name { content() }
    }
}

private struct AvatarParts: View {
    @Environment(AppModel.self) private var model
    @State private var photo: String?
    private let names = [tx("Homepage redesign", tr: "Ana sayfa yenileme"), tx("Billing", tr: "Fatura servisi"), tx("Weather", tr: "Kargo"), tx("Blog posts", tr: "Blog yazıları"), tx("icon grid", tr: "ızgara işleri"), tx("Catalog 4", tr: "Katalog 4"), tx("Backup", tr: "Yedek"), "🔥"]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))], spacing: Space.l) {
                ForEach(AvatarColor.all.indices, id: \.self) { i in
                    Avatar(id: "", name: names[i], look: ChatAvatar(color: i), presence: i % 2 == 0 ? .online : .offline)
                }
                ForEach(["🦊", "❤️", "🇹🇷", "👩🏽‍💻"], id: \.self) { Avatar(id: $0, name: "", look: ChatAvatar(emoji: $0, color: 1), presence: .online) }
                Avatar(id: "a", name: tx("Photo", tr: "Fotoğraf"), look: ChatAvatar(photo: photo), presence: .offline)
                Avatar(id: "a", name: tx("Missing photo", tr: "Kayıp foto"), look: ChatAvatar(photo: "yok.jpg", emoji: "🐙"), presence: .online)
                Avatar(id: "b", name: tx("Selected row", tr: "Seçili satır"), presence: .online).padding(6).background(Color(.tertiarySystemFill))
                Avatar(id: "b", name: tx("Selected row", tr: "Seçili satır"), presence: .offline).padding(6).background(Color.card)
            }
            HStack(spacing: Space.l) {
                Avatar(id: "c", name: tx("Weather alerts", tr: "Kargo takip"), size: AvatarSize.header)
                Avatar(id: "c", name: tx("Weather alerts", tr: "Kargo takip"), size: AvatarSize.call, presence: .online)
                Avatar(id: "c", name: tx("Weather alerts", tr: "Kargo takip"), look: ChatAvatar(photo: photo), size: AvatarSize.info)
                Avatar(id: "c", name: tx("Weather alerts", tr: "Kargo takip"), look: ChatAvatar(emoji: "🚚"), size: AvatarSize.info)
            }
        }
        .task { photo = Demo.picture().flatMap(model.avatars.save) }
    }
}

private struct SmallParts: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.l) { ForEach([0, 1, 12, 120], id: \.self) { UnreadBadge(count: $0) } }
            ForEach([ConnectionProblem.connecting, .macOffline, .noNetwork], id: \.self) { ConnectionLine(problem: $0) }
            FloatingGroup {
                HStack(spacing: Space.m) {
                    Image(systemName: "plus").frame(width: 44, height: 44).floating(in: .circle)
                    Text(tx("Message", tr: "Mesaj")).foregroundStyle(Color.meta).padding(.horizontal, Space.xl).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .floating(in: .rect(cornerRadius: Radius.field, style: .continuous))
                    Image(systemName: "mic.fill").frame(width: 44, height: 44).floating(in: .circle)
                }
            }
            HStack(spacing: Space.xxl) {
                ForEach([0, 3, 120], id: \.self) { DownButton(unread: $0) {} }
                Menu(tx("Mute", tr: "Sessiz")) { MuteMenu(isMuted: false) { _ in } }
                Menu(tx("Unmute", tr: "Sesi aç")) { MuteMenu(isMuted: true) { _ in } }
            }
            HStack(spacing: Space.l) {
                ForEach(Tick.allCases, id: \.self) { Ticks(tick: $0) }
                Image(systemName: Biometry.symbol)
                Text(verbatim: Biometry.name)
            }
            .font(.footer).foregroundStyle(Color.meta)
        }
        .padding(.vertical, Space.s)
    }
}

private enum Sample {
    static func request(_ risk: Risk = .medium, yes: String? = nil) -> EraRequest {
        EraRequest(id: "p", sessionId: "s", sessionName: "Site", kind: .call, risk: risk, title: "", summary: "", prompt: "", yesLabel: yes, expiresAt: .max)
    }
    static let choices = [Choice(id: "1", label: tx("1. Minimal", tr: "1. Sade"), detail: tx("Lots of space, small picture", tr: "Bol boşluk, küçük görsel")), Choice(id: "2", label: tx("2. Big picture", tr: "2. Büyük görselli")),
                          Choice(id: "3", label: tx("The third choice has a long name, so it takes up two lines", tr: "Üçüncü seçeneğin adı uzun olduğu için iki satıra yayılıyor"), detail: tx("Dark background, light text", tr: "Koyu zemin, açık yazı"))]
}

private struct ButtonParts: View {
    var body: some View {
        VStack(spacing: Space.l) {
            Buttons(surface: .chat)
        }
        .padding(.trailing, 48)
    }
}

private struct CallParts: View {
    var body: some View {
        VStack(spacing: Space.l) { Buttons(surface: .call) }
            .padding(Space.xl)
            .background(.white.opacity(0.12), in: .rect(cornerRadius: Radius.card, style: .continuous))
            .padding(Space.l)
            .background(LinearGradient(colors: [AvatarColor.all[1], .black], startPoint: .top, endPoint: .bottom).opacity(0.9).background(.black))
            .environment(\.colorScheme, .dark)
    }
}

private struct Buttons: View {
    let surface: AnswerButtons.Surface

    var body: some View {
        AnswerButtons(request: Sample.request(), surface: surface) {} onNo: {}
        AnswerButtons(request: Sample.request(yes: tx("Yes, send it", tr: "Evet, gönder")), surface: surface) {} onNo: {}
        AnswerButtons(request: Sample.request(.high), surface: surface) {} onNo: {}
        AnswerButtons(request: Sample.request(yes: tx("Yes, send it to all three", tr: "Evet, üç kişiye de gönder")), surface: surface) {} onNo: {}
        AnswerButtons(request: Sample.request(yes: tx("Yes, send it", tr: "Evet, gönder")), surface: surface, sending: true) {} onNo: {}.disabled(true)
        AnswerButtons(request: Sample.request(.high), surface: surface, sending: false) {} onNo: {}.disabled(true)
        ChoiceButtons(choices: Sample.choices, surface: surface) { _ in }
        ChoiceButtons(choices: Array(Sample.choices.prefix(2)), surface: surface, sending: "2") { _ in }.disabled(true)
        Button(tx("Send", tr: "Gönder")) {}.buttonStyle(.decision(.primary, on: surface)).disabled(true)
    }
}

private struct ChatParts: View {
    @State private var hasQuote = true

    var body: some View {
        let own = Quote(messageId: "1", author: .user, text: tx("Don't touch any table before there's a backup.", tr: "Yedeği almadan hiçbir tabloya dokunma.")), photo = Quote(messageId: "2", author: .agent, text: tx("3 photos", tr: "3 fotoğraf"))
        let long = Quote(messageId: "3", author: .agent, text: tx("The backup is done and I tested restoring it: 48,210 records, no differences. Next step is deleting the old table, and for that I need your okay.", tr: "Yedek tamamlandı ve geri yükleme denendi: 48.210 kayıt, fark yok. Sıradaki adım eski tabloyu silmek, bunun için de senden onay almam gerekiyor."))
        VStack(spacing: Space.l) {
            DayLabel(day: .now)
            DayLabel(day: .now - 40 * 86_400)
            UnreadDivider(count: 1)
            UnreadDivider(count: 23)
            CenterLabel(text: tx("You declined the call. No calls for 30 minutes.", tr: "Aramayı reddettin. 30 dakika aranmayacaksın."))
            CenterLabel(text: tx("You've reached the usage limit. Work goes on at 3:00 PM. This one is long enough to take up two lines.", tr: "Kullanım sınırına ulaşıldı. 15.00'te devam eder. Bu satır iki satıra yayılacak kadar uzun."))
            message(tx("Okay", tr: "Tamam"), .agent, own)
            message(tx("Done, the report is at https://example.com/report. The source is [here](https://www.source.example/a).", tr: "Bitti, rapor https://ornek.com/rapor adresinde. Kaynağı [burada](https://www.kaynak.example/a)."), .agent, nil)
            message(tx("Sure", tr: "Olur"), .user, long)
            message(tx("The third one is nicer, let's go with that. www.example.com looks like this too.", tr: "Üçüncüsü daha güzel, onunla devam edelim. www.ornek.com.tr de böyle."), .user, photo)
            TypingBubble().frame(maxWidth: .infinity, alignment: .leading)
            if hasQuote {
                QuoteView(quote: long, agentName: tx("Billing migration", tr: "Fatura servisi geçişi"), place: .composer) { withAnimation(.settle) { hasQuote = false } }
                    .padding(.leading, Space.l).padding(.vertical, Space.m)
                    .floating(in: .rect(cornerRadius: Radius.field, style: .continuous))
            }
        }
    }

    private func message(_ text: String, _ author: ChatMessage.Author, _ quote: Quote?) -> some View {
        MessageBubble(message: ChatMessage(id: text, sessionId: "s-fatura", author: author, text: text, quote: quote), tick: author == .user ? .read : nil, hasTail: true)
    }
}

private struct PinnedParts: View {
    var body: some View {
        VStack(spacing: Space.xl) { ForEach([1, 2, 3, 7], id: \.self) { Bar(count: $0) } }.padding(.horizontal, -Space.l)
    }

    private struct Bar: View {
        @State private var messages: [PinnedMessage]
        @State private var shown: String?
        init(count: Int) {
            _messages = State(initialValue: (1...count).map { PinnedMessage(id: "\($0)", isMine: false, text: tx("\($0). The backup script is ready, the tests pass, and here are the results", tr: "\($0). Yedek betiği hazır, testler geçti ve sonuçlar burada")) })
        }
        var body: some View { PinnedBar(messages: messages, shown: $shown) { _ in } onUnpin: { id in messages.removeAll { $0.id == id } } }
    }
}

private struct PhotoParts: View {
    var body: some View {
        HStack {
            Image(systemName: "xmark").frame(width: 44, height: 44).floatingOverPhoto(in: .circle)
            Spacer()
            Text(tx("2. Big picture", tr: "2. Büyük görselli")).padding(.horizontal, Space.xl).frame(minHeight: 44).floatingOverPhoto(in: .capsule)
        }
        .foregroundStyle(.white)
        .padding(Space.l)
        .frame(height: 220, alignment: .top)
        .background { Demo.picture().map { Image(uiImage: $0).resizable().scaledToFill() } }
        .clipped()
    }
}

/// Photos under the header of a chat: nothing of them may shine through.
private struct HeaderPart: View {
    @State private var shown: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack { ForEach(0..<8) { _ in Demo.picture().map { Image(uiImage: $0).resizable().scaledToFit() } } }
            }
            .defaultScrollAnchor(.center)
            .safeAreaInset(edge: .top, spacing: 0) {
                PinnedBar(messages: [PinnedMessage(id: "1", isMine: true, text: tx("Don't touch any table before there's a backup.", tr: "Yedeği almadan hiçbir tabloya dokunma."))], shown: $shown) { _ in } onUnpin: { _ in }
            }
            .background(Color.canvas)
            .navigationTitle(tx("Billing", tr: "Fatura servisi"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Call", systemImage: "phone") {} } }
        }
    }
}

private struct EmojiPart: View {
    @State private var look = ChatAvatar(color: AvatarColor.index(of: "s-fatura"))
    @State private var isShown = true

    var body: some View {
        Button { isShown = true } label: { Avatar(id: "s-fatura", name: tx("Billing migration", tr: "Fatura servisi geçişi"), look: look, size: AvatarSize.info) }
            .sheet(isPresented: $isShown) { EmojiSheet(look: $look) }
    }
}

private struct DialogPart: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: ChatRow?
    @State private var deleting: ChatRow?

    var body: some View {
        List(model.store.rows) { row in
            Button(row.name) { renaming = row }
        }
        .renameAlert($renaming) { model.rename($0.id, to: $1) }
        .deleteChatDialog($deleting) { model.delete(chat: $0.id) }
        .task {
            // Not before the window stands.
            try? await Task.sleep(for: .seconds(0.5))
            if PartsDemo.section == "rename" { renaming = model.store.rows.first } else { deleting = model.store.rows.first }
        }
    }
}
#endif
