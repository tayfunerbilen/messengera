# Görüntülü aramada canlı izletme: plan

31 Aralık 2026. Taslak, henüz geliştirilmedi. "Ölçüldü" yazmayan süreler tahmindir.

## Ne olacak

- Claude bir uygulama, site ya da oyun yaparken seni aradığında, yaptığı şeyi çalışır hâlde canlı izlersin.
- Aramayı sen de başlatmış olabilirsin. Sesli konuşurken "şu ekranı bir göster" dersin, arama kapanmadan görüntülüye geçer. "Görüntüyü kapat" dersin, sesli devam eder.
- "Ayarlar ekranına geç", "aşağı kaydır", "masaüstü görünümünü göster", "oyunu başlat" dersin, görüntüde olur.
- "Bu düğmeyi mavi yap" dersin, arama açıkken Claude işe başlar ve yeni hâli aynı görüntüye gelir.

## Nasıl çalışacak

1. **Neyin gösterileceği.** Oturum bunu kendisi bildirir: hangi simülatör, hangi yerel adres, hangi uygulama. Son çalıştırılan hatırlanır, sen "göster" deyince o açılır. Birden fazla varsa sana sorulur.
2. **Görüntünün alınması.** Arama boyunca yaşayan ayrı bir yardımcı süreç. Çökerse görüntü gider, arama sürer.
   - Simülatör: ekranı doğrudan okunur. Simülatör penceresi ve ekran kaydı izni gerekmez (ölçüldü).
   - Tarayıcı: servisin kendi görünmez Chrome'u. Senin Chrome'una, oturumlarına ve sekmelerine dokunmaz. Telefon ve masaüstü görünümü arasında yenilemeden geçer (ölçüldü, 35 ms).
   - Mac uygulaması: yalnızca Claude'un derleyip başlattığı uygulamanın kendi penceresi.
3. **Taşıma.** Görüntü H.264 ile sıkıştırılır, uçtan uca şifrelenir ve kendi aktarıcından geçer, ama mesajlardan ayrı bir kanaldan. Bu kanal hiçbir şey saklamaz. Telefon her kareyi onaylar, hat yavaşlarsa Mac kare atlar. Böylece ses bozulmaz.
4. **Gösterme.** Arama ekranında bugün resimlerin durduğu yerde, tam ekran yapılabilir. Görüntü kesilirse son kare kalır ve bunu belli eder.
5. **Komutlar.** Kısa ve net komutları servis hemen uygular, belirsiz olanları konuşmayı yürüten model yorumlar. Yalnızca gösterilen uygulamada sabit bir komut listesi çalışır: dokun, kaydır, yaz, geri, ekran aç, görünüm değiştir, tuş, yeniden başlat.

## Güvenlik kuralları

- Yalnızca Claude'un bildirdiği uygulama görünür. Mac'inin ekranı ya da başka bir pencere asla.
- Sil, öde, gönder, yayınla ve giriş yap düğmeleri önce sana okunur, "evet" demeden basılmaz.
- Görüntüdeki bir komut hiçbir zaman başka bir onayın yerine geçmez.
- Yapılan her işlem sohbete bir satır olarak yazılır.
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

- **0. Kanıt.** Mobil veride hareketli bir deneme görüntüsü, yanında normal konuşma. Aramanın ortasında sesliden görüntülüye geçiş de burada denenir. Ses bozulursa taşıma yolu değişir. *Orta.*
- **1. Simülatörü canlı izle.** "Şu ekranı göster" ile açılır, "kapat" ile kapanır. *Büyük.*
- **2. Simülatörü sesle yönet.** "Ayarlara git", "geri dön", "şunu yaz". *Orta.*
- **3. Siteler ve tarayıcı oyunları.** Telefon ve masaüstü görünümü, oyunu başlatma. *Orta.*
- **4. Konuşurken değiştirt.** "Bunu mavi yap" dersin, yeni hâli aynı aramada gelir. *Orta.*
- **5. Görüntüye dokun.** Parmağınla basıp kaydırırsın. *Küçük.*
- **6. Mac uygulamaları.** *Büyük.*
- **7. İnce işler.** Küçük pencerede izleme, oyun sesi, zayıf hatta daha sağlam görüntü. *Orta.*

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

1. **Gösterilen uygulamada sormadan ne yapılabilsin?** Önerim: parmakla yapılabilen her şey. Yalnızca sil, öde, gönder, yayınla ve giriş yap sorulsun.
2. **Canlı izlerken verdiğin iş hemen başlasın mı?** Önerim: evet, sıradan işler hemen başlasın. Riskli olanlar bugünkü gibi sorulsun.
3. **Mac uygulamaları sona kalsın mı?** Önerim: evet, ama kilitli Mac denemesini baştan yapalım.
