# Messengera aktarıcısı

Mac'teki `era` servisi ile iPhone uygulaması arasındaki küçük sunucu. İki cihaz farklı ağlardayken mesajları ve dosyaları taşır; karşı taraf çevrimdışıysa en fazla 7 gün saklar. İçerik uçtan uca şifrelidir: aktarıcı yalnızca zarfları görür, okuyamaz.

Tek bir Bun sürecidir. Veriler SQLite'ta ve bir dosya klasöründe durur; başka servis veya paket gerekmez. Sözleşme: `../docs/PROTOCOL.md`, bölüm 1.

## Ayarlar

| Değişken | Zorunlu | Varsayılan | Açıklama |
|---|---|---|---|
| `ERA_RELAY_SECRET` | evet | | Yeni eşleşme açmak için gereken parola, en az 24 karakter. |
| `PORT` | hayır | `8787` | Dinlenen port. |
| `ERA_DATA_DIR` | hayır | `./data` | Kalıcı veri klasörü. |
| `ERA_TRUST_PROXY` | hayır | kapalı | `1` ise istemci adresi `X-Forwarded-For` başlığının son değerinden alınır. |

Parola üretmek için: `openssl rand -base64 32`

## Bilgisayarında çalıştırma

Bun 1.3 veya üstü gerekir. Kurulacak paket yoktur.

```sh
ERA_RELAY_SECRET="$(openssl rand -base64 32)" bun start
curl http://127.0.0.1:8787/healthz     # {"ok":true}
bun test
```

Port doluysa `PORT=8788` gibi başka bir değer ver.

## Sunucuda çalıştırma

```sh
docker build -t era-relay .
docker run -d --name era-relay --restart unless-stopped \
  -p 127.0.0.1:8787:8787 -v era-relay:/data \
  --env-file era-relay.env era-relay
```

`era-relay.env` dosyasında `ERA_RELAY_SECRET=…` ve `ERA_TRUST_PROXY=1` bulunsun; dosyayı yalnızca sen okuyabil.

Aktarıcı düz HTTP konuşur, **TLS'i önündeki sunucu sağlamalıdır**. Caddy ile bu kadarı yeter:

```
era.ornek.com {
	reverse_proxy 127.0.0.1:8787
}
```

nginx kullanıyorsan:

```nginx
location / {
    proxy_pass http://127.0.0.1:8787;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_read_timeout 120s;
    client_max_body_size 16m;
}
```

Kapsayıcı çalıştıran hazır platformlar da uygundur. Dikkat edilecekler:

- **Tek kopya çalıştır.** Bağlantılar sürecin belleğindedir. Aynı veri klasörünü açan ikinci süreç başlamaz; platformda kopya sayısını 1 yap ve kesintisiz (üst üste binen) dağıtımı kapat.
- **`/data` kalıcı bir disk olmalı.** Silinirse telefonu yeniden eşleştirmen gerekir. SQLite nedeniyle ağ diski (NFS, SMB) kullanma.
- **Yazma izni:** Kapsayıcı root değil, `bun` (uid 1000) kullanıcısıyla çalışır. Kendi klasörünü bağlıyorsan `chown 1000 klasör` yap. Diski root adına bağlayan platformlarda kapsayıcıyı uid 0 ile çalıştırman gerekebilir.
- **`ERA_TRUST_PROXY=1` yalnızca önünde bir ara sunucu varsa** açılmalı; yoksa herkes adresini uydurabilir. Ara sunucu varken kapalı kalırsa tüm istemciler tek adres sayılır ve sınırları paylaşır.
- **İstek gövdesi uzunluğuyla gelmeli.** `Content-Length` taşımayan (chunked) yüklemeler 400 ile reddedilir; ara sunucu gövdeyi parçalı biçime çevirmemeli.

## Bilmekte fayda var

- Yeniden başlatma güvenlidir: anahtar özetleri, kuyruk, sıra ve dosyalar disktedir. `SIGTERM` gelince süren istekler en fazla 5 saniye beklenir.
- Süresi dolan her şey 10 dakikada bir silinir.
- Kayıtlarda içerik, parola, anahtar veya tam oda kimliği bulunmaz.
- Yedek almak için süreci durdurup `/data` klasörünü kopyala. Çalışırken `sqlite3` ile açılamaz, dosya kilitlidir.
