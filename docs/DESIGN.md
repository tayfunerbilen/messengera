# iPhone uygulaması: tasarım

Hedef: WhatsApp ya da Telegram kullanan herkes, hiçbir şey okumadan kullanabilsin. Her Claude oturumu bir **kişi**, her istek bir **mesaj**, her karar o mesaja verilen bir **cevap**.

## Kurallar

1. Ekranda bir seferde tek iş vardır. Bir düğmenin ne yapacağı üstünde yazar: "Evet, gönder", "Hayır".
2. Sistem bileşenleri ve sistem yazı tipi kullanılır. Yalnızca balonlar, ses dalgaları ve arama ekranı elle çizilir. Dynamic Type, VoiceOver, koyu görünüm, Kontrastı Artır, Saydamlığı Azalt ve Hareketi Azalt desteklenir. Dokunma alanı en az 44 pt.
3. Ekranda geçmeyen sözcükler: aktarıcı, servis, oturum, istek, karar, risk, relay, session. Yerine: Mac, sohbet, soru, cevap.
4. **Gereksiz hiçbir şey yok.** İpucu, dipnot, "başarıyla gönderildi" gibi bildirimler ve aynı bilginin ikinci kez yazılması yasaktır.
5. **Alışılmış olan kazanır.** WhatsApp, Telegram, Mesajlar ve Telefon bir işi nasıl yapıyorsa öyle yapılır. Hareketle yapılan her iş bir düğmeden ya da menüden de yapılabilir.
6. Bir sorun, olduğu yerde ve kısa bir cümleyle gösterilir. Rengin tek başına anlattığı bir şey yoktur, yanında simge ya da yazı durur.

## Görünüm

Sakin ve hafif: içerik ekranın kenarına kadar gider, denetimler onun üstünde yüzen cam parçalardır. Çubuk ve ayırıcı çizgi yoktur; içerik üstte ve altta yumuşakça bulanır. iOS 26'dan önce aynı parçalar düz kart olur, Saydamlığı Azalt açıkken de öyledir.

| | Açık | Koyu |
| --- | --- | --- |
| Vurgu | `0866FF` | `6AAEFF` |
| Küçük vurgu yazısı | `0550D0` | `6AAEFF` |
| Zemin | `F4F6FA` | `0C0E12` |
| Gelen balon ve kart | `FFFFFF` | `23262C` |
| Giden balon | `DCEAFF` | `173F75` |
| Okundu tiki | `0866FF` | `7CC7FF` |
| Saat ve ikincil yazı | `58616E` | `B4BCC8` |

- Mavi yalnızca dokunulabilen, okunmamış ve bize ait olan içindir. Yeşil aramayı açmak ve çevrimiçi, kırmızı kapatmak, silmek ve gönderilememek içindir.
- Yazı zemininden en az 4,5:1, simge ve tik en az 3:1 ayrılır. Vurgu rengi küçük yazıda zeminde yetmez; orada `AccentText` kullanılır.
- Balonların ince bir kenarı vardır; Kontrastı Artır açıkken belirginleşir.
- Simgeler çizgilidir ve aynı kalınlıktadır. Dolu olanlar yalnızca oynat, kapat gibi tek işlik düğmeler ve hata işaretidir.

Renkler `ios/EraMessenger/Resources/Assets.xcassets` içinde, ölçüler, yazılar ve hareketler `ios/EraMessenger/Views/Shared/Theme.swift` içindedir. Başka yerde tanımlanmaz.

## Sekmeler

- **Sohbetler:** kişi listesi ve arama. Büyük resim, kalın ad, iki satır önizleme; her satır aynı yüksekliktedir. Claude çalışıyorsa ikinci satır bunu söyler. Sekiz sohbetten sonra üstte süzgeçler çıkar: Tümü, Okunmamış, Çevrimiçi. Sabitlenenler üstte, sonra en son hareket. Bekleyen soru önizlemede soru simgesiyle görünür. Satır kaydırınca okundu, sabitle, sessize al ve sil çıkar. Sekmenin rozeti okunmamış sohbetleri sayar.
- **Aramalar:** iPhone'daki Son Aramalar gibi. Satıra dokunmak arar, yandaki "i" sohbetin bilgisini açar, sağ üstteki düğme "Yeni arama"yı açar.
- **Ayarlar:** Mac, ses ve yalnızca eksik olan izinler. "Mac'i kaldır" Mac'in kendi sayfasındadır.

## Sohbet

Üstte solda resim, ad ve durum tek bir cam parçada, sağda telefon düğmesi durur; mesajlar altlarından geçer. Sabitlenen mesaj hemen altlarında yüzer. Altta artı, mesaj alanı, kamera ve mikrofon ayrı parçalardır; yazı varken kamera çekilir, mikrofonun yerine gönder gelir. Kaydırırken üstte okunan günün adı belirir, durunca kaybolur. Sondan uzaklaşınca aşağı düğmesi yeni mesaj sayısıyla görünür. Mesaja basılı tutunca menüsü açılır, sağa kaydırınca yanıtlanır.

**Bilgi** ada dokununca açılır: büyük resim (dokununca değişir), ad, altında proje ve durum, yuvarlak düğmeler Ara ve Bul. Bul bu sohbetin mesajlarında arar, sonuca dokunmak o mesaja götürür. Altta üç kart vardır: sayılarıyla "Medya ve dosyalar" ve sabitlenen mesajlar; bildirimler ve aramalar; başa sabitleme ve silme.

**Durum** yalnızca bilineni söyler. Üç nokta ancak cevap yazılırken görünür, yeni balon gelince onun yerini alır. Claude çalışırken son mesajın altında ne yaptığı tek satırda durur. Bağlantı kurulup Mac her şeyi yeniden anlatana kadar "bağlanıyor…" yazar, haberi kesilen durum kendiliğinden biter.

**Tikler:** saat, mesaj hâlâ telefonda; tek tik, telefondan çıktı; iki tik, Mac'te; iki mavi tik, Claude okudu. Bekleyen mesajın neden beklediği altında yazar. Claude uzun bir adımdaysa "Hemen okusun" onay alıp o adımı durdurur. Gönderilemeyen mesaj nedenini söyler ve yalnızca işe yarayacaksa "Yeniden gönder" der.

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

Düzen cihazın adına değil, pencerenin genişliğine bakar. Kapalıyken saat, geri düğmesi ve sekmeler yandaki şerittedir; sohbetin üst parçaları şeride taşınmaz. Dar pencerede tek sütun, geniş pencerede solda liste, sağda sohbet, bilgi ya da ayar sayfası vardır. Açıp kapatınca sohbet, yazılan metin ve süren arama korunur. Yarı açıkken katlanma çizgisinin üstüne hiçbir şey konmaz.
