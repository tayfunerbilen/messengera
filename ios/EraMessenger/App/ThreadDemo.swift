#if DEBUG
import EraCore
import SwiftUI

/// Chats in every state, in a session of their own. Screens: bubbles, calls-in-chat, code, code-command, plan, permission, refused-answer, form-answered, long-text, unread-long,
/// jump, swipe, failed-dialog, long-name, stream.
extension Demo {
    private static let id = "s-dagitim"
    private static let minute: Millis = 60_000

    @MainActor static func openThread(_ screen: String, in m: AppModel) {
        let now = Millis.now
        var n = 0
        func say(_ author: ChatMessage.Author, _ text: String, ago: Millis, photos: Int = 0, quote: Quote? = nil, request: String? = nil, delivery: ChatMessage.Delivery = .delivered) {
            n += 1
            let all = (0..<photos).map { Attachment(id: "00000000-0000-4000-8000-00000000000\($0 % 3 + 1)", number: $0 + 1, name: "", mime: "image/png", size: 1, width: 1200, height: 900) }
            m.store.update { $0.add(ChatMessage(id: "t\(n)", sessionId: id, author: author, text: text, attachments: all, requestId: request, delivery: delivery, createdAt: now - ago * minute, quote: quote)) }
        }
        func ask(_ r: EraRequest) { m.store.update { $0.apply(.request(r)) } }
        func request(_ kind: RequestKind, _ risk: Risk = .medium, title: String = "", summary: String = "", prompt: String, detail: String? = nil, tool: String? = nil, questions: [Question] = []) -> EraRequest {
            EraRequest(id: "t-r", sessionId: id, sessionName: "Dağıtım", kind: kind, risk: risk, title: title, summary: summary, prompt: prompt, detail: detail, toolName: tool, questions: questions, createdAt: now - minute, expiresAt: now + 600 * minute)
        }
        func work(_ isWorking: Bool) {
            m.store.update { $0.apply(.session(SessionInfo(id: id, name: "Dağıtım hattı", project: "dagitim", isEnabled: true, isOnline: true, lastActivityAt: now))) }
            act(id, isWorking ? "writing" : "idle", in: m)
        }
        func call(_ result: CallRecord.Result, isOutgoing: Bool, seconds: Int? = nil, ago: Millis) {
            m.store.update { $0.add(CallRecord(id: "t-c\(ago)", requestId: "", sessionId: id, name: "Dağıtım hattı", at: now - ago * minute, isOutgoing: isOutgoing, result: result, seconds: seconds)) }
        }
        func history(_ count: Int, from ago: Millis = 30) {
            let said = ["Sunucuya bağlandım.", "Eski sürüm 4,2 saniyede açılıyordu, yenisi 1,1 saniyede açılıyor. Farkın çoğu resimlerin küçülmesinden geliyor.", "Güzel", "Hata kayıtlarını da kontrol ettim, yeni bir şey yok.", "Peki ya eski adresler?", "Hepsi yeni sayfalara yönleniyor."]
            for i in 0..<count { say([2, 4].contains(i % 6) ? .user : .agent, said[i % 6], ago: ago + Millis(count - i) * 3) }
        }

        switch screen {
        case "bubbles":
            say(.agent, "Yeni sürüm yayında: https://ornek.com/surum\nDeğişenler [burada](https://www.ornek.org/liste) yazıyor.", ago: 24)
            say(.user, "Harika. www.ornek.com.tr de açılıyor mu?", ago: 22)
            say(.agent, "Evet, ikisi de aynı sayfaya gidiyor.", ago: 20, quote: Quote(messageId: "t2", author: .user, text: "Harika. www.ornek.com.tr de açılıyor mu?"))
            say(.agent, "", ago: 19, photos: 1)
            say(.user, "Bu daha iyi", ago: 12, quote: Quote(messageId: "t4", author: .agent, text: "Fotoğraf"))
            say(.system, "Aramayı reddettin. 30 dakika aranmayacaksın.", ago: 8)
            say(.user, "Yarın devam ederiz.", ago: 2, delivery: .queued)
            say(.user, "Kapatabilirsin.", ago: 1, delivery: .sending)
        case "calls-in-chat":
            say(.agent, "Dağıtım bitti, sonucu konuşalım mı?", ago: 60)
            call(.missed, isOutgoing: false, ago: 58)
            call(.answered, isOutgoing: true, seconds: 154, ago: 40)
            say(.system, "Arama karar verilmeden bitti.", ago: 39)
            call(.unreachable, isOutgoing: true, ago: 20)
            call(.answered, isOutgoing: false, seconds: 41, ago: 5)
        case "plan":
            say(.agent, "Planı hazırladım.", ago: 3)
            ask(request(.plan, title: "Plan onayı", prompt: "Bu planla başlayayım mı?", detail: "## Sunucu taşıma\n\n" + (1...9).map { "\($0). **Adım \($0):** Yedeği al, yeni sunucuda dene ve sonucu yaz." }.joined(separator: "\n")))
        case "permission", "refused-answer":
            say(.user, "Eski kayıtları temizle.", ago: 3)
            let r = request(.permission, title: "Terminalde komut çalıştırmak istiyor", summary: "Amacı: Bir aydan eski kayıtları silmek.", prompt: "İzin veriyor musun?", detail: "find logs -mtime +30 -delete", tool: "Bash")
            ask(r)
            guard screen == "refused-answer" else { break }
            let d = r.decision(.allow)
            m.store.update { $0.decided(d); $0.apply(.receipt(DecisionReceipt(decisionId: d.id, requestId: r.id, result: .rejected, message: "Soru değişti. Yeniden okuyup cevapla."))) }
        case "code":
            say(.agent, "Hız sınırını `fiyat.ts` içine ekledim:\n\n```ts\n// Dakikada en çok 30 istek\nexport async function fiyat(id: string) {\n  const r = await fetch(`${API}/urun/${id}`)\n  if (!r.ok) throw new Error(\"yok\")\n  return r.json()\n}\n```\n\nDenemek için:\n\n```bash\nnpm run dev -- --port 3000\ncurl \"$URL/fiyat\" | jq .toplam  # sonuç\n```", ago: 4)
            say(.agent, "Gelen cevap:\n```json\n{\n  \"toplam\": 149.9,\n  \"stokta\": true\n}\n```", ago: 3)
            ask(request(.permission, title: "fiyat.ts dosyasını değiştirmek istiyor", prompt: "İzin veriyor musun?", detail: "src/fiyat.ts\n- const SINIR = 10\n+ const SINIR = 30", tool: "Edit"))
        case "code-command":
            ask(request(.permission, title: "commit atmak ve push etmek istiyor", prompt: "İzin veriyor musun?", detail: "cd ~/site && git add -A\ngit commit -m \"Fiyat sayfası\" && git push origin main", tool: "Bash"))
        case "form-answered":
            let r = request(.question, prompt: "Ne zaman?\nKime haber vereyim?", questions: [Question(id: "Ne zaman?", choices: [Choice(id: "1", label: "Bu gece"), Choice(id: "2", label: "Yarın")]), Question(id: "Kime haber vereyim?", choices: [Choice(id: "3", label: "Ekibe"), Choice(id: "4", label: "Müşteriye")], allowsMultiple: true)])
            ask(r)
            m.store.update { $0.decided(r.decision(.form(["Ne zaman?": ["Bu gece"], "Kime haber vereyim?": ["Ekibe", "Müşteriye"]]))) }
        case "long-text":
            say(.user, "Raporun tamamını yaz.", ago: 5)
            say(.agent, "## Haftalık rapor\n\n" + (1...30).map { "- **\($0). gün:** Sunucu yanıt süresi düzenli, hata kaydı yok, yedek alındı ve denendi." }.joined(separator: "\n"), ago: 3)
        case "unread-long":
            history(60)
            m.store.update { $0.markRead(id) }
            for i in 1...14 { say(.agent, "\(i). sunucu yeni sürüme geçti. Açılışı ve kayıtları kontrol ettim, bir sorun görünmüyor.", ago: Millis(20 - i)) }
        case "jump":
            history(80)
            say(.agent, "Evet, o ayar hâlâ geçerli.", ago: 2, quote: Quote(messageId: "t9", author: .user, text: "Güzel"))
            for n in ["t9", "t40", "t70"] { m.setPinned(true, message: n, in: id) }
        case "swipe", "long-name":
            history(8)
        case "failed-dialog":
            history(4)
            say(.user, "Yarın sabah yeniden dene.", ago: 1, delivery: .failed)
        case "stream":
            history(290)
            Task {
                for i in 0..<12 {
                    work(true)
                    try? await Task.sleep(for: .seconds(2))
                    say(.agent, "\(i + 1). adım bitti. Dosyaların çoğu değişmediği için ikincisi çok daha hızlı oldu.", ago: 0)
                }
                work(false)
            }
        default: return
        }
        work(false)
        if screen == "long-name" { m.store.update { _ = $0.change(id) { $0.name = "Müşteri portalı ödeme sayfası yenileme ve test hazırlığı" } } }
        if screen != "unread-long" { m.store.update { $0.markRead(id) } }
        m.chat = id
        if screen == "jump" {
            Task {
                try? await Task.sleep(for: .seconds(2))
                m.store.thread(id).target = "t9"
            }
        }
    }
}
#endif
