import CoreVideo
import EraCore
@testable import EraVoice
import Foundation
import Network
import Testing
@testable import EraService

/// Serves a few pages on a free port of this Mac.
private final class Site: @unchecked Sendable {
    private var listener: NWListener
    private let q = DispatchQueue(label: "site")
    private let answer: @Sendable (String) -> (status: String, headers: String, body: String)
    /// The paths that were asked for.
    let asked = Shared<[String]>([])
    /// Those that a form was sent to.
    let posted = Shared<[String]>([])
    var port: UInt16 { listener.port!.rawValue }

    init(port: UInt16 = 0, _ answer: @escaping @Sendable (String) -> (status: String, headers: String, body: String)) async throws {
        self.answer = answer
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = true
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in self?.take(c) }
        try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { [listener] in
                switch $0 {
                case .ready: listener.stateUpdateHandler = nil; done.resume()
                case .failed(let e), .waiting(let e): listener.stateUpdateHandler = nil; done.resume(throwing: e)
                default: break
                }
            }
            listener.start(queue: q)
        }
    }
    private func take(_ c: NWConnection) {
        c.start(queue: q)
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { d, _, _, _ in
            let words = String(decoding: d ?? Data(), as: UTF8.self).split(separator: " "), path = words.dropFirst().first.map(String.init) ?? "/"
            self.asked.value.append(path)
            if words.first == "POST" { self.posted.value.append(path) }
            let (status, headers, body) = self.answer(path)
            // In pieces, when that is what it is to be.
            let isWhole = !headers.contains("chunked")
            let all = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n\(isWhole ? "Content-Length: \(body.utf8.count)\r\n" : "")Connection: close\r\n\(headers)\r\n\(isWhole ? body : "\(String(body.utf8.count, radix: 16))\r\n\(body)\r\n0\r\n\r\n")"
            c.send(content: Data(all.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
    /// Returns when the port is free again.
    func stop() {
        let gone = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .cancelled = $0 { gone.signal() } }
        listener.cancel()
        _ = gone.wait(timeout: .now() + 2)
    }
}

/// The installed Chrome with pages of its own.
@Suite(.serialized, .enabled(if: BrowserChrome.program != nil), .timeLimit(.minutes(2)))
struct BrowserTests {
    private static func page(_ title: String, _ body: String) -> (String, String, String) {
        ("200 OK", "", "<!doctype html><html lang=tr><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'><title>\(title)</title><style>body{font:16px sans-serif}</style>\(body)")
    }

    private static let pages: @Sendable (String) -> (status: String, headers: String, body: String) = { path in
        switch path.split(separator: "?").first.map(String.init) ?? path {
        case "/": page("Dükkân", """
            <h1>Hoş geldin</h1><p>Bugün <b>üç</b> yeni ürün var.</p>
            <nav><a href="/ayarlar?tab=1&key=gizli">Ayarlar</a> <a href="http://example.com/">Dışarı</a> <a target=_blank href="/yeni">Yeni pencere</a> <a href="x-era-none:a">Yaz</a></nav>
            <button onclick="this.textContent='Mavi'">Boya</button><button onclick="">Boş</button><button disabled>Kapalı</button><button><svg width=20 height=20></svg></button>
            <label>Ad <input name=ad value=Ali></label><input type=password placeholder=Şifre value=cokgizli>
            <label><input type=checkbox id=k>Kabul ediyorum</label>
            <select aria-label=Şehir><option>Ankara<option>İzmir<option>İstanbul</select>
            <input type=date aria-label=Tarih>
            <div style="height:1800px"></div><button onclick="document.title='Basıldı'">En alttaki</button>
            """)
        case "/ayarlar": page("Ayarlar", "<h1>Ayarlar</h1><button onclick=\"if(confirm('Hesap silinsin mi?'))document.body.innerHTML='<p>Silindi</p>'\">Hesabı sil</button><button onclick=\"document.body.append(prompt('Adın?','Ali'))\">Sor</button>")
        case "/yeni": page("Yeni", "<h1>Yeni pencere burada</h1>")
        case "/liste": page("Liste", """
            <div id=l></div><script>
            let fruit=['Elma','Armut','Kiraz'];const draw=()=>l.innerHTML=fruit.map((n,i)=>`<p>${n}</p><button onclick="fruit.splice(${i},1);draw()">Sil</button>`).join('');draw();if(location.search)setTimeout(()=>{fruit.shift();draw()},1500)
            </script>
            """)
        case "/kutu": page("Kutu", """
            <button>Arkadaki</button><div style="position:fixed;inset:0;background:rgba(0,0,0,.5)"><div style="background:#fff;margin:200px 40px;padding:20px"><p>Siparişi tamamlayalım mı?</p><button onclick="this.closest('[style]').parentElement.parentElement.remove()">Tamam</button></div></div>
            """)
        case "/anahtar": page("Anahtar", """
            <style>.gizli{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0,0,0,0)}</style>
            <label><input type=checkbox class=gizli onchange="document.title=this.checked"><span style="display:inline-block;width:50px;height:28px;background:#ccc"></span> Bildirimler</label>
            <button onclick="onbeforeunload=e=>e.preventDefault()">Yazmaya başla</button>
            <button onclick="navigator.geolocation.getCurrentPosition(()=>document.title='verdi',e=>document.title='hata '+e.code)">Konum</button>
            <button onclick="Notification.requestPermission().then(r=>document.title=r)">Bildir</button>
            <button onclick="f.click()">Dosya</button><input type=file id=f style="display:none">
            <button onclick="window.print();document.title='sürüyor'">Yazdır</button>
            <a target=_blank href="x-era-none:a">Yaz</a> <a href="/dosya">İndir</a> <a href="http://localhost:8787/">Servis</a>
            <p id=renk></p><script>const m=matchMedia('(prefers-color-scheme: dark)');const c=()=>renk.textContent=m.matches?'koyu':'açık';c();m.onchange=c</script>
            """)
        case "/oyun": page("Oyun", """
            <canvas id=c width=300 height=300></canvas><p id=yer></p><script>
            let x=0,down=new Set;onkeydown=e=>down.add(e.key);onkeyup=e=>down.delete(e.key);c.ontouchstart=()=>{yer.dataset.t=1};
            (function f(){if(down.has('ArrowRight'))x++;if(down.has(' '))x+=1000;yer.textContent='x '+(x>999?'zıpladı':x>0?'sağda':'başta')+(yer.dataset.t?' dokunuldu':'');const g=c.getContext('2d');g.fillStyle=`hsl(${performance.now()/9%360} 80% 50%)`;g.fillRect(0,0,300,300);requestAnimationFrame(f)})()
            </script>
            """)
        case "/dosya": ("200 OK", "Content-Disposition: attachment; filename=era-deneme.html\r\n", "dosya")
        case "/kapi": ("401 Unauthorized", "WWW-Authenticate: Basic realm=x\r\n", "<title>Kapalı</title>giriş yok")
        case "/eski": ("200 OK", "", "<!doctype html><title>Eski</title><div style='width:900px;height:3000px'><button style='font-size:40px;margin:500px 0 0 600px' onclick=\"document.title='oldu'\">Bas</button></div>")
        case "/disari": ("302 Found", "Location: http://example.com/\r\n", "")
        case "/iframe": page("Çerçeve", "<p>Üst</p><iframe src='/yeni' width=300 height=200></iframe><iframe src='http://example.com/' width=300 height=100></iframe><iframe src='x-era-none:a' width=300 height=50></iframe>")
        case "/satir": page("Satır", """
            <style>a,[role=option]{display:block;width:340px;height:120px;background:#eee;margin:8px;text-align:center;box-sizing:border-box;padding-top:40px}button{height:40px;width:200px}</style>
            <a href="#ac" aria-label="Ahmet"><button onclick="event.preventDefault();event.stopPropagation();document.title='silindi'">Sil</button></a>
            <a href="#ac" aria-label="Zeynep"><button style="width:340px;height:120px;margin-top:-40px" onclick="event.preventDefault();document.title='silindi'">Kaldır</button></a>
            <button onclick="document.title='gitti'"><img alt="Paket" width=40 height=30 src="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='40' height='30'/>"> Gönder</button>
            <script>onhashchange=()=>document.title='açıldı'</script>
            """)
        // What presses here is no button by its name. In the middle of each row, and at its edges the row is free.
        case "/satirlar": page("Satırlar", """
            <style>.r{display:block;position:relative;width:340px;height:60px;margin:6px;background:#eee}.i{position:absolute;left:70px;top:0;width:200px;height:60px;background:#fcc}</style>
            <a class=r href="#ac" aria-label="Rol"><span class=i role=button>Sil</span></a>
            <a class=r href="#ac" aria-label="Basış"><span class=i onmousedown="document.title='silindi'">Sil</span></a>
            <a class=r href="#ac" aria-label="Odak"><span class=i tabindex=0>Sil</span></a>
            <a class=r href="#ac" aria-label="Dinleyen"><span class=i data-d><b>Sil</b></span></a>
            <a class=r href="#ac" aria-label="React"><span class=i data-r><b>Sil</b></span></a>
            <a class=r href="#ac" aria-label="Gölge"><x-sil class=i></x-sil></a>
            <div class=r role=button tabindex=0 aria-label="Kutu" onclick="location.hash='ac'"><button class=i>Sil</button></div>
            <a class=r href="#ac" aria-label="Uzak"><span class=i data-u><b>Sil</b></span></a>
            <a class=r href="#ac" aria-label="Düz"><span class=i><b>Yazı</b></span></a>
            <div class=r><button class=r style="margin:0" onclick="document.title='alttaki'">Alttaki</button><button class=r style="position:absolute;top:0;margin:0;opacity:.01" onclick="document.title='silindi'">Üstteki</button></div>
            <script>customElements.define('x-sil',class extends HTMLElement{constructor(){super();this.attachShadow({mode:'open'}).innerHTML='<button style="width:200px;height:60px">Sil</button>'}})
            const no=e=>{e.preventDefault();e.stopPropagation();document.title='silindi'};document.querySelector('[data-d]').addEventListener('click',no)
            addEventListener('click',e=>{if(e.target.closest('[data-u]'))no(e)},true)
            const r=document.querySelector('[data-r]');r['__reactProps$x1']={onClick:no};document.querySelectorAll('.i').forEach(e=>{if(!e.matches('[data-d],a:last-of-type *'))e.addEventListener('dblclick',no)})
            onhashchange=()=>{document.title='açıldı '+location.hash;history.replaceState(0,'','/satirlar')}</script>
            """)
        case "/sepet": page("Sepet", "<form method=post action=/ode><button>Siparişi ver</button></form>")
        case "/ode": page("Teşekkürler", "<p>Siparişin alındı</p><a href=/yeni>Yeni</a>")
        case "/odak": page("Odak", """
            <button id=b onclick="document.title='silindi'">Hesabı sil</button><a id=a href="/ode">Öde</a><form action="/ode"><input type=checkbox id=k aria-label=Kabul><button>Onayla</button></form><details><summary id=s>Ayrıntı</summary>x</details>
            <form action=/yeni><input id=t name=q></form><div id=g tabindex=0>oyun</div><script>const f=()=>document.getElementById(location.hash.slice(1))?.focus();onhashchange=f;f();onkeydown=e=>{if(!e.target.matches('button,a,input,summary'))document.title='tuş '+e.code}</script>
            """)
        // Rows that say how long ago they were, drawn anew all the time. A key puts another one on top, or changes the amount.
        case "/gorusme": page("Kişiler", """
            <h1>Kişiler</h1><div id=l></div><label>Tutar <input id=t value=100></label><button onclick="document.title='gitti '+t.value">Gönder</button><script>
            let n=['Ayşe','Mehmet'],s=3;const draw=()=>{l.innerHTML=n.map((x,i)=>`<p>${x}</p><p>${s+i} sn önce</p><button style="display:block;height:40px" onclick="document.title='silindi ${x}'">Sil</button>`).join('')}
            draw();setInterval(()=>{s++;draw()},900);onkeydown=e=>{if(e.key=='a')n.unshift('Zeynep');else t.value=10000;draw()}
            </script>
            """)
        // The list gets another first row by itself: drawn anew, or the same buttons for the next names.
        case "/yeniden", "/yerinde": page("Kişiler", """
            <h1>Kişiler</h1><div id=l></div><script>
            let n=['Ayşe','Mehmet'];const rows=()=>n.map(x=>`<p>${x}</p><button style="display:block;height:40px" onclick="document.title='silindi '+this.previousSibling.textContent">Sil</button>`).join('')
            l.innerHTML=rows();onkeydown=()=>{if(location.pathname=='/yeniden'){n.unshift('Zeynep');l.innerHTML=rows()}else{n=['Zeynep','Ayşe'];document.querySelectorAll('p').forEach((p,i)=>p.textContent=n[i])}}
            </script>
            """)
        case "/siparis/1": page("Sipariş", "<h1 id=h>Sipariş 1</h1><p>Tutar</p><button onclick=\"document.title='silindi '+h.textContent\">Sil</button><script>onkeydown=()=>{history.pushState(0,'','/siparis/2');h.textContent='Sipariş 2'}</script>")
        case "/kronometre": page("Kronometre", "<h1>Süre</h1><div id=d></div><div style='height:3000px'></div><script>const f=()=>d.innerHTML=`<p>${performance.now()}</p><button onclick=\"document.title='durdu'\">Durdur</button>`;f();setInterval(f,100)</script>")
        case "/kart": page("Kart", """
            <label>Kart numarası <input name=a value=4111></label><label>Ay <input autocomplete="billing cc-exp" value="01/30"></label><label>Üç rakam <input name=cvv value=123></label><label>PIN <input inputmode=numeric value=9876></label>
            <label>Kod <input autocomplete=one-time-code value=555444></label><p>Telefonuna gelen kod</p><input value=1><input value=2><label>Not <input value=açık></label><label>Pin adı <input value=Ev></label>
            """)
        case "/parca": ("200 OK", "Transfer-Encoding: chunked\r\n", "<!doctype html><p>Parça</p><iframe src='x-era-none:a'></iframe>")
        default: ("404 Not Found", "", "yok")
        }
    }

    private func open(_ path: String = "/", _ run: (Site, BrowserFeed, any Hands) async throws -> Void) async throws {
        let site = try await Site(Self.pages)
        defer { site.stop() }
        let queue = DispatchQueue(label: "test.feed")
        let feed = try BrowserFeed(url: #require(BrowserAddress.page("localhost:\(site.port)\(path)")), relay: nil, queue: queue, changed: {})
        defer { queue.sync { feed.stop() } }
        let hands = try #require(feed.hands)
        _ = try await eventually("the page") { await hands.look().flatMap { $0.elements.contains { $0.label.contains("bekleniyor") } ? nil : $0 } }
        try await run(site, feed, hands)
    }

    private func named(_ label: String, _ s: ScreenState?, _ kind: ScreenElement.Kind? = nil) throws -> ScreenElement {
        try #require(s?.elements.first { $0.label == label && (kind == nil || $0.kind == kind) }, "\(label) in \(s?.elements.map(\.label) ?? [])")
    }
    private func tap(_ label: String, _ hands: any Hands) async throws -> ScreenState { try await hands.act(.tap(named(label, await hands.look()))) }

    @Test func aPageIsReadAndMoved() async throws {
        try await open { site, _, hands in
            let s = try #require(await hands.look())
            #expect(s.name == "Dükkân" && s.path == "/" && s.width == 390 && s.height == 844 && s.alert == nil)
            #expect(s.elements.prefix(3).map(\.label) == ["Hoş geldin", "Bugün üç yeni ürün var.", "Ayarlar"])
            let secret = try named("Şifre", s)
            #expect(secret.isSecret && secret.value == nil && s.elements.contains { $0.kind == .button && $0.label.isEmpty })
            _ = try named("Mavi", await hands.act(.tap(named("Boya", s))))
            await #expect(throws: ScreenProblem.nothingHappened) { try await hands.act(.tap(named("Boş", s))) }
            await #expect(throws: ScreenProblem.notPossible) { try await hands.act(.tap(named("Kapalı", s))) }
            await #expect(throws: ScreenProblem.gone) { try await hands.act(.tap(named("Boya", s))) }
            #expect(try await named("Ad", hands.act(.type("Ayşe", into: named("Ad", s, .field))), .field).value == "Ayşe")
            #expect(try await named("Şehir", hands.act(.type("izmir", into: named("Şehir", s)))).value == "İzmir")
            #expect(try await named("Kabul ediyorum", hands.act(.tap(named("Kabul ediyorum", s)))).value == "1")
            // What is typed there is told to nobody, and without being asked nothing is typed there.
            let typed = try await hands.act(.type("yeni", into: secret))
            #expect(try named("Şifre", typed).value == nil)
            await #expect(throws: ScreenProblem.notPossible) { try await hands.act(.type("x", into: nil)) }
            // It is far below.
            #expect(try await hands.act(.tap(named("En alttaki", s))).name == "Basıldı")
            _ = try await hands.act(.scroll(.up, isFar: true))
            await #expect(throws: ScreenProblem.nothingHappened) { try await hands.act(.scroll(.up, isFar: true)) }
            #expect(try await tap("Yeni pencere", hands).path == "/yeni")
            _ = try await hands.act(.back)
            #expect(try await tap("Ayarlar", hands).path == "/ayarlar?tab&key")
            #expect(try await hands.act(.home).name == "Dükkân")
            // It has come anew, though it looks the same.
            _ = try await hands.act(.restart)
            #expect(site.asked.value.count { $0 == "/yeni" } == 1)
        }
    }

    @Test func itStaysOnThisMac() async throws {
        try await open { site, _, hands in
            await #expect(throws: ScreenProblem.nothingHappened) { try await tap("Dışarı", hands) }
            await #expect(throws: ScreenProblem.nothingHappened) { try await hands.act(.open("/disari")) }
            for p in ["//example.com/", "/\\example.com", "http://example.com"] { await #expect(throws: ScreenProblem.self, "\(p)") { try await hands.act(.open(p)) } }
            let s = try await hands.act(.open("/iframe"))
            #expect(s.elements.map(\.label) == ["Üst", "Yeni pencere burada"])
            _ = try await hands.act(.open("/anahtar"))
            for l in ["Yaz", "İndir", "Servis", "Dosya"] { await #expect(throws: ScreenProblem.nothingHappened, "\(l)") { try await tap(l, hands) } }
            #expect(try await tap("Konum", hands).name == "hata 1")
            #expect(try await tap("Bildir", hands).name == "denied")
            #expect(try await tap("Yazdır", hands).name == "sürüyor")
            #expect(try await hands.act(.open("/kapi")).name == "Kapalı")
        }
    }

    @Test func aQuestionIsAnsweredOnlyByATouch() async throws {
        try await open("/ayarlar") { _, _, hands in
            let asked = try await tap("Hesabı sil", hands)
            #expect(asked.alert == "Hesap silinsin mi?" && asked.elements.map(\.label) == ["Hesap silinsin mi?", "İptal", "Tamam"] && asked.elements.allSatisfy(\.isInAlert))
            await #expect(throws: ScreenProblem.notPossible) { try await hands.act(.home) }
            let photo = try #require(await hands.photo())
            #expect(try !Data(contentsOf: photo).isEmpty)
            try FileManager.default.removeItem(at: photo)
            #expect(try await tap("İptal", hands).alert == nil)
            _ = try await tap("Sor", hands)
            _ = try await hands.act(.type("Zeynep", into: nil))
            _ = try named("Zeynep", await tap("Tamam", hands))
            _ = try await tap("Hesabı sil", hands)
            // The answer belongs to this question and no other.
            await #expect(throws: ScreenProblem.self) { try await hands.act(.tap(named("Hesap silinsin mi?", asked))) }
            #expect(try await tap("Tamam", hands).elements.map(\.label) == ["Silindi"])
            // One that the page draws itself, without saying that it is one.
            let box = try await hands.act(.open("/kutu"))
            #expect(box.alert == "Siparişi tamamlayalım mı?" && box.elements.map(\.label) == ["Siparişi tamamlayalım mı?", "Tamam"])
            _ = try await hands.act(.open("/anahtar"))
            _ = try? await tap("Yazmaya başla", hands)
            #expect(try await hands.act(.home).elements.last?.label == "Ayrıl")
            #expect(try await tap("Kal", hands).path == "/anahtar")
        }
    }

    @Test func whatLiesOnARowIsNotTheRow() async throws {
        try await open("/satir") { _, _, hands in
            let s = try #require(await hands.look())
            // What the button "Gönder" shows is no thing of its own.
            #expect(!s.elements.contains { $0.label == "Paket" })
            #expect(try await tap("Ahmet", hands).name == "açıldı")
            // There a button covers all of it.
            await #expect(throws: ScreenProblem.gone) { try await tap("Zeynep", hands) }
            #expect(await hands.look()?.name == "açıldı")
            #expect(try await tap("Sil", hands).name == "silindi")
            for row in ["Rol", "Basış", "Odak", "Dinleyen", "React", "Gölge", "Kutu", "Uzak", "Düz"] {
                _ = try await hands.act(.open("/satirlar"))
                #expect(try await tap(row, hands).name == "açıldı #ac", "\(row)")
            }
            await #expect(throws: ScreenProblem.gone) { try await tap("Alttaki", hands) }
        }
    }

    @Test func nothingIsSentTwice() async throws {
        try await open("/sepet") { site, _, hands in
            #expect(try await tap("Siparişi ver", hands).name == "Teşekkürler")
            for act in [ScreenAct.restart, .restart] { _ = try? await hands.act(act) }
            _ = try await tap("Yeni", hands)
            _ = try? await hands.act(.back)
            #expect(site.posted.value == ["/ode"] && site.asked.value.count { $0 == "/ode" } >= 3)
        }
    }

    @Test func cardsAndCodesAreNeverTold() async throws {
        try await open("/kart") { _, _, hands in
            let fields = try #require(await hands.look()).elements.filter { $0.kind == .field }
            #expect(fields.map(\.value) == [nil, nil, nil, nil, nil, nil, nil, "açık", "Ev"] && fields.map(\.isSecret) == fields.map { $0.value == nil })
        }
    }

    @Test func aKeyPressesNoButton() async throws {
        try await open("/odak") { site, _, hands in
            for id in ["b", "a", "k", "s"] {
                _ = try? await hands.act(.open("/odak#\(id)"))
                for key in ["Enter", "Space", " ", "\r"] { await #expect(throws: ScreenProblem.notPossible, "\(id) \(key)") { try await hands.act(.key(key)) } }
            }
            #expect(await hands.look()?.name == "Odak" && !site.asked.value.contains { $0.hasPrefix("/ode") })
            // In a field it sends the form, and that was asked for.
            _ = try? await hands.act(.open("/odak#t"))
            #expect(try await hands.act(.key("Enter")).path == "/yeni?q")
            // A game has the keys for itself.
            _ = try await hands.act(.open("/odak#g"))
            let space = try await hands.act(.key("Space")), enter = try await hands.act(.key("Enter"))
            #expect(space.name == "tuş Space" && enter.name == "tuş Enter")
        }
    }

    /// "mailto:" ends the same way. It is not in this test, for on the day the rule fails it would open a program.
    @Test func aFrameOpensNoOtherProgram() async throws {
        let site = try await Site(Self.pages)
        defer { site.stop() }
        let chrome = try BrowserChrome(picture: { _ in })
        defer { chrome.stop() }
        let page = try #require(await chrome.send("Target.getTargets", patience: 30).list("targetInfos").first { $0.text("type") == "page" }?.text("targetId"))
        let session = try await chrome.send("Target.attachToTarget", ["targetId": page, "flatten": true]).text("sessionId")
        _ = try await chrome.send("Network.enable", to: session)
        let end = Task { try await Task.sleep(for: .seconds(10)); chrome.stop() }
        defer { end.cancel() }
        _ = try await chrome.send("Page.navigate", ["url": "http://127.0.0.1:\(site.port)/parca"], to: session)
        let problem = await chrome.events.first { $0.name == "Network.loadingFailed" }?.fields.text("errorText")
        #expect(problem == "net::ERR_BLOCKED_BY_ADMINISTRATOR")
    }

    @Test func ofSeveralItIsTheSameOneOrNone() async throws {
        try await open("/liste") { _, _, hands in
            let s = try #require(await hands.look()), buttons = s.elements.filter { $0.label == "Sil" }
            let after = try await hands.act(.tap(buttons[1]))
            #expect(after.elements.map(\.label) == ["Elma", "Sil", "Kiraz", "Sil"])
            #expect(try await hands.act(.tap(after.elements[3])).elements.map(\.label) == ["Elma", "Sil"])
            // The page moves on by itself: where the one for "Armut" stood stands that for "Kiraz".
            let old = try await hands.act(.open("/liste?kendi")).elements.filter { $0.label == "Sil" }
            #expect(old.count == 3)
            try await Task.sleep(for: .seconds(1.8))
            await #expect(throws: ScreenProblem.gone) { try await hands.act(.tap(old[1])) }
        }
    }

    @Test func aYesToOneNeverPressesAnother() async throws {
        try await open("/yeniden") { _, _, hands in
            for path in ["/yeniden", "/yerinde", "/siparis/1"] {
                _ = try? await hands.act(.open(path))
                let asked = try named("Sil", await hands.look())
                // It changes while the question waits, and the page is read again before the yes counts.
                _ = try await hands.act(.key("a"))
                try await Task.sleep(for: .milliseconds(1_100))
                let now = try #require(await hands.look())
                #expect(!now.elements.contains(asked), "\(path)")
                await #expect(throws: ScreenProblem.gone, "\(path)") { try await hands.act(.tap(asked)) }
                #expect(await hands.look()?.name.contains("silindi") == false, "\(path)")
                // The one that is there now can be pressed as ever.
                #expect(try await tap("Sil", hands).name.hasPrefix("silindi"), "\(path)")
            }
        }
    }

    /// The call and the hands together, with as much time between the question and the yes as people take.
    @Test func whatWasAskedIsWhatIsPressed() async throws {
        struct Typed: Transcriber { func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(String(wav.path.dropFirst())) } }
        struct Nobody: Interpreter {
            func warmUp() async {}
            func close() async {}
            func interpret(_ t: InterpreterTurn) async throws -> Interpretation { Interpretation(.unclear) }
        }
        try await open("/gorusme") { _, _, hands in
            /// The words after a question, a key of the page, and a yes.
            func answered(_ said: [String], _ key: String?) async throws -> String {
                _ = try? await hands.act(.open("/gorusme?\(UUID().uuidString)"))
                let r = EraRequest(sessionId: "s", sessionName: "n", kind: .talk, status: .open, risk: .low, title: "t", summary: "Sayfa açık.", prompt: "", choices: [], questions: [], createdAt: 0, expiresAt: 1_000)
                let c = RequestConversation(request: r, transcriber: Typed(), interpreter: Nobody(), driver: nil)
                _ = await c.open(greets: true)
                await c.sees(LiveView(name: "Sayfa", isShown: true))
                await c.gets(hands)
                func say(_ s: String) async -> Step { let step = await c.hear(wav: URL(fileURLWithPath: "/" + s)); return step.acts ? await c.act() : step }
                var step = Step(text: "", expects: .reply)
                for s in said { step = await say(s) }
                #expect(step.expects == .confirmation, "\(step.text)")
                if let key { _ = try await hands.act(.key(key)) }
                try await Task.sleep(for: .milliseconds(3_200))
                step = await say("Evet.")
                return "\(await hands.look()?.name ?? "") \(step.text)"
            }
            let second = try await answered(["Sil'e bas.", "Alttaki."], nil), moved = try await answered(["Sil'e bas.", "Üstteki."], "a")
            let sent = try await answered(["Gönder'e bas."], nil), changed = try await answered(["Gönder'e bas."], "b")
            #expect(second.hasPrefix("silindi Mehmet") && sent.hasPrefix("gitti 100"), "\(second), \(sent)")
            #expect(moved == "Kişiler O artık ekranda yok." && changed == moved, "\(moved), \(changed)")
        }
    }

    @Test func whatMovesALittleIsStillFound() async throws {
        try await open("/") { _, _, hands in
            let there = try named("Kabul ediyorum", await hands.look())
            _ = try await hands.act(.scroll(.down, isFar: false))
            #expect(try await named("Kabul ediyorum", hands.act(.tap(there))).value == "1")
            // A clock that runs beside it, and a page that draws itself anew all the time.
            _ = try await hands.act(.open("/kronometre"))
            #expect(try await tap("Durdur", hands).name == "durdu")
        }
    }

    @Test func itIsShownInOtherWays() async throws {
        try await open("/anahtar") { _, feed, hands in
            #expect(try await tap("Bildirimler", hands).name == "true")
            _ = try? await hands.act(.look(isDark: false))
            _ = try named("koyu", await hands.act(.look(isDark: true)))
            #expect(try await hands.act(.turn(isLandscape: true)).width == 844)
            #expect(try await hands.act(.layout(isDesktop: true)).width == 1280)
            let p = try #require(feed.picture()?.pixels)
            #expect(CVPixelBufferGetWidth(p) == 1280 && CVPixelBufferGetHeight(p) == 800)
            await #expect(throws: ScreenProblem.notPossible) { try await hands.act(.turn(isLandscape: true)) }
            _ = try await hands.act(.layout(isDesktop: false))
            _ = try named("koyu", await hands.act(.open("/anahtar?2")))
            _ = try await hands.act(.open("/oyun"))
            _ = try named("x sağda", await hands.act(.key("ArrowRight")))
            _ = try named("x zıpladı", await hands.act(.key("Space")))
            #expect(try await hands.act(.tap(#require(hands.look()?.elements.first { $0.kind == .other }))).elements.last?.label.hasSuffix("dokunuldu") == true)
            await #expect(throws: ScreenProblem.notPossible) { try await hands.act(.key("Güç")) }
            // Without a width for phones the page is shown smaller than it is.
            _ = try await hands.act(.open("/eski"))
            #expect(try await tap("Bas", hands).name == "oldu")
            #expect(try await hands.act(.scroll(.down, isFar: false)).elements.first?.frame.y ?? 0 < 100)
        }
    }

    @Test func aServerThatComesBackBringsThePage() async throws {
        let first = try await Site(Self.pages), port = first.port
        first.stop()
        let queue = DispatchQueue(label: "test.feed"), feed = try BrowserFeed(url: #require(BrowserAddress.page("127.0.0.1:\(port)")), relay: nil, queue: queue, changed: {})
        defer { queue.sync { feed.stop() } }
        let hands = try #require(feed.hands)
        // At first it is not known yet whether there is a page.
        #expect(feed.picture() == nil)
        try await Task.sleep(for: .seconds(1.5))
        #expect(await hands.look()?.elements.map(\.label) == ["127.0.0.1:\(port) bekleniyor"] && feed.picture() != nil)
        let again = try await Site(port: port, Self.pages)
        _ = try await eventually("the page") { await hands.look()?.name == "Dükkân" ? true : nil }
        again.stop()
        try await Task.sleep(for: .milliseconds(100))
        _ = try await hands.act(.restart)
        let third = try await Site(port: port, Self.pages)
        defer { third.stop() }
        _ = try await eventually("the page again") { await hands.look()?.name == "Dükkân" ? true : nil }
        await #expect(throws: ScreenProblem.notPossible) { try await hands.act(.back) }
    }
}

struct BrowserRuleTests {
    @Test(arguments: ["Şifre", "ŞİFRENİZ", "Yeni parola", "newPassword", "Password (again)", "PIN", "PIN kodu", "PIN'ini gir", "pinField", "user_pin", "pincode", "CVV", "cvc2", "CVV/CVC", "Kart numarası", "Kartın üzerindeki numara", "KART NO",
                      "kartNo", "cardnumber", "Card number", "card-no", "ccnum", "Güvenlik kodu", "Doğrulama kodu", "dogrulamaKodu", "SMS kodu", "6 haneli kod", "Telefonuna gelen kodu gir", "Tek kullanımlık kod", "Verification code",
                      "One-time code", "Enter the 6-digit code", "Security Code", "otp", "otp_1", "2FA", "Code we sent you", "1234 5678 9012 3456", "•••• •••• •••• ••••"])
    func isSecret(_ name: String) { #expect(SecretField.isNamed(name)) }

    @Test(arguments: ["", "Ad", "Pinterest", "Spinner hızı", "Pin adı", "pinTitle", "Pinnwand", "Posta kodu", "İndirim kodu", "Kod", "Zip code", "Promo code", "Kart adı", "Karttaki isim", "Card title", "Kartal", "Discard note", "Telefon numarası", "Sipariş no", "Üç rakam",
                      "Opinion", "Shopping", "Kodun", "Not", "Son kullanma tarihi", "2026", "0000", "Company name", "Ara"])
    func isPlain(_ name: String) { #expect(!SecretField.isNamed(name)) }

    @Test func everyRowHasItsWords() throws {
        func all(_ s: [String]) -> [ScreenElement] { s.enumerated().map { ScreenElement($1.hasPrefix("[") ? .button : .text, $1, frame: .init(x: 10.1, y: Double($0) * 40, width: 100, height: 30)) } }
        func rows(_ s: String...) -> [[String]] { let a = all(s); return zip(a, ScreenIdentity.surroundings(a)).filter { $0.0.label == "[Sil]" }.map(\.1) }
        #expect(rows("Kişiler", "Ayşe", "[Düzenle]", "[Sil]", "Mehmet", "[Düzenle]", "[Sil]") == [["<Kişiler", "<Ayşe", "<[Düzenle]", ">Mehmet", ">[Düzenle]"], ["<Mehmet", "<[Düzenle]"]])
        // For the only one a clock beside it does not count.
        #expect(rows("Süre", "00:12", "[Sil]", "12", "Son") == [["<Süre", ">Son"]] && rows("[Sil]") == [["<", ">"]])
        let one = all(["[Sil]"])[0], a = ScreenIdentity.mark(one, ["Ayşe"]), b = ScreenIdentity.mark(one, ["Zeynep"])
        #expect(a != b && a == ScreenIdentity.mark(one, ["Ayşe"]) && abs(a.frame.x - one.frame.x) < 0.01)
        // It goes to the service and comes back.
        #expect(try JSONDecoder().decode(ScreenElement.self, from: JSONEncoder().encode(a)) == a)
        func screen(_ e: ScreenElement) -> ScreenState { ScreenState(name: "", width: 390, height: 844, elements: [e]) }
        #expect(ScreenIdentity.looksSame(screen(a), screen(b)) && !ScreenIdentity.looksSame(screen(a), screen(all(["[Ekle]"])[0])))
    }

    @Test func aCardIsKnownByItsNumber() {
        for s in ["4111 1111 1111 1111", "5500-0000-0000-0004", "378282246310005"] { #expect(SecretField.isCard(s), "\(s)") }
        for s in [nil, "", "4111", "4111 1111 1111 1112", "905321234567", "0000000000000000", "4111 1111 1111 111a"] { #expect(!SecretField.isCard(s), "\(s ?? "")") }
    }

    @Test func onlyPagesOfThisMac() {
        func page(_ s: String) -> String? { BrowserAddress.page(s)?.absoluteString }
        #expect(page("localhost:5173") == "http://localhost:5173/")
        #expect(page("http://0.0.0.0:3000/shop?a=1#b") == "http://localhost:3000/shop?a=1#b")
        #expect(page("https://App.localhost:3000/") == "https://app.localhost:3000/" && page("http://[::1]:80/x") == "http://[::1]:80/x")
        #expect(page("http://a:b@localhost:3000/") == "http://localhost:3000/")
        for s in ["", "http://example.com", "http://localhost@example.com/", "http://localhost.example.com:3000", "file:///etc/hosts", "http://192.168.1.4:3000", "javascript:alert(1)", "http://127.0.0.1.nip.io"] { #expect(page(s) == nil, "\(s)") }
        func isAllowed(_ s: String, _ relay: String?) -> Bool { BrowserAddress.isAllowed(URL(string: s)!, relay: relay, service: 0) }
        #expect(isAllowed("http://localhost:3000/", "https://relay.example.com") && !isAllowed("http://localhost:8787/", nil))
        #expect(!isAllowed("http://127.0.0.1:9000/", "http://localhost:9000") && isAllowed("http://127.0.0.1:9001/", "http://localhost:9000"))
        #expect(BrowserAddress.isSameSite(URL(string: "http://localhost:3000/a")!, URL(string: "http://127.0.0.1:3000/b")!))
        #expect(!BrowserAddress.isSameSite(URL(string: "http://localhost:3000/a")!, URL(string: "http://localhost:3001/a")!))
        #expect(BrowserAddress.path(URL(string: "http://localhost:1/a?token=gizli&x=1#access_token=gizli")!) == "/a?token&x")
        #expect(BrowserAddress.path(URL(string: "http://localhost:1/#/profil?k=gizli")!) == "/#/profil")
    }
}
