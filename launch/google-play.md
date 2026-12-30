# Photomunity — Google Play yayın paketi (v1.0.2, derleme 32)

Paket adı: `app.photomunity.photomunity` · Ücretsiz · reklamsız · Pro aboneliği kapalı.
Kişisel ve yeni hesap: üretime çıkmadan önce **en az 12 test kullanıcısıyla 14 gün kesintisiz kapalı test** şart.

Görseller: `launch/play/icon-512.png`, `launch/play/feature-graphic-{tr,en}.png`, `launch/play/screenshots/{tr,en}/` (8'er adet, 1080×1920).
Yeniden üretmek için: `python launch/play/make_assets.py`.

## 1. Mağaza girişi

| Alan | Türkçe | English |
|---|---|---|
| Uygulama adı (30) | Photomunity | Photomunity |
| Kısa açıklama (80) | Fotoğrafçılar için topluluk: kırpılmamış kareler, yarışmalar, Night AR. | A community for photographers: uncropped photos, contests and Night AR. |
| Tam açıklama (4000) | `launch/app-store.md` → 2. bölümdeki "Açıklama" | `launch/app-store.md` → 3. bölümdeki "Description" |

- Kategori: **Fotoğrafçılık** (Photography)
- Web sitesi: https://photomunity.com · Gizlilik politikası: https://photomunity.com/tr/privacy
- E-posta: panelde girdiğin destek e-postası

## 2. Uygulama içeriği (App content) cevapları

| Bölüm | Cevap |
|---|---|
| Gizlilik politikası | https://photomunity.com/tr/privacy |
| Reklamlar | Hayır, reklam içermiyor |
| Uygulamaya erişim | Kısıtlı. `appreview` ve `appreview2` hesaplarının bilgilerini gir (aşağıdaki not) |
| Hedef kitle | 13–15, 16–17, 18+ (13 yaş altı seçilmez; koşullarda asgari yaş 13) |
| Haber / sağlık / finans / resmi kurum uygulaması | Hayır |
| Reklam kimliği (Advertising ID) | Hayır, kullanılmıyor |
| Hesap silme URL'si | https://photomunity.com/tr/support |

**Uygulamaya erişim notu (İngilizce):**
```
Sign in with account A on the device. Use account B on https://photomunity.com or a second device to send messages or start a call; the two accounts already have an accepted conversation.
```

**İçerik derecelendirmesi:** kategori "Sosyal / iletişim". Kullanıcılar etkileşime giriyor ve içerik paylaşıyor: **Evet**. Konum başkalarıyla paylaşılabiliyor (isteğe bağlı): **Evet**. Şikâyet etme, engelleme ve moderasyon var: **Evet**. Şiddet, cinsellik, kumar, uyuşturucu, dijital satın alma: **Hayır**.

## 3. Veri güvenliği (Data safety)

Veri topluyor: **Evet** · Aktarımda şifreli: **Evet** · Silme isteği: **Evet** · Üçüncü taraflarla paylaşım: **Hayır** (Claude, e-posta, push ve barındırma sağlayıcıları hizmet sağlayıcıdır).

| Veri türü | Zorunlu mu | Amaç |
|---|---|---|
| Kişisel bilgiler → Ad, E-posta, Kullanıcı kimlikleri | Zorunlu | Uygulama işlevi, hesap yönetimi |
| Konum → Yaklaşık ve kesin konum | İsteğe bağlı | Uygulama işlevi |
| Mesajlar → Diğer uygulama içi mesajlar | İsteğe bağlı | Uygulama işlevi |
| Fotoğraf ve videolar → Fotoğraflar | İsteğe bağlı | Uygulama işlevi |
| Uygulama etkinliği → Kullanıcı tarafından oluşturulan diğer içerik | İsteğe bağlı | Uygulama işlevi |
| Cihaz kimlikleri → Cihaz veya diğer kimlikler (push belirteci) | İsteğe bağlı | Uygulama işlevi |

Arama ses ve görüntüsü gerçek zamanlı aktarılır, kaydedilmez: "toplanan veri" değildir.

## 4. İzin beyanları

- **Tam ekran bildirimi (USE_FULL_SCREEN_INTENT):** temel işlev → "Arama yapma ve alma".
- **Ön plan hizmeti (phoneCall, microphone, camera):** kullanım → görüntülü/sesli arama. Google kısa bir ekran videosu bağlantısı ister: iki telefonla arama başlat, uygulamayı arka plana al, aramanın sürdüğünü göster; YouTube'a "liste dışı" yükle.
```
Used only while a user-initiated or accepted video/voice call is in progress, so the call keeps its audio and video when the app goes to the background. The service stops when the call ends.
```

## 5. Google ile giriş ve bağlantılar

Google Cloud → Kimlik bilgileri → OAuth istemcisi (Android), paket `app.photomunity.photomunity`. Proje numarası **4523473106** olan projede (web istemcisinin bulunduğu proje; Firebase projesi değil) açılmalı. Her SHA-1 için ayrı istemci gerekir:
1. Yükleme anahtarı SHA-1: `AA:E0:62:43:4B:D0:B8:4A:79:1C:5C:03:60:66:9D:43:44:9A:76:B3`
2. Play imzalama anahtarları: `D5:4F:D8:1C:C8:4D:DC:49:A6:D1:AE:E0:96:26:EE:47:0B:BC:F3:2A` `49:2A:C2:FB:C6:30:05:AF:8F:DB:20:AB:18:88:C5:BC:90:BE:C6:93` ve `80:22:65:5D:58:AB:DD:CA:03:49:D9:70:09:EA:A5:D4:51:37:D7:DA` (her biri için ayrı istemci; üçüncüsü "Tümünü kopyala" listesinde çıkmıyor, indirilen sertifikalardaki `deployment_cert.der`)

photomunity.com bağlantılarının uygulamada açılması için SHA-256 değerleri `photomunity-web/src/app/.well-known/assetlinks.json/route.ts` içinde.

## 6. İmza anahtarı

`~/photomunity-upload.jks` ve `photomunity-mobile/android/key.properties` (şifre içinde). İkisi de git'te yok; güvenli bir yere yedekle.
