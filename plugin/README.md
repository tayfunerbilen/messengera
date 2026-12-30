# callme

Claude Code bir işte sana ihtiyaç duyduğunda iPhone'unu arar. Claude durumu Türkçe anlatır, sen sesle ya da dokunarak cevaplarsın, oturum kaldığı yerden devam eder.

Eklenti yalnızca Claude Code tarafıdır. Aramayı ve sohbeti Mac'teki **Messengera** servisi (`era` komutu) ile iPhone uygulaması yapar.

## Kurulum

1. Messengera servisini kur ve telefonu eşleştir: `era install`, ardından `era pair`.
2. Eklentiyi kur (bir kez yeter):

   ```sh
   claude plugin marketplace add /tam/yol/era-messenger
   claude plugin install callme@era-messenger
   ```

Kurmadan, tek bir oturumda denemek için: `claude --plugin-dir /tam/yol/era-messenger/plugin`

Eklenti `era` komutunu sırayla şuralarda arar: `ERA_BIN` ortam değişkeni, `~/.era/bin/era`, `~/.local/bin/era`, `/opt/homebrew/bin/era`.

## Kullanım

| Komut | Ne yapar |
|---|---|
| `/callme on` | Bu oturumda aramaları açar. Oturumun ortasında da yazabilirsin. |
| `/callme off` | Kapatır, bekleyen aramaları geri çeker. |
| `/callme durum` | Açık mı, servis çalışıyor mu, telefon eşleşmiş mi gösterir. |
| `/callme burada` | Terminalde: bir alt ajanın telefona sorulan iznini burada cevaplamanı sağlar. |

Ayar oturuma özeldir; eklentiyi yeniden yükleyince ve `/resume` ile dönünce korunur. `/clear` ile başlayan yeni konuşmada kapalıdır. Kapalıyken eklenti `/callme` komutunu eklemek dışında hiçbir şey yapmaz.

## Telefon ne zaman çalar?

