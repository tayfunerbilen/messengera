import EraCore
import Testing
@testable import EraVoice

func request(_ kind: RequestKind, risk: Risk = .medium, prompt: String = "", summary: String = "", title: String = "", detail: String? = nil, tool: String? = nil,
             choices: [Choice] = [], questions: [Question] = [], images: Int = 0) -> EraRequest {
    EraRequest(sessionId: "s", sessionName: "era", kind: kind, risk: risk, title: title, summary: summary, prompt: prompt, detail: detail, toolName: tool, choices: choices, questions: questions,
               attachments: (0..<images).map { Attachment(id: "\($0)", number: $0 + 1, name: "a.png", mime: "image/png", size: 1) }, expiresAt: .now + 60_000)
}

@Suite struct ComposerTests {
    private func opening(_ r: EraRequest) -> String { Composer(request: r).opening() }
    private func approval(_ r: EraRequest) -> String { Composer(request: r).approval() }

    @Test func call() {
        let r = request(.call, prompt: "Formu Ahmet Bey'e göndereyim mi?", summary: "Başvuru formunu **doldurdum**.", images: 2)
        #expect(opening(r) == "Başvuru formunu doldurdum. Sohbete 2 fotoğraf ekledim. Birinden söz ederken numarasını söyle, örneğin 2 numaralı fotoğraf. Formu Ahmet Bey'e göndereyim mi?")
        #expect(approval(r) == "Formu Ahmet Bey'e gönderiyorum.")
        let c = request(.call, prompt: "Hangi renk?", choices: [Choice(id: "a", label: "Mavi"), Choice(id: "b", label: "Yeşil")])
        #expect(opening(c) == "Hangi renk? Seçenekler: Birinci, Mavi. İkinci, Yeşil.")
    }

    @Test func onlyPicturesAreCalledPictures() {
        func added(_ mimes: String...) -> String {
            var r = request(.call, prompt: "Beğendin mi?")
            r.attachments = mimes.enumerated().map { Attachment(id: "\($0)", number: $0 + 1, name: "a", mime: $1, size: 1) }
            return opening(r)
        }
        #expect(added("video/mp4") == "Videoyu sohbete ekledim. Beğendin mi?")
        #expect(added("audio/mpeg") == "Ses kaydını sohbete ekledim. Beğendin mi?")
        #expect(added("video/mp4", "video/mp4") == "Sohbete 2 video ekledim. Beğendin mi?")
        #expect(added("video/mp4", "image/png") == "Sohbete 2 dosya ekledim. Beğendin mi?")
        #expect(added("image/png", "video/mp4", "image/png") == "Sohbete 3 dosya ekledim. Birinden söz ederken numarasını söyle, örneğin 3 numaralı fotoğraf. Beğendin mi?")
    }

    @Test func permissionDescribesInsteadOfReading() {
        let r = request(.permission, detail: "git add -A && git commit -m \"x\" && git push --force origin main", tool: "Bash")
        let text = opening(r)
        #expect(text.hasPrefix("Force push yapıp uzaktaki geçmişi ezmek"))
        #expect(text.hasSuffix("istiyorum. İzin veriyor musun?"))
        #expect(!text.contains("--force"))
        #expect(approval(request(.permission, detail: "git commit -m x && git push", tool: "Bash")) == "Commit atmama ve push etmeme izin veriyorsun.")
        #expect(approval(request(.permission, detail: "rm -rf build", tool: "Bash")) == "Build adlı öğeyi silmeme izin veriyorsun.")
        #expect(approval(request(.permission, detail: "cd app && npm test", tool: "Bash")) == "Testleri çalıştırmama izin veriyorsun.")
        #expect(approval(request(.permission, detail: "/a/b/HomeView.swift", tool: "Edit")) == "HomeView.swift dosyasını değiştirmeme izin veriyorsun.")
        // A dangerous step is never hidden behind harmless ones.
        #expect(approval(request(.permission, detail: "a1; b2; c3; d4; rm x", tool: "Bash")).hasPrefix("X adlı öğeyi silmeme"))
    }

