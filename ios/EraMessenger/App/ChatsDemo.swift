#if DEBUG
import EraCore

/// One row of every kind, for the chat list.
extension AppModel {
    func showEveryRow() {
        let now = Millis.now, minute: Int64 = 60_000, day = 24 * 60 * minute
        store.update { s in
            func chat(_ id: String, _ name: String, isOnline: Bool = true, isWorking: Bool = false) {
                s.apply(.session(SessionInfo(id: id, name: name, project: "deneme", isEnabled: true, isOnline: isOnline, isWorking: isWorking, lastActivityAt: now)))
            }
            func voice(_ id: String, _ session: String, _ author: ChatMessage.Author, _ text: String, _ ago: Int64) {
                s.add(ChatMessage(id: id, sessionId: session, author: author, text: text, delivery: .delivered, createdAt: now - ago, voice: VoiceNote(durationMs: 12_000, levels: [40, 60])))
            }
            chat("d-long", "Müşteri paneli için çok uzun adlı bir çalışma")
            for i in 0..<120 {
                s.add(ChatMessage(id: "d-long-\(i)", sessionId: "d-long", author: .agent, text: "Panelin ilk sürümü hazır, müşterinin istediği bütün raporlar içinde.", createdAt: now - 2 * minute - Int64(120 - i)))
            }
            chat("d-typing", "Test düzeltmeleri", isWorking: true)
            s.add(ChatMessage(id: "d1", sessionId: "d-typing", author: .user, text: "Şimdi testleri düzelt.", delivery: .delivered, createdAt: now - 4 * minute))
            chat("d-failed", "Alan adı taşıma", isOnline: false)
            s.add(ChatMessage(id: "d2", sessionId: "d-failed", author: .user, text: "Kayıtları dün akşam güncelledim.", delivery: .failed, createdAt: now - 5 * minute))
            chat("d-voice", "Podcast montajı")
            voice("d3", "d-voice", .user, "", 6 * minute)
            chat("d-photo", "Logo çalışması")
            s.add(ChatMessage(id: "d4", sessionId: "d-photo", author: .user, text: "", attachments: [Attachment(id: "00000000-0000-4000-8000-000000000001", number: 1, name: "logo.png", mime: "image/png", size: 1)], delivery: .queued, createdAt: now - 7 * minute))
            chat("d-missed", "Sunucu izleme")
            s.add(CallRecord(id: "d5", requestId: "", sessionId: "d-missed", name: "Sunucu izleme", at: now - 9 * minute, result: .missed))
            chat("d-old", "Eski arşiv", isOnline: false)
            s.add(ChatMessage(id: "d6", sessionId: "d-old", author: .agent, text: "Arşiv sıkıştırıldı.", createdAt: now - 20 * day))
            s.setDraft("Hafta sonu yerine her gece çalışsın", in: "s-yedek-1")
        }
        setPinned(true, chat: "d-long")
        mute("d-long", until: .distantFuture)
        setPinned(true, chat: "s-yedek-1")
        mute("d-voice", until: .distantFuture)
        store.update { $0.markUnread("d-old") }
    }
}
#endif
