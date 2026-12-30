# iPhone uygulaması: tasarım

Hedef: WhatsApp ya da Telegram kullanan herkes, hiçbir şey okumadan kullanabilsin. Her Claude oturumu bir **kişi**, her istek bir **mesaj**, her karar o mesaja verilen bir **cevap**.

## Kurallar

1. Ekranda bir seferde tek iş vardır. Bir düğmenin ne yapacağı üstünde yazar: "Evet, gönder", "Hayır".
2. Sistem bileşenleri ve sistem yazı tipi kullanılır. Yalnızca balonlar, ses dalgaları ve arama ekranı elle çizilir. Dynamic Type, VoiceOver, koyu görünüm, Kontrastı Artır, Saydamlığı Azalt ve Hareketi Azalt desteklenir. Dokunma alanı en az 44 pt.
3. Ekranda geçmeyen sözcükler: aktarıcı, servis, oturum, istek, karar, risk, relay, session. Yerine: Mac, sohbet, soru, cevap.
4. **Gereksiz hiçbir şey yok.** İpucu, dipnot, "başarıyla gönderildi" gibi bildirimler ve aynı bilginin ikinci kez yazılması yasaktır.
5. **Alışılmış olan kazanır.** WhatsApp, Telegram, Mesajlar ve Telefon bir işi nasıl yapıyorsa öyle yapılır. Hareketle yapılan her iş bir düğmeden ya da menüden de yapılabilir.
6. Bir sorun, olduğu yerde ve kısa bir cümleyle gösterilir. Rengin tek başına anlattığı bir şey yoktur, yanında simge ya da yazı durur.

Renkler `ios/EraMessenger/Resources/Assets.xcassets` içinde, ölçüler, yazılar ve hareketler `ios/EraMessenger/Views/Shared/Theme.swift` içindedir. Başka yerde tanımlanmaz.

## Sekmeler

- **Sohbetler:** kişi listesi ve arama. Sabitlenenler üstte, sonra en son hareket. Bekleyen soru önizlemede soru simgesiyle görünür. Satır kaydırınca okundu, sabitle, sessize al ve sil çıkar. Sekmenin rozeti okunmamış sohbetleri sayar.
- **Aramalar:** iPhone'daki Son Aramalar gibi. Satıra dokunmak arar, yandaki "i" sohbetin bilgisini açar, sağ üstteki düğme "Yeni arama"yı açar.
- **Ayarlar:** Mac, ses ve yalnızca eksik olan izinler. "Mac'i kaldır" Mac'in kendi sayfasındadır.

## Sohbet

Üstte resim, ad ve durum; dokununca "Bilgi" açılır: ad, resim, sessize alma, sabitlenen mesajlar, fotoğraflar ve videolar, dosyalar (en yeni üstte, beşten fazlaysa "Tümünü gör"). Sağda telefon düğmesi. Altta mesaj alanı, fotoğraf ve sesli mesaj. Mesaja basılı tutunca menüsü açılır, sağa kaydırınca yanıtlanır.

**Soru** sıradan bir gelen balondur, düğmeleri hemen altındadır. Evet/hayır yan yana, seçenekler alt alta durur; birden çok soru anket gibi işaretlenir ve tek "Gönder" ile gider. Cevap verilince düğmeler kaybolur, cevap sağda kendi balonun olur. Başka bir şey söylemek için mesaj alanı kullanılır.

**Claude'un gönderdiği dosyalar** tek balonda durur: üstte fotoğraf ve videolar, altında sesler, altında belgeler, en altta yazı. Her tür kendi adıyla anılır: fotoğraf, video, ses kaydı, dosya.

- **Video** ızgarada oynat simgesi ve süresiyle durur, fotoğraflarla aynı tam ekranda açılır ve hemen oynar. Düğmeler oynarken üç saniye sonra çekilir, dokununca ya da durunca geri gelir. Denetimler bizimdir, çünkü sisteminkiler ikinci bir kapatma düğmesi getirir. Sessiz modda da ses verir; başka sayfaya geçince, kapatınca ve arama gelince durur. Telefon yan çevrilince fotoğraf ve video da döner, kapatınca sohbet yine diktir.
- **Ses** sesli mesaj gibi çalınır, üstünde dosyanın adı yazar. Telefon kilitlenince ya da başka uygulamaya geçince sürer ve kilit ekranından duraklatılır; sesli mesaj durur. Hızı kendine aittir ve 1x başlar, çünkü konuşma için seçilen hız müziği bozar.
- **Belge** satırında simge, ad, tür ve boyut vardır; dokununca sistemin önizlemesi açılır.
- İnerken simgenin yerinde bekleme işareti döner. İnmeyen dosyaya dokunmak yeniden dener, süresi dolan soluk kalır ve "Süresi dolmuş" yazar.
- Kaydetme ve paylaşma basılı tutma menüsündedir, fotoğraf ve videoda tam ekranda da vardır: "Fotoğraflar'a kaydet", "Dosyalar'a kaydet".

**Tehlikeli iş:** balonda ne olacağı, komutun tamamı ve "Bu geri alınamaz." yazar. "Onayla" düğmesi Face ID ya da Touch ID simgesi taşır, kırmızı yazılıdır ve öne çıkmaz; onay ister. Diğer sorularda uzun ayrıntı kısalır, "Tamamını gör" ile açılır.

## Arama ekranı

iPhone'un arama ekranı örnek alınır, her zaman koyudur: süre, ad, resim, altta Hoparlör, Mesaj, Sessiz ve kırmızı Bitir. İşi ses yapar. Soru ekrana yalnızca seçenekler varken, ses işe yaramadığında ya da Mac ekrandan cevap istediğinde gelir. Fotoğraflar görüntülü aramadaki gibi ekranı kaplar.

"Mesaj" aramayı kesmeden sohbeti açar, üstteki yeşil "Aramaya dön" şeridi geri getirir. Ulaşılamayan aramada "Vazgeç" ve "Tekrar ara" kalır.

Bir bildirime ya da "Mesaj"a dokunmak her zaman sohbetin kendisine götürür; üstünde açık kalan sayfa kapanır.

## iPhone Duo

Düzen cihazın adına değil, pencerenin genişliğine bakar. Dar pencerede tek sütun, geniş pencerede solda liste, sağda sohbet, bilgi ya da ayar sayfası vardır. Açıp kapatınca sohbet, yazılan metin ve süren arama korunur. Yarı açıkken katlanma çizgisinin üstüne hiçbir şey konmaz.
