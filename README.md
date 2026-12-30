# Messengera

Claude Code bir işte sana ihtiyaç duyduğunda iPhone'un çalar. Arayan, oturumun adıdır. Claude durumu Türkçe anlatır, sen konuşarak ya da dokunarak cevap verirsin, oturum kaldığı yerden devam eder. Aynı oturumlarla telefondan yazışabilir, gönderdikleri fotoğraflara bakabilirsin.

```
Claude Code oturumu ── eklenti (plugin/)
        │
Messengera servisi, Mac'inde (core/) ── Whisper ile seni yazıya döker, Claude ile yorumlar
        │  uçtan uca şifreli
aktarıcı, sunucunda (relay/) ── yalnızca kapalı zarfları taşır
        │  uçtan uca şifreli
iPhone uygulaması (ios/) ── arama, sohbet, cevap düğmeleri
```

| Klasör | İçerik |
|---|---|
| `core/` | `era` komutu ve Mac'te arka planda çalışan servis (Swift) |
| `relay/` | Aktarıcı sunucu (Bun, SQLite) |
| `plugin/` | Claude Code eklentisi: `/callme` komutu ve `call_user` aracı |
| `ios/` | iPhone uygulaması (SwiftUI, CallKit) |
| `docs/` | [PROTOCOL.md](docs/PROTOCOL.md): parçaların konuşma sözleşmesi. [DESIGN.md](docs/DESIGN.md): uygulamanın tasarımı |

Ürünün adı Messengera; komutun (`era`), ayar klasörünün (`~/.era`) ve proje dosyalarının adı ilk günkü gibi kaldı.

## Gerekenler

- macOS, Xcode 27.1 ya da üstü, `brew install xcodegen whisper-cpp`
- İsteğe bağlı: `brew install ffmpeg`. Claude'un gönderdiği webm, mkv, avi, ogg gibi videolar ve sesler telefonda onunla açılır.
- Giriş yapılmış Claude Code (`claude auth login`)
- iOS 17 ve üstü bir iPhone, Face ID ya da Touch ID açık
- Ücretli Apple Developer hesabı ve bir APNs anahtarı (`.p8`). Anahtar olmazsa telefon yalnızca uygulama açıkken çalar.
- Aktarıcı için bir sunucu ve HTTPS adresi

## Kurulum

Sırayla ilerle; her adım bir öncekine dayanır.

### 1. Aktarıcı

Bir parola üret ve sakla: `openssl rand -base64 32`

`relay/` klasörünü sunucunda çalıştır. Docker, Caddy ve nginx için örnekler [relay/README.md](relay/README.md) içinde. Üç şeye dikkat et: `ERA_RELAY_SECRET` parolan olmalı, `/data` kalıcı bir disk olmalı, tek kopya çalışmalı.

Kontrol (adres örnektir, kendininkini yaz): `curl https://era.ornek.com/healthz` çıktısı `{"ok":true}` olmalı.

### 2. Mac

```sh
cd core
swift build -c release
.build/release/era setup      # aktarıcı adresi, parolası, .p8 dosyası ve ses modeli (1,6 GB) sorulur
.build/release/era install    # servisi ~/.era altına kurar, Mac açılınca kendiliğinden başlar
mkdir -p ~/.local/bin && ln -sf ~/.era/bin/era ~/.local/bin/era
era doctor
```

`era` bulunamazsa `~/.local/bin` klasörü `PATH` içinde değildir: ekle ya da `era` yerine `~/.era/bin/era` yaz.

Bu aşamada `doctor` yalnızca telefon ve eklenti için uyarmalı.

İsteğe bağlı: `era voice install` aramalarda konuşan daha doğal Türkçe sesler kurar (yaklaşık 1,3 GB, `uv` gerekir). `core/Tools/ear/build.sh` ikinci bir ses tanıyıcı kurar.

### 3. iPhone

`ios/project.yml` içindeki takım kimliğini (`DEVELOPMENT_TEAM`) ve uygulama kimliğini kendi Apple Developer hesabına göre değiştir. Uygulama kimliği dosyada birkaç yerde geçer; hepsini birlikte değiştir.

```sh
cd ios
xcodegen
open EraMessenger.xcodeproj
```

Xcode'da iPhone'unu seç ve çalıştır (Cmd+R). Telefon güvenmediğini söylerse Ayarlar > Genel > VPN ve Aygıt Yönetimi bölümünden geliştirici hesabına izin ver.

