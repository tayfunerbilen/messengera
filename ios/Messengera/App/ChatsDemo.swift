#if DEBUG
import EraCore

/// One row of every kind, for the chat list.
extension AppModel {
    func showEveryRow() {
        let now = Millis.now, minute: Int64 = 60_000, day = 24 * 60 * minute
        store.update { s in
            func chat(_ id: String, _ name: String, isOnline: Bool = true) {
                s.apply(.session(SessionInfo(id: id, name: name, project: tx("sample", tr: "deneme"), isEnabled: true, isOnline: isOnline, lastActivityAt: now)))
            }
            func voice(_ id: String, _ session: String, _ author: ChatMessage.Author, _ text: String, _ ago: Int64) {
                s.add(ChatMessage(id: id, sessionId: session, author: author, text: text, delivery: .delivered, createdAt: now - ago, voice: VoiceNote(durationMs: 12_000, levels: [40, 60])))
            }
            chat("d-long", tx("A piece of work on the customer dashboard with a long name", tr: "Müşteri paneli için çok uzun adlı bir çalışma"))
            for i in 0..<120 {
                s.add(ChatMessage(id: "d-long-\(i)", sessionId: "d-long", author: .agent, text: tx("The first version of the dashboard is ready, with all the reports the customer asked for.", tr: "Panelin ilk sürümü hazır, müşterinin istediği bütün raporlar içinde."), createdAt: now - 2 * minute - Int64(120 - i)))
            }
            chat("d-typing", tx("Test fixes", tr: "Test düzeltmeleri"))
            s.add(ChatMessage(id: "d1", sessionId: "d-typing", author: .user, text: tx("Now fix the tests.", tr: "Şimdi testleri düzelt."), delivery: .delivered, createdAt: now - 4 * minute))
            chat("d-failed", tx("Domain move", tr: "Alan adı taşıma"), isOnline: false)
            s.add(ChatMessage(id: "d2", sessionId: "d-failed", author: .user, text: tx("I updated the records last night.", tr: "Kayıtları dün akşam güncelledim."), delivery: .failed, createdAt: now - 5 * minute))
            chat("d-voice", tx("Podcast editing", tr: "Podcast montajı"))
            voice("d3", "d-voice", .user, "", 6 * minute)
            chat("d-photo", tx("Logo ideas", tr: "Logo çalışması"))
            s.add(ChatMessage(id: "d4", sessionId: "d-photo", author: .user, text: "", attachments: [Attachment(id: "00000000-0000-4000-8000-000000000001", number: 1, name: "logo.png", mime: "image/png", size: 1)], delivery: .queued, createdAt: now - 7 * minute))
            chat("d-missed", tx("Server monitoring", tr: "Sunucu izleme"))
            s.add(CallRecord(id: "d5", requestId: "", sessionId: "d-missed", name: tx("Server monitoring", tr: "Sunucu izleme"), at: now - 9 * minute, result: .missed))
            chat("d-old", tx("Old archive", tr: "Eski arşiv"), isOnline: false)
            s.add(ChatMessage(id: "d6", sessionId: "d-old", author: .agent, text: tx("The archive is compressed.", tr: "Arşiv sıkıştırıldı."), createdAt: now - 20 * day))
            s.setDraft(tx("Run it every night instead of on weekends", tr: "Hafta sonu yerine her gece çalışsın"), in: "s-yedek-1")
        }
        Demo.act("d-typing", "writing", in: self)
        setPinned(true, chat: "d-long")
        mute("d-long", until: .distantFuture)
        setPinned(true, chat: "s-yedek-1")
        mute("d-voice", until: .distantFuture)
        store.update { $0.markUnread("d-old") }
    }
}
#endif