    @Test(arguments: [
        ("Dosyaları sileyim mi?", "Dosyaları siliyorum."), ("Teste başlayayım mı?", "Teste başlıyorum."), ("Rengi mavi yapayım mı?", "Rengi mavi yapıyorum."), ("Paketi yükleyeyim mi?", "Paketi yüklüyorum."),
        ("Dosyayı buraya koyayım mı?", "Dosyayı buraya koyuyorum."), ("Kaydı okuyayım mı?", "Kaydı okuyorum."), ("Sürümü deploy edeyim mi?", "Sürümü deploy ediyorum."),
        ("Commit atayım mı?", "Commit atıyorum."), ("Ona söyleyeyim mi?", "Ona söylüyorum."),
        ("Formu göndermemi onaylıyor musun?", "Formu göndermemi onaylıyorsun."), ("Form gönderilsin mi?", "“Form gönderilsin mi?” soruma olumlu cevap veriyorsun."),
        ("Dosyaları silmeyeyim mi?", "“Dosyaları silmeyeyim mi?” soruma olumlu cevap veriyorsun."),
    ]) func statements(_ q: String, _ s: String) { #expect(Composer.statement(from: q) == s) }

    @Test func emptyQuestionsUseTheTitle() {
        #expect(approval(request(.call, prompt: "Onaylıyor musun?", title: "Formu gönder")) == "“Formu gönder” için onay veriyorsun.")
        #expect(approval(request(.call, prompt: "Devam edeyim mi?", summary: "Fatura taslağı hazır. Bekliyorum.")) == "“Fatura taslağı hazır” için onay veriyorsun.")
    }

    /// A yes covers all questions, so the read-back names them all.
    @Test func severalQuestionsAreAllReadBack() {
        #expect(approval(request(.call, prompt: "Formu bütün bayilere göndereyim mi? Sonra raporu kaydedeyim mi?")) == "Formu bütün bayilere gönderiyorum. Sonra raporu kaydediyorum.")
        #expect(approval(request(.call, prompt: "Formu göndereyim mi? Onaylıyor musun?")) == "Formu gönderiyorum.")
        let long = "Formu göndereyim mi? " + String(repeating: "Uzun bir açıklama. ", count: 30) + "Raporu kaydedeyim mi?"
        #expect(approval(request(.call, prompt: long)) == "Formu gönderiyorum. Raporu kaydediyorum.")
    }

    @Test func stoppedTurnsGoStraightToTheMatter() {
        let r = request(.stopped, prompt: "Devam edeyim mi?", summary: "Testler geçti.", title: "Cevabını bekliyor", detail: "Testler geçti.\n\nSırada yeni ekran var. Devam edeyim mi?")
        #expect(opening(r) == "Testler geçti. Devam edeyim mi?")
        #expect(approval(r) == "Son mesajımda yazdıklarım için onay veriyorsun.")
        #expect(opening(request(.talk, prompt: "Merhaba, seni dinliyorum.")) == "Merhaba, seni dinliyorum.")
        #expect(Composer(request: request(.talk, prompt: "Merhaba, seni dinliyorum.")).opening(greets: false) == "Başka bir şey var mı?")
    }

    /// Before something that cannot be taken back the user hears what it is, never only that they agree.
    @Test func riskyApprovalsNameTheAction() {
        func risky(_ r: EraRequest) -> String { Composer(request: r).riskyApproval() }
        #expect(risky(request(.stopped, prompt: "Eski tabloyu sileyim mi?", summary: "Testler geçti.")) == "Eski tabloyu siliyorum.")
        for prompt in ["Devam edeyim mi?", "Nasıl devam edeyim?", "Onaylıyor musun?"] {
            for kind in [RequestKind.stopped, .call] {
                #expect(risky(request(kind, prompt: prompt, summary: "Sırada eski tabloyu silmek var", title: "Cevabını bekliyor")) == "Şunun için onay veriyorsun: Sırada eski tabloyu silmek var.")
            }
        }
        #expect(risky(request(.plan, summary: "Taşıma", detail: "1. Testleri yaz.\n2. Eski tabloları sil.\n3. Belgeleri güncelle."))
                == "Planı onaylıyorsun, ben de uygulamaya başlıyorum. Planda şunlar da var: 2. Eski tabloları sil.")
        #expect(risky(request(.permission, detail: "rm -rf build", tool: "Bash")) == "Build adlı öğeyi silmeme izin veriyorsun.")
    }