### 4. Eşleştirme

Mac'te `era pair` yaz, uygulamada "Kodu okut"a dokunup QR kodunu okut ve istenen izinleri ver. Kod 10 dakika geçerlidir ve gizlidir. Sonra:

```sh
era test-call
```

Telefon çalmalı, cevabın terminalde görünmeli. Bunu bir kez telefon **kilitliyken** de dene.

### 5. Claude Code eklentisi

```sh
claude plugin marketplace add /tam/yol/era-messenger
claude plugin install callme@era-messenger
```

## Kullanım

İstediğin oturumda `/callme on` yaz; oturumun ortasında da olur. Kapatmak için `/callme off`, duruma bakmak için `/callme durum`. Ayar oturuma özeldir. Ayrıntılar: [plugin/README.md](plugin/README.md).

**Telefon ne zaman çalar?** Claude bir şeyi göndermeden, yayımlamadan ya da silmeden önce; kararı sen vermen gerektiğinde; bir tasarım bakılmaya hazır olduğunda; izin, soru ya da plan penceresi açıldığında; işi bir soruyla bitirdiğinde. Kullanım sınırı ya da bir hata oturumu durdurursa telefon çalmaz, sohbete tek satır yazılır.

**Bir soru seni bir kez böler.** Telefon çalacaksa bildirimi sessiz düşer; açmazsan aynı bildirim sesli olarak "Cevapsız sesli arama"ya döner. Sessize aldığın sohbet hiç ses çıkarmaz.

**Bilgisayar başındaysan** pencereyi oradan cevapla. `call_user` için 5, diğerleri için 15 saniye beklenir; o sürede cevaplarsan telefon çalmaz.

**Aramada** cevabını söyle, soru sor ya da yeni bir talimat ver ("önce rengi mavi yap"). Karardan başka söylediklerin de ("bir de testleri çalıştır") oturuma gider; telefonu kapatman onları silmez. Oturuma 7 gün içinde ulaşamazsa sohbette yazar.

| Risk | Örnek | Aramada | Ekranda |
|---|---|---|---|
| Düşük | tasarım yorumu, seçenek seçme | tek net cevap | düğme |
| Orta | form gönderme, commit | net cevap ya da geri okumaya "evet" | düğme |
| Yüksek | silme, ödeme, canlıya alma, force push, müşteriye mesaj | soruyu sonuna kadar duyduysan ve ne olacağını soru söylüyorsa tek "evet" yeter; yoksa ne olacağı bir kez okunur ("Eski tabloyu siliyorum. Onaylıyor musun?") | düğme ve Face ID |

"Hayır" her düzeyde hemen geçerlidir. İki riskli iş okunur ve sen yalnızca birini onaylarsan ("silmeyi onaylıyorum") yalnızca o yapılır; bölünemeyen bir izinde kalanı ayrıca sorulur. Bildirimden yalnızca düşük ve orta riskli, metni eksiksiz görünen sorulara cevap verilebilir.

**Açmazsan ya da kapatırsan** hiçbir şey onaylanmış sayılmaz, soru sohbette bekler. Cevapsız arama 2 ve 10 dakika sonra yinelenir. Reddedersen o oturum 30 dakika aramaz. Sorular 24 saat sonra kapanır.

**Sen de arayabilirsin.** Sohbetteki telefon düğmesine dokun. Bekleyen bir soru varsa önce o konuşulur, sonra ne istediğini söylersin.

**Sohbetten yazdıkların** oturuma senin mesajın olarak girer; Claude çalışıyorsa işi bitince okur. Fotoğraf, video ve sesli mesaj da gönderebilirsin; video 14 MB'a sığacak kadar küçültülür (en fazla 15 dakika) ve Claude onu kareler halinde görür. Bekleyen bir izne yazarak verdiğin cevap talimattır, izin yerine geçmez. Claude işini bir soruyla bitirip durduysa yazdığın o sorunun cevabıdır.

**Telefondan yeni sohbet:** "+" düğmesine dokun, projeyi seç, istersen ilk mesajını yaz. Oturum Mac'indeki Claude uygulamasında, izin soran modda ve aramalar açık olarak başlar. Yalnızca Claude'u daha önce kullandığın klasörler çıkar; birden fazla Claude açıksa hesabı da seçersin. macOS ilk seferde Mac'inde izin isteyebilir (proje klasörü, birden fazla Claude varsa onu denetleme); telefon o sırada bunu söyler.

