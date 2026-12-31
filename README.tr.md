# Messengera

Claude Code sana ihtiyaç duyduğunda iPhone'un çalar.

[English](README.md) | Türkçe

Claude Code'da uzun bir iş başlatıp bilgisayarın başından kalkarsın. Claude'un sana bir şey sorması gerektiğinde telefonun çalar; arayan, oturumun adıdır. Claude durumu anlatır, sen konuşarak ya da dokunarak cevap verirsin, oturum kaldığı yerden devam eder.

Aramalar dışında her oturum telefonunda bir sohbettir. Claude'un yazdıklarını okur, gönderdiği fotoğraflara bakar, cevap yazar, istersen yeni bir oturum başlatırsın.

Üç parçayı da kendin çalıştırırsın: Mac'inde bir servis, sunucunda küçük bir aktarıcı ve Xcode ile derlediğin iPhone uygulaması. Mesajlar uçtan uca şifrelidir, sesin Mac'inde yazıya dökülür. Uygulama Türkçe ve İngilizce konuşur, iPhone'unun dilini izler.

## Gerekenler

- Apple Silicon işlemcili bir Mac, Xcode 27.1 ya da üstü, Homebrew
- Giriş yapılmış Claude Code
- iOS 17 ya da üstü bir iPhone, Face ID ya da Touch ID açık
- Ücretli Apple Developer hesabı ve bir APNs anahtarı (`.p8`)
- Aktarıcı için HTTPS adresi olan bir sunucu

## Kurulum

Ayrıntılı anlatım, her adımın kontrolüyle birlikte [README.md](README.md#installation) içinde (İngilizce). Kısaca:

```sh
git clone https://github.com/tayfunerbilen/messengera.git
cd messengera
brew install xcodegen whisper-cpp
```

1. **Aktarıcı:** `relay/` klasörünü sunucunda çalıştır ([relay/README.md](relay/README.md)).
2. **Mac:**

   ```sh
   cd core
   swift build -c release
   .build/release/era setup
   .build/release/era install
   mkdir -p ~/.local/bin && ln -sf ~/.era/bin/era ~/.local/bin/era
   era doctor
   ```

3. **iPhone:** `ios/Config/Local.xcconfig.example` dosyasını `ios/Config/Local.xcconfig` adıyla kopyala, içine `DEVELOPMENT_TEAM` ve `APP_ID` değerlerini yaz. `ios/` klasöründe `xcodegen` çalıştır, `EraMessenger.xcodeproj` dosyasını aç ve telefonuna kur.
4. **Eşleştirme:** Mac'te `era pair` yaz, çıkan kodu uygulamada okut. Sonra `era test-call` ile dene; bir kez de telefon kilitliyken.
5. **Eklenti:**

   ```sh
   claude plugin marketplace add tayfunerbilen/messengera
   claude plugin install callme@era-messenger
   ```

İstediğin oturumda `/callme on` yaz. Kapatmak için `/callme off`.

Aramalarda daha doğal Türkçe sesler için `era voice install` (yaklaşık 1,3 GB, `uv` gerekir).

## Bilmen gerekenler

- Claude'un seni araması bir kuraldır, kilit değildir. Onaysız asla olmaması gerekenler için Claude Code'un izin kurallarını (`ask` ya da `deny`) ayrıca kullan.
- Telefondan açılan yeni sohbet "Hiç sorma" ayarıyla başlar: Claude komutları izin istemeden çalıştırır. Başlatmadan önce değiştirebilirsin.
- Sesli onayda sesin sana ait olduğu denetlenmez.
- Cevapların yorumlanması Claude hesabının kullanımından harcar.

Sınırların, gizliliğin ve komutların tamamı: [README.md](README.md). Bir sorun olursa önce `era doctor` yaz. Sorularını ve önerilerini Türkçe de açabilirsin.

Lisans: [MIT](LICENSE)