- **Claude sana sormak istediğinde.** Bir şey göndermeden ya da yayımlamadan önce, kararı sen vermen gerektiğinde, bir tasarım bakılmaya hazır olduğunda (fotoğraflar sohbete düşer). İlerleme bildirmek için aramaması söylenmiştir.
- **İzin penceresi açıldığında.** Komutun tamamı telefonda görünür.
- **Claude çoktan seçmeli soru sorduğunda** ya da **plan onayı beklediğinde.**
- **Claude senden bir şey bekleyerek durduğunda.** Son mesajda açık bir soru yoksa küçük bir model (haiku) mesajı okuyup karar verir; masaüstü uygulamasının "Needs your input" dediği durumlar da budur. Nadiren kaçırabilir ya da gereksiz çalabilir.
- **Mac'inde yalnızca orada cevaplanabilen bir pencere açık kaldığında** (örneğin bağlı bir hizmetin formu ya da girişi). Telefon iki saniye sonra haber verir, pencereyi Mac'te sen kapatırsın.
- **Telefondan verdiğin onay yetmediğinde.** Bazı kartları (örneğin iOS Simulator'a erişim) Claude uygulaması kendisi sorar. Telefon çalmaz; sohbete sesli bir satır düşer ve hangi aracın, hangi cihaz için beklediğini yazar. Kartta “Always allow” varsa bir kez seçmen yeter.

Bir hata ya da kullanım sınırı işi yarım bırakırsa telefon çalmaz. İş telefondan başladıysa sohbete "Kullanım sınırı doldu, 15.00'te açılacak. Yazdıklarını o zaman okur." gibi bir satır gelir; o arada yazdıkların saklanır ve sınır açılınca iletilir. Açık bir soru varsa açık kalır.

Claude sorudan sonra kendiliğinden devam ederse (örneğin arka plandaki bir komut bitince) eski soru telefonda kapanır; hâlâ cevap bekliyorsa yeniden sorulur. Aynı soru en çok üç kez sorulur, üçüncüsü cevaplanana kadar açık kalır.

İzin soran modlarda, aramada onayladığın bir iş için ardından bir izin penceresi de açılabilir ve telefon ikinci kez çalar. Eklenti sesli onayı kendiliğinden izne çevirmez: onayladığın iş ile çalışacak komutun aynı olduğunu bilemez.

### Telefondaki sohbetten yazarsan

Yazdıkların oturuma senin mesajın olarak girer.

- Claude'un cevabı sohbete, yazıldıkça ve paragraf paragraf ayrı balonlar olarak gelir. Araç çağrıları ve çıktıları gelmez.
- Üç nokta yalnızca sana bir cevap yazılırken görünür. Onun dışında kısa bir satır ne yapıldığını söyler, örneğin "Şu an: Testleri çalıştırıyor". Komutun kendisi, dosya yolları ve adresler o satırda görünmez.
- Cevaplar en son nereden yazdıysan oraya gelir: telefondan yazınca ya da bir soruyu telefondan cevaplayınca başlar, bilgisayarda bir şey yazınca durur. Telefondan başlayan bir iş sürerken bilgisayarda yazarsan o işin cevabı yine telefona gelir.
- Telefondan başlayan her iş sohbette bir şeyle biter: cevap, soru ya da "Mac'te durduruldu." gibi tek satır.
- Tek bir arama, izin ya da soru cevabını bekliyorsa mesajın onun cevabı sayılır. Bir izne yazarak karşılık vermek onay değildir, Claude'a talimat olarak gider. Claude bir soruyla durduysa yazdığın o sorunun cevabıdır.
- Birden çok arama bekliyorsa hangisini kastettiğin bilinemez; hiçbiri onaylanmaz, Claude yeniden sorar.
- Claude o sırada çalışıyorsa mesajı işin bir sonraki adımında okur; başına, sonradan sorulan hiçbir şeye onay olmadığı yazılır. Mavi tik, Claude'un mesajı gerçekten okuduğu anlamına gelir.
- "Hemen okusun" dersen adımın bitmesi beklenmez. Çalışan komut arka planda sürer, Claude önce mesajını okur.
- Claude'u Mac'te durdurduysan mesajın bekler; Mac'te bir şey yazınca iletilir. Bir saatten eski bir mesajın başına ne zaman yazıldığı eklenir.
- Gönderdiğin fotoğraflar Mac'te `~/.era/inbox` klasörüne kaydedilir. Claude onlara izin sormadan bakar, aramalar açık olduğu sürece.
- Sesli mesajların yazıya dökülmüş hali gider.

### Claude dosya verince

Aramalar açıkken Claude'un oturumda sana verdiği her dosya (`SendUserFile`) telefondaki sohbete de düşer: ses ve video uygulamada oynar, fotoğraf görünür, PDF gibi dosyalar dokununca açılır. Telefon çalmaz; bilgisayar başındaysan sessizce gelir.

- Bu aracın bulunmadığı yerde (terminal) Claude aynı işi eklentinin `send_files` aracıyla yapar. İzin penceresi açılmaz: dosya yalnızca senin eşleştirdiğin telefona gider.
- Uzun bir videonun hazırlanması bir dakikayı aşabilir. O sırada Claude çalışmayı ve yazmayı sürdürür, video hazır olunca gelir.
- Gönderilemeyen dosya (çok büyük, gizli bilgi içerebilir) tek satırla söylenir: telefondaysan sohbette, değilsen oturumda.

### Aramada

- Okunan işleme "evet" demen onaydır; Claude'a neyin okunup onaylandığı aynen iletilir ve bir daha sormaması söylenir.
- İki riskli işlem okunur ve sen yalnızca birini onaylarsan ("silmeyi onaylıyorum") yalnızca o onaylanır; Claude'a neyin onaylanmadığı da yazılır. Bölünemeyen bir izinde kalan kısım bir kez daha sorulur.
- Oturumu sen arayıp iş verebilirsin. Söylediklerin "[Telefonda söyledi]" diye başlayan bir mesajla gelir ve bekleyen bir iznin ya da sorunun cevabı sayılmaz.

## Bilgisayar başındaysan

İzin penceresini buradan cevaplayabilirsin; telefondaki soru kapanır. Arama sürerken:

- **Terminalde** doğrudan yazabilir ya da Esc'e basabilirsin.
- **Masaüstü uygulamasında** önce Claude'u durdur, sonra yaz. Durdurmadan yazdığın mesaj sıraya girer ve arama bitene kadar okunmaz.

Terminalde bir alt ajanın izin penceresi, telefondaki sorusu kapanana kadar açılmaz. Buradan cevaplamak için `/callme burada` yaz ya da Claude'a herhangi bir mesaj gönder.

## Güvenlik

- Eklenti kendiliğinden hiçbir şeyi onaylamaz. Tek istisna, telefondan gönderdiğin fotoğrafın (`~/.era/inbox/<kimlik>.jpg`) okunmasıdır. Cevapsız, reddedilen ya da kopan arama onay sayılmaz ve Claude'a bu açıkça söylenir.
- Servis çalışmıyorsa bunu bir kez söyler, Claude Code her zamanki gibi çalışır.
- Bir şeyi göndermeden önce araması Claude'un kurala uymasına bağlıdır, teknik bir engel değildir. `bypassPermissions` modunda kesin bir engel istiyorsan Claude Code'un izin kurallarını kullan.

## Geliştirme

```sh
claude plugin validate .                        # manifest ve kancalar
claude plugin test .                            # birim testleri
python3 test/e2e/e2e.py /tmp/callme             # gerçek Claude Code, sahte model ve sahte era (python3 ve node gerekir)
python3 test/model/run.py /tmp/callme form      # gerçek model; hesabının kullanımından harcar
```

`desktop_` ile başlayan uçtan uca testler Claude Code'u masaüstü uygulaması gibi, terminalsiz çalıştırır. Adında `engine_` geçenler eklentiyi değil, Claude Code'un çalışan bir işe dışarıdan gelen mesajı nasıl aldığını sınar (`test/e2e/probe`). Başka bir Claude Code sürümüyle denemek için `E2E_CLAUDE` değişkenine programın yolunu yaz. `E2E_JOBS`, aynı anda kaç oturum açılacağını belirler (4).

`SendUserFile` yalnızca hesapla açılan oturumlarda bulunduğu için uçtan uca testlerde yerine `test/e2e/hands-over` geçer.

Uçtan uca testler sürerken eklentinin dosyalarını değiştirme: çalışan oturumlar eklentiyi yeniden yükler.

`test/fake-era`, servisin yerine geçen betiktir. Cevapları `FAKE_ERA_DIR` klasöründeki `script.json` dosyasından okur, her çağrıyı `log.jsonl` dosyasına yazar.

| Dosya | İçerik |
|---|---|
| `hooks/register.ts` | Kancalar ve akış |
| `hooks/session.ts` | Kancalar dışında, oturum boyunca yapılanlar |
| `hooks/era.ts` | `era` komutuyla konuşma |
| `hooks/prompts.ts` | Telefondan gelen sözleri sırayla, birer kez oturuma iletir |
| `hooks/activity.ts` | Oturumun ne yaptığı ve telefondaki satırı |
| `hooks/live.ts` | Bunu adım adım izler: üç nokta ne zaman başlar, ne zaman biter |
| `hooks/reporter.ts` | Son durumu, servis alana kadar bildirir |
| `hooks/endings.ts` | İşin sonundaki satırlar ve kullanım sınırının saati |
| `hooks/bubbles.ts` | Yazılan metni sohbet balonlarına böler |
| `hooks/requests.ts` | Telefona giden istek ve dönen karar |
| `hooks/words.ts` | Claude'un okuduğu bütün metinler |
