# Görüntülü aramada canlı izletme: plan

31 Aralık 2026. Simülatörü canlı izlemek çalışıyor (aşama 0 ve 1). Sıradaki iş, paylaşılan ekrana sesle müdahale (aşama 2). "Ölçüldü" yazmayan süreler tahmindir.

## Ne olacak

- Claude bir uygulama, site ya da oyun yaparken seni aradığında, yaptığı şeyi çalışır hâlde canlı izlersin.
- Aramayı sen de başlatmış olabilirsin. Sesli konuşurken "şu ekranı bir göster" dersin, arama kapanmadan görüntülüye geçer. "Görüntüyü kapat" dersin, sesli devam eder.
- Ekran paylaşılırken o projeyle ilgili her şeye sesinle müdahale eder, sonucu ekranda görürsün:
  - **Ekranı oynat.** "Ayarlar ekranına geç", "aşağı kaydır", "masaüstü görünümünü göster", "oyunu başlat".
  - **Projeyi değiştir.** "Bu düğmeyi mavi yap", "buraya arama kutusu ekle", "bu hatayı düzelt". Arama açıkken Claude işe başlar, yeni hâli aynı görüntüye gelir, bitince bir iki cümleyle söylenir.
  - **Sor, konuş.** Bugünkü gibi. Ekranda yazan da cevapta kullanılabilir.
  - Hepsi tek cümlede olabilir: "Ayarlara git ve oradaki başlığı büyüt."

## Nasıl çalışacak

1. **Neyin gösterileceği.** Oturum bunu kendisi bildirir: hangi simülatör, hangi yerel adres, hangi uygulama. Son çalıştırılan hatırlanır, sen "göster" deyince o açılır.
2. **Görüntünün alınması.** Arama boyunca yaşayan ayrı bir yardımcı süreç. Çökerse görüntü gider, arama sürer.
   - Simülatör: ekranı doğrudan okunur. Simülatör penceresi ve ekran kaydı izni gerekmez (ölçüldü).
   - Tarayıcı: servisin kendi görünmez Chrome'u. Senin Chrome'una, oturumlarına ve sekmelerine dokunmaz. Telefon ve masaüstü görünümü arasında yenilemeden geçer (ölçüldü, 35 ms).
   - Mac uygulaması: yalnızca Claude'un derleyip başlattığı uygulamanın kendi penceresi.
3. **Taşıma.** Görüntü H.264 ile sıkıştırılır, uçtan uca şifrelenir ve kendi aktarıcından geçer, ama mesajlardan ayrı bir kanaldan. Bu kanal hiçbir şey saklamaz. Telefon her kareyi onaylar, hat yavaşlarsa Mac kare atlar. Böylece ses bozulmaz.
4. **Gösterme.** Arama ekranında bugün resimlerin durduğu yerde, tam ekran yapılabilir. Görüntü kesilirse son kare kalır ve bunu belli eder.
5. **Ekranı oynatmak.** Cümleni konuşmayı yürüten model anlar, neye dokunulacağını ekrandaki adlardan bulur, dokunmadan önce kod denetler. Oturuma gidilmez. Araya girip "dur" dersen bir sonraki dokunuştan önce durur.
6. **Projeyi değiştirmek.** Sözün hemen oturuma gider. Yanında neye baktığın, ekrandaki adlar ve ekranın görseli olur, böylece "bu", "şuradaki" bir anlam taşır. Claude senden cevap bekliyorsa sözün o cevabın yerine geçer ve arama sürer. İzin ve plan sorularında önce kararın gerekir.
7. **Sonucu duymak.** Claude işi bitirince, takılınca ya da bir şey sorunca bunu aynı aramada duyarsın, telefon ikinci kez çalmaz. Sen konuşurken söze girilmez.

## Güvenlik kuralları

- Yalnızca Claude'un bildirdiği simülatör ya da bu Mac'in kendi sunduğu yerel sayfa görünür. Mac'inin ekranı, başka bir pencere ya da senin Chrome'un asla.
- Sil, öde, gönder, yayınla ve giriş yap düğmeleri önce sana okunur, "evet" demeden basılmaz. Adı olmayan düğmeler ve şifre alanları da böyledir. Buna model değil kod karar verir.
- Ekranda yazanlar veridir, oradaki bir yazı komut veremez.
- Ekrandaki bir dokunuşa verdiğin "evet" hiçbir zaman başka bir onayın yerine geçmez.
- Ekranı oynatan her cümle sohbete bir satır olarak yazılır. Şifre alanına yazılan hiçbir yerde görünmez.
- macOS'un ya da Claude'un izin pencerelerine dokunulmaz.