    /// Every step that cannot be taken back is named, whatever else the command does.
    private static let commands: [(String, [String])] = [
        ("rm -rf build && git push --force && npm publish && dropdb prod && ls && npm install", ["build", "force push", "yayınla", "prod veritabanını sil"]),
        ("a1; b2; c3; d4; rm x; dropdb y; rm z; npm publish", ["x adlı", "y veritabanını", "z adlı", "yayınla", "4 komut daha"]),
        ("rm -rf node_modules ~/Documents", ["node_modules", "documents", "sil"]),
        ("aws s3 rm s3://prod --recursive", ["prod adlı öğeyi sil"]),
        ("aws ec2 terminate-instances --region eu --instance-ids i-1", ["terminate instances", "sil"]),
        ("mongosh shop --eval 'db.dropDatabase()'", ["veritabanını", "sil"]),
        ("redis-cli flushall", ["veritabanı", "sil"]),
        ("npx prisma migrate reset --force", ["veritabanını sıfırla"]),
        ("python3 -c \"import shutil; shutil.rmtree('x')\"", ["kodla", "sil"]),
        ("curl -X DELETE https://api.example.com/customers/42", ["api.example.com", "customers 42", "sil"]),
        ("psql shop -c 'DROP TABLE users'", ["users tablosunu sil"]),
        ("psql shop -c 'delete from orders where id < 5'", ["orders tablosundan kayıt sil"]),
        ("cat .env", ["gizli", ".env"]),
        ("xargs rm < list.txt", ["birden çok dosyayı sil"]),
        ("rm -rf ~", ["diskin tamamını sil"]),
        ("git push --force && ssh host 'rm -rf /srv'", ["force push", "srv adlı", "geri alınamayabilir"]),
        ("printenv", ["gizli"]),
        ("kubectl delete namespace prod", ["delete namespace prod"]),
        ("frobnicate --purge all", ["frobnicate", "geri alınamayabilir"]),
    ]
    @Test(arguments: commands) func aDangerousCommandIsNamedInFull(_ command: String, _ words: [String]) {
        #expect(RiskPolicy.assess(kind: .permission, toolName: "Bash", detail: command) == .high)
        let s = Composer(request: request(.permission, risk: .high, detail: command, tool: "Bash")).riskyApproval()
        for w in words { #expect(Text.folded(s).contains(Text.folded(w)), "\(w) in: \(s)") }
    }

    @Test func dangerousToolsAreNamedToo() {
        func risky(_ tool: String, _ detail: String) -> String { Composer(request: request(.permission, risk: .high, detail: detail, tool: tool)).riskyApproval() }
        #expect(risky("mcp__supabase__execute_sql", "mcp__supabase__execute_sql\n{\"query\": \"DROP TABLE users\"}") == "Supabase aracında users tablosunu silmeme izin veriyorsun.")
        #expect(risky("Read", "/a/.env") == "Gizli bilgiler içeren .env dosyasını okumama izin veriyorsun.")
        #expect(risky("mcp__crm__revoke_all", "{}").contains("geri alınamayabilir"))
        #expect(!risky("mcp__crm__delete_customer", "{}").contains("geri alınamayabilir"))
    }

    /// The danger is taken from the whole message, not from its first lines, and never cut off without a word.
    @Test func theRiskyStepIsReadOutWhereverItStands() {
        func risky(_ kind: RequestKind, _ prompt: String, _ detail: String) -> String { Composer(request: request(kind, risk: .high, prompt: prompt, detail: detail)).riskyApproval() }
        let report = "Giriş ekranını yeniledim. " + String(repeating: "Renkleri de tek tek gözden geçirdim. ", count: 20)
        let end = "Sırada canlı veritabanındaki orders tablosunu kaldırmak var."
        for prompt in ["Devam edeyim mi?", "Bu adımları uygulayayım mı?", "Hemen başlayayım mı?", "Bunu ben halledeyim mi?"] {
            for kind in [RequestKind.stopped, .call] {
                let s = risky(kind, prompt, report + end + " " + prompt)
                #expect(s.contains("orders tablosunu kaldırmak") && !s.contains("Renkleri"), "\(s)")
            }
        }
        // The question names it: nothing is added.
        #expect(risky(.stopped, "Eski tabloyu sileyim mi?", report + end) == "Eski tabloyu siliyorum.")
        // Two sentences make the danger only together.
        #expect(risky(.stopped, "Göndereyim mi?", "Teklif maili hazır. Göndereyim mi?") == "Şunun için onay veriyorsun: Teklif maili hazır. Gönderiyorum.")
        #expect(risky(.stopped, "Kaldırayım mı?", "Kullanılmayan 3 tablo var. Kaldırayım mı?") == "Şunun için onay veriyorsun: Kullanılmayan 3 tablo var. Kaldırıyorum.")
        let many = (1...12).map { "Production veritabanındaki \($0) numaralı eski müşteri tablosunu bütün kayıtlarıyla birlikte sileceğim." }.joined(separator: " ")
        #expect(risky(.stopped, "Devam edeyim mi?", many).contains("riskli adım daha var"))
        #expect(risky(.plan, "", many).contains("riskli adım daha var"))
    }

    @Test func aQuestionIsAskedOnce() {
        let stopped = request(.stopped, prompt: "Göndereyim mi?", summary: "Formu doldurdum. Göndereyim mi?", detail: "Formu doldurdum. Göndereyim mi?")
        #expect(opening(stopped) == "Formu doldurdum. Göndereyim mi?")
        #expect(opening(request(.call, prompt: "Göndereyim mi?", summary: "Göndereyim mi?")) == "Göndereyim mi?")
    }

    @Test func remoteScriptsAreNamed() {
        #expect(approval(request(.permission, detail: "ssh prod <<'EOF'\nrm -rf /var/www\nEOF", tool: "Bash")).contains("www adlı öğeyi silmeme"))
    }

    @Test func plainYesNo() {
        func plain(_ p: String) -> Bool { Composer(request: request(.call, prompt: p)).isPlainYesNo }
        #expect(plain("Göndereyim mi?"))
        #expect(plain("Should I send it?"))
        #expect(!plain("Göndereyim mi, bekleyeyim mi?"))
        #expect(!plain("Sileyim mi yoksa kalsın mı?"))
        #expect(!plain("Hangi renk olsun?"))
        #expect(!plain("Göndermeyeyim mi?"))
        #expect(!plain("Ne yapayım?"))
    }

    @Test func questionsAndPlans() {
        let q = [Question(id: "Hangi veritabanı?", choices: [Choice(id: "1", label: "SQLite"), Choice(id: "2", label: "Postgres")]),
                 Question(id: "Hangi testler?", choices: [Choice(id: "1", label: "Birim"), Choice(id: "2", label: "Uçtan uca")], allowsMultiple: true)]
        #expect(opening(request(.question, questions: q)) == "2 sorum var. Birinci soru: Hangi veritabanı? Seçenekler: Birinci, SQLite. İkinci, Postgres.")
        #expect(Composer(request: request(.question, questions: q)).question(1).hasSuffix("Birden fazlasını seçebilirsin."))
        #expect(opening(request(.plan, summary: "Yeni ekranı ekliyorum", detail: "# Plan")) == "Bir plan hazırladım. Yeni ekranı ekliyorum. Planın tamamı sohbette. Planı onaylıyor musun?")
        // Without a summary the call still says what it is about.
        #expect(opening(request(.question, questions: [q[0]])) == "Bir sorum var. Hangi veritabanı? Seçenekler: Birinci, SQLite. İkinci, Postgres.")
        #expect(opening(request(.plan, detail: "# Plan")) == "Bir plan hazırladım. Planın tamamı sohbette. Planı onaylıyor musun?")
    }

    @Test func speakable() {
        #expect(Text.speakable("## Başlık\n- `a.swift` bitti\n```\nkod\n```\nBak: https://www.example.com/x/y") == "Başlık. a.swift bitti. Bak: example.com")
        #expect(Text.speakable(String(repeating: "Bir cümle. ", count: 100), limit: 50).count <= 50)
    }

    @Test func theNameComesFirst() {
        func said(_ summary: String, _ m: Manner) -> String { Manner.$override.withValue(m) { EraVoice.opening(of: request(.call, prompt: "Göndereyim mi?", summary: summary)) } }
        let m = Manner(name: "Tayfun")
        #expect(said("Yeni logo hazır.", m) == "Tayfun, yeni logo hazır. Göndereyim mi?")
        #expect(said("İki şey kaldı.", m) == "Tayfun, iki şey kaldı. Göndereyim mi?")
        #expect(said("Ahmet Bey'e formu hazırladım.", m).hasPrefix("Tayfun, Ahmet Bey'e"))
        #expect(said("CallView bitti.", m).hasPrefix("Tayfun, CallView"))
        #expect(said("Tayfun, yeni logo hazır.", m) == "Tayfun, yeni logo hazır. Göndereyim mi?")
        #expect(said("Yeni logo hazır.", Manner(name: "Tayfun", style: .brief)) == "Yeni logo hazır. Göndereyim mi?")
        #expect(said("Sorunu çözdüm, sana bıraktım.", Manner(name: "Tayfun Bey", style: .formal)) == "Tayfun Bey, sorunu çözdüm, size bıraktım. Göndereyim mi?")
    }

    @Test func nobodySaysHelloOrGoodbye() {
        func with<T>(_ m: Manner, _ f: () -> T) -> T { Manner.$override.withValue(m, operation: f) }
        #expect(with(Manner(name: "Tayfun")) { Manner.pickUp } == "Efendim Tayfun?" && with(Manner()) { Manner.farewell } == "")
        #expect(with(Manner(name: "Tayfun Bey", style: .formal)) { Manner.pickUp + Manner.farewell } == "Buyurun Tayfun Bey, sizi dinliyorum. İyi günler Tayfun Bey.")
        for s in Manner.Style.allCases { #expect(!with(Manner(name: "Ada", style: s)) { Manner.pickUp + Manner.farewell }.contains("Merhaba")) }
    }

    @Test func aFormalQuestionWithoutAnActionIsReadBackToo() {
        for q in ["Onaylıyor musun?", "Sana uygun mu?", "Ne dersin?"] {
            Manner.$override.withValue(Manner(style: .formal)) { #expect(Composer.statement(from: Manner.politely(q, isOurs: false)) == nil, "\(q)") }
        }
        #expect(Composer.statement(from: "Formu gönderiyor musunuz?") == "Formu gönderiyorsunuz.")
        #expect(Manner.$override.withValue(Manner(name: "Ada")) { Manner.address("Instagram görselleri hazır.", names: "") } == "Ada, Instagram görselleri hazır.")
    }
}