**Mac'te açtığın sohbetler de kendiliğinden gelsin** istersen Ayarlar'dan "Yeni sohbetler kendiliğinden gelsin"i aç. Kapalıyken her oturumda `/callme on` yazarsın.

Claude dışından da kullanabilirsin:

```sh
era call "Yayına alayım mı?" --summary "Testler geçti." && ./yayinla.sh
era message "Yedek tamam" --image rapor.png
```

`era call` yalnızca onay ya da cevap gelince 0 ile çıkar. Evet/hayır sorusunda bu zincir güvenlidir; seçenekli soruda hangisinin seçildiğine bak.

## Sorun çıkarsa

Önce `era doctor`. Neyin eksik olduğunu ve hangi komutun düzelteceğini yazar. Günlük: `era logs -f`; konuşmaların ve komutların içeriği günlüğe yazılmaz.

| Belirti | Yapılacak |
|---|---|
| Telefon yalnızca uygulama açıkken çalıyor | Bildirim anahtarı eksik ya da reddediliyor. `era setup` ile yeniden gir, sonra uygulamayı bir kez aç. |
| Telefon hiç çalmıyor | `/callme durum` açık mı? `era status` telefonu bağlı gösteriyor mu? Telefonda Odak açık olabilir. |
| Aktarıcı cevap vermiyor | Sunucudaki süreci ve HTTPS adresini kontrol et. Mesajlar bekler, bağlantı dönünce gider. |
| Telefon "Yeniden bağla" diyor | Mac'inde `era pair` yaz, düğmeye dokunup kodu okut. |
| Seni yanlış anlıyor | Duyduğu cümle sohbette görünür; oradan yazarak ya da düğmeyle düzelt. |
| Aramada seni dinleyemediğini ya da yorumlayamadığını söylüyor | Whisper ya da Claude çalışmıyor. `era doctor`; giriş bittiyse `claude auth login`. |
| Face ID'yi yeniden tanıttın, ekrandan onay reddediliyor | Eski anahtar geçersiz oldu. `era pair` ile yeniden eşleştir. |
| Telefonu kaybettin | `era unpair`. Telefonun erişimi hemen kapanır. |

Kaldırmak için `era uninstall` ve `claude plugin uninstall callme@era-messenger`. Ayarlar `~/.era` içinde kalır.

## Dürüst sınırlar

- **Claude'un araması bir kuraldır, kilit değildir.** Kuralı atlayıp aramadan da işlem yapabilir. Onaysız asla olmaması gerekenler için Claude Code'un izin kurallarını (`ask` ya da `deny`) ayrıca kullan.
- **Otomatik testler gerçek aramanın yerini tutmaz.** Kilitli ekranda çalma, APNs, CallKit ve telefonun mikrofonu simülatörde sınanamıyor.
- **Risk düzeyi kelimelere ve komutlara bakar.** Bilmediği bir betiğin içini göremez; onaylamadan önce ayrıntıya bak.
- **Sesli onayda sesinin sana ait olduğu denetlenmez.** Aramayı açıp okunan işleme "evet" diyen herkes onaylamış olur.
- **Aynı iş için telefon ikinci kez çalabilir.** `bypassPermissions` dışındaki modlarda Claude Code ayrıca izin penceresi açabilir; aramadaki onayın onu kapatmaz.
- **Mac uyanık olmalı** ve aynı anda tek telefon eşleşir.
- Ses tanıma Mac'inde yapılır. Yazıya dökülen cevabın ve sorunun metni, yorumlanması için Claude'a gider ve hesabının kullanımından harcar.
- Aktarıcı içeriği göremez ama ne zaman, ne büyüklükte mesaj gittiğini görür.

## Geliştirme ve testler

```sh
cd core   && swift build --build-tests && swift test
cd relay  && bun test
cd plugin && npx -y -p typescript@5 tsc --noEmit -p . && claude plugin validate . && claude plugin test .
cd plugin && python3 test/e2e/e2e.py /tmp/callme      # gerçek Claude Code, sahte model ve sahte servis
cd ios    && xcodegen && xcodebuild test -scheme EraMessenger -destination 'platform=iOS Simulator,name=<simülatör>'
```

`era dev-phone --home <klasör>` telefon yerine geçen bir deneme aracıdır. Başka bir ayar klasörüyle çalışmak için `ERA_HOME` kullan. Alınan kodların lisansları: [THIRD_PARTY.md](THIRD_PARTY.md).