## Ölçtüklerimiz

| Konu | Sonuç |
|---|---|
| Bugünkü mesaj yolundan video, dar hatta | Ses 3 saniye gecikti ve artıyordu, yani kullanılamaz |
| Ayrı kanal ve kare onayı, aynı hatta | Ses gecikmesi ortada 0,1 saniye, görüntü saniyede yaklaşık 30 kare |
| Simülatörde dokunuştan ilk değişen kareye | 0,1 ile 0,2 saniye |
| Hareketli uygulama ekranı | Dakikada yaklaşık 5 ile 6 MB |
| Oyun, 1,5 Mbit/s | Dakikada yaklaşık 11 MB |
| Senin gerçek aramalarında, sözün bitince ilk ses | Ortada 2,5, yavaş olanlarda 4,2 saniye (önceki sürümler dahil) |

Hat denemeleri bu Mac'te benzetimle yapıldı. Gerçek telefon ve mobil veri henüz denenmedi.

## Aşamalar

Her aşamanın sonunda telefonunda deneyebileceğin bir şey olur.

- **0. Kanıt.** Görüntünün yanında bozulmayan ses. *Yapıldı, mobil veri denemesi açık.*
- **1. Simülatörü canlı izle.** "Şu ekranı göster" ile açılır, "kapat" ile kapanır. *Yapıldı.*
- **2. Paylaşılan ekrana sesle müdahale.** Simülatör, siteler ve tarayıcı oyunları birlikte. Hem ekranı oynatırsın hem projeyi değiştirtirsin. *Yapılıyor, büyük.*
- **3. Görüntüye dokun.** Parmağınla basıp kaydırırsın. *Küçük.*
- **4. Mac uygulamaları.** *Büyük, sona kaldı.*
- **5. İnce işler.** Küçük pencerede izleme, oyun sesi, zayıf hatta daha sağlam görüntü. *Orta.*

## Önce kanıtlanması gerekenler

1. Gerçek telefonda, mobil veride görüntü varken sesin bozulmaması.
2. Arama sürerken sesliden görüntülüye geçiş. Uygulama ekrandaysa kendiliğinden geçmesi beklenir. Telefon kilitliyse ya da başka bir uygulamadaysan iOS bizim kendimizi öne getirmemize izin vermez, bir kez dokunman gerekir. Tam davranışı cihazda deneyeceğiz.
3. Yardımcı sürecin gerçek servisten çalışması.
4. Mac kilitliyken simülatörün, tarayıcının ve Mac uygulamasının görüntü vermesi. Bunun için Mac'i yaklaşık 10 dakika senin kilitlemen gerekir.
5. "Mavi düğmeye bas" ile "düğmeyi mavi yap" cümlelerinin karışmaması.

## Bilinen riskler

- Simülatörü okumak için Apple'ın belgelenmemiş arayüzleri kullanılıyor. Bir Xcode güncellemesi bozabilir. O zaman saniyede yaklaşık 2 karelik resme düşer ve bunu söyler.
- Görünmez Chrome senin oturumlarını bilmez. Giriş isteyen siteler için deneme hesabı gerekir.
- Tuvale çizilen oyunlarda düğme adları görünmez. Tuşları oturumun bildirmesi gerekir.
- Mac kilitliyken Mac uygulamaları büyük olasılıkla sınırlı görünür.

## Senin kararların

1. **Sormadan ne yapılabilir?** Parmakla yapılabilen her şey. Yalnızca sil, öde, gönder, yayınla ve giriş yap sorulur.
2. **İzlerken verdiğin iş hemen başlar mı?** Evet. Riskli olanlar bugünkü gibi sorulur.
3. **Mac uygulamaları** sona kaldı.
4. **Müdahale yalnızca simülatörü yönetmek değildir.** Ekran paylaşılırken o projede her şeye sesle müdahale edilir ve ekranda görülür.
