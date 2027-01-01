#if DEBUG
import EraCore
import SwiftUI

/// Chats in every state, in a session of their own. Screens: bubbles, calls-in-chat, code, code-command, plan, permission, refused-answer, form-answered, long-text, unread-long,
/// jump, found, found-here, swipe, failed-dialog, long-name, stream.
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
            EraRequest(id: "t-r", sessionId: id, sessionName: tx("Release", tr: "Dağıtım"), kind: kind, risk: risk, title: title, summary: summary, prompt: prompt, detail: detail, toolName: tool, questions: questions, createdAt: now - minute, expiresAt: now + 600 * minute)
        }
        func work(_ isWorking: Bool) {
            m.store.update { $0.apply(.session(SessionInfo(id: id, name: tx("Release pipeline", tr: "Dağıtım hattı"), project: tx("release-tools", tr: "dagitim"), isEnabled: true, isOnline: true, lastActivityAt: now))) }
            act(id, isWorking ? "writing" : "idle", in: m)
        }
        func call(_ result: CallRecord.Result, isOutgoing: Bool, seconds: Int? = nil, wasLive: Bool? = nil, ago: Millis) {
            m.store.update { $0.add(CallRecord(id: "t-c\(ago)", requestId: "", sessionId: id, name: tx("Release pipeline", tr: "Dağıtım hattı"), at: now - ago * minute, isOutgoing: isOutgoing, result: result, seconds: seconds, wasLive: wasLive)) }
        }
        func history(_ count: Int, from ago: Millis = 30) {
            let said = [tx("I'm connected to the server.", tr: "Sunucuya bağlandım."), tx("The old version took 4.2 seconds to load, the new one takes 1.1. Most of that comes from smaller images.", tr: "Eski sürüm 4,2 saniyede açılıyordu, yenisi 1,1 saniyede açılıyor. Farkın çoğu resimlerin küçülmesinden geliyor."), tx("Nice", tr: "Güzel"), tx("I checked the error logs too. Nothing new.", tr: "Hata kayıtlarını da kontrol ettim, yeni bir şey yok."), tx("What about the old links?", tr: "Peki ya eski adresler?"), tx("They all lead to the new pages.", tr: "Hepsi yeni sayfalara yönleniyor.")]
            for i in 0..<count { say([2, 4].contains(i % 6) ? .user : .agent, said[i % 6], ago: ago + Millis(count - i) * 3) }
        }

        switch screen {
        case "bubbles":
            say(.agent, tx("The new version is live: https://example.com/release\nWhat changed is listed [here](https://www.example.org/list).", tr: "Yeni sürüm yayında: https://ornek.com/surum\nDeğişenler [burada](https://www.ornek.org/liste) yazıyor."), ago: 24)
            say(.user, tx("Great. Does www.example.com work too?", tr: "Harika. www.ornek.com.tr de açılıyor mu?"), ago: 22)
            say(.agent, tx("Yes, both lead to the same page.", tr: "Evet, ikisi de aynı sayfaya gidiyor."), ago: 20, quote: Quote(messageId: "t2", author: .user, text: tx("Great. Does www.example.com work too?", tr: "Harika. www.ornek.com.tr de açılıyor mu?")))
            say(.agent, "", ago: 19, photos: 1)
            say(.user, tx("This one is better", tr: "Bu daha iyi"), ago: 12, quote: Quote(messageId: "t4", author: .agent, text: tx("Photo", tr: "Fotoğraf")))
            say(.system, tx("You declined the call. No calls for 30 minutes.", tr: "Aramayı reddettin. 30 dakika aranmayacaksın."), ago: 8)
            say(.user, tx("Let's go on tomorrow.", tr: "Yarın devam ederiz."), ago: 2, delivery: .queued)
            say(.user, tx("You can close it.", tr: "Kapatabilirsin."), ago: 1, delivery: .sending)
        case "calls-in-chat":
            say(.agent, tx("The release is out. Want to talk it through?", tr: "Dağıtım bitti, sonucu konuşalım mı?"), ago: 60)
            call(.missed, isOutgoing: false, ago: 58)
            call(.answered, isOutgoing: true, seconds: 154, ago: 40)
            say(.system, tx("The call ended without a decision.", tr: "Arama karar verilmeden bitti."), ago: 39)
            call(.unreachable, isOutgoing: true, ago: 20)
            call(.answered, isOutgoing: false, seconds: 541, wasLive: true, ago: 5)
        case "plan":
            say(.agent, tx("The plan is ready.", tr: "Planı hazırladım."), ago: 3)
            ask(request(.plan, title: tx("Plan approval", tr: "Plan onayı"), prompt: tx("Should I start with this plan?", tr: "Bu planla başlayayım mı?"), detail: tx("## Server move\n\n", tr: "## Sunucu taşıma\n\n") + (1...9).map { tx("\($0). **Step \($0):** Take the backup, try it on the new server and write down the result.", tr: "\($0). **Adım \($0):** Yedeği al, yeni sunucuda dene ve sonucu yaz.") }.joined(separator: "\n")))
        case "permission", "refused-answer":
            say(.user, tx("Clean up the old logs.", tr: "Eski kayıtları temizle."), ago: 3)
            let r = request(.permission, title: tx("Wants to run a command", tr: "Terminalde komut çalıştırmak istiyor"), summary: tx("Why: delete logs older than a month.", tr: "Amacı: Bir aydan eski kayıtları silmek."), prompt: tx("Do you allow it?", tr: "İzin veriyor musun?"), detail: "find logs -mtime +30 -delete", tool: "Bash")
            ask(r)
            guard screen == "refused-answer" else { break }
            let d = r.decision(.allow)
            m.store.update { $0.decided(d); $0.apply(.receipt(DecisionReceipt(decisionId: d.id, requestId: r.id, result: .rejected, message: tx("The question has changed. Read it again before you answer.", tr: "Soru değişti. Yeniden okuyup cevapla.")))) }
        case "code":
            say(.agent, tx("I added the rate limit to `price.ts`:\n\n```ts\n// At most 30 requests per minute\nexport async function price(id: string) {\n  const r = await fetch(`${API}/item/${id}`)\n  if (!r.ok) throw new Error(\"not found\")\n  return r.json()\n}\n```\n\nTo try it:\n\n```bash\nnpm run dev -- --port 3000\ncurl \"$URL/price\" | jq .total  # result\n```", tr: "Hız sınırını `fiyat.ts` içine ekledim:\n\n```ts\n// Dakikada en çok 30 istek\nexport async function fiyat(id: string) {\n  const r = await fetch(`${API}/urun/${id}`)\n  if (!r.ok) throw new Error(\"yok\")\n  return r.json()\n}\n```\n\nDenemek için:\n\n```bash\nnpm run dev -- --port 3000\ncurl \"$URL/fiyat\" | jq .toplam  # sonuç\n```"), ago: 4)
            say(.agent, tx("This comes back:\n```json\n{\n  \"total\": 149.9,\n  \"inStock\": true\n}\n```", tr: "Gelen cevap:\n```json\n{\n  \"toplam\": 149.9,\n  \"stokta\": true\n}\n```"), ago: 3)
            ask(request(.permission, title: tx("Wants to change price.ts", tr: "fiyat.ts dosyasını değiştirmek istiyor"), prompt: tx("Do you allow it?", tr: "İzin veriyor musun?"), detail: tx("src/price.ts\n- const LIMIT = 10\n+ const LIMIT = 30", tr: "src/fiyat.ts\n- const SINIR = 10\n+ const SINIR = 30"), tool: "Edit"))
        case "code-command":
            ask(request(.permission, title: tx("Wants to commit and push", tr: "commit atmak ve push etmek istiyor"), prompt: tx("Do you allow it?", tr: "İzin veriyor musun?"), detail: tx("cd ~/site && git add -A\ngit commit -m \"Pricing page\" && git push origin main", tr: "cd ~/site && git add -A\ngit commit -m \"Fiyat sayfası\" && git push origin main"), tool: "Bash"))
        case "form-answered":
            let r = request(.question, prompt: tx("When?\nWho should I tell?", tr: "Ne zaman?\nKime haber vereyim?"), questions: [Question(id: tx("When?", tr: "Ne zaman?"), choices: [Choice(id: "1", label: tx("Tonight", tr: "Bu gece")), Choice(id: "2", label: tx("Tomorrow", tr: "Yarın"))]), Question(id: tx("Who should I tell?", tr: "Kime haber vereyim?"), choices: [Choice(id: "3", label: tx("The team", tr: "Ekibe")), Choice(id: "4", label: tx("The customer", tr: "Müşteriye"))], allowsMultiple: true)])
            ask(r)
            m.store.update { $0.decided(r.decision(.form([tx("When?", tr: "Ne zaman?"): [tx("Tonight", tr: "Bu gece")], tx("Who should I tell?", tr: "Kime haber vereyim?"): [tx("The team", tr: "Ekibe"), tx("The customer", tr: "Müşteriye")]]))) }
        case "long-text":
            say(.user, tx("Write out the whole report.", tr: "Raporun tamamını yaz."), ago: 5)
            say(.agent, tx("## Weekly report\n\n", tr: "## Haftalık rapor\n\n") + (1...30).map { tx("- **Day \($0):** Response times are steady, no errors logged, backup taken and tested.", tr: "- **\($0). gün:** Sunucu yanıt süresi düzenli, hata kaydı yok, yedek alındı ve denendi.") }.joined(separator: "\n"), ago: 3)
        case "unread-long":
            history(60)
            m.store.update { $0.markRead(id) }
            for i in 1...14 { say(.agent, tx("Server \(i) is on the new version. I checked startup and logs, and everything looks fine.", tr: "\(i). sunucu yeni sürüme geçti. Açılışı ve kayıtları kontrol ettim, bir sorun görünmüyor."), ago: Millis(20 - i)) }
        case "jump":
            history(80)
            say(.agent, tx("Yes, that setting still applies.", tr: "Evet, o ayar hâlâ geçerli."), ago: 2, quote: Quote(messageId: "t9", author: .user, text: tx("Nice", tr: "Güzel")))
            for n in ["t9", "t40", "t70"] { m.setPinned(true, message: n, in: id) }
        case "found", "found-here":
            history(200)
        case "swipe", "long-name":
            history(8)
        case "failed-dialog":
            history(4)
            say(.user, tx("Try again tomorrow morning.", tr: "Yarın sabah yeniden dene."), ago: 1, delivery: .failed)
        case "stream":
            history(290)
            Task {
                for i in 0..<12 {
                    work(true)
                    try? await Task.sleep(for: .seconds(2))
                    say(.agent, tx("Step \(i + 1) is done. Most files hadn't changed, so the second run was much faster.", tr: "\(i + 1). adım bitti. Dosyaların çoğu değişmediği için ikincisi çok daha hızlı oldu."), ago: 0)
                }
                work(false)
            }
        default: return
        }
        work(false)
        if screen == "long-name" { m.store.update { _ = $0.change(id) { $0.name = tx("Customer portal payment page redesign and test setup", tr: "Müşteri portalı ödeme sayfası yenileme ve test hazırlığı") } } }
        if screen != "unread-long" { m.store.update { $0.markRead(id) } }
        if screen == "found" {
            m.chat = nil
            Task {
                try? await Task.sleep(for: .seconds(2))
                m.open(session: id, at: "t60")
            }
            return
        }
        m.chat = id
        if screen == "jump" || screen == "found-here" {
            Task {
                try? await Task.sleep(for: .seconds(2))
                m.store.thread(id).target = screen == "jump" ? "t9" : "t60"
            }
        }
    }
}
#endif
