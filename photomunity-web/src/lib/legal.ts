// Gizlilik politikası ve kullanım koşulları metinleri (TR/EN).
// TASLAK: yayından önce bir hukukçu tarafından gözden geçirilmeli (KVKK / GDPR, tüketici mevzuatı).
// Şirket unvanı, adresi ve iletişim e-postası uydurulmaz: önce yönetim panelinden (Entegrasyonlar → Yasal ve
// iletişim, GET /site-info; sayfa her istekte en fazla 5 dk eski değeri kullanır), yoksa ortam değişkenlerinden
// ya da aşağıdaki LEGAL_OWNER bloğundan gelir. Hiçbiri yoksa metinde yer tutucu, sayfada kırmızı uyarı görünür.

export type LegalDoc = "privacy" | "terms";
type Section = { h: string; p: string[] };
type Doc = { title: string; lead: string; updated: string; sections: Section[] };

export const LEGAL_UPDATED = "2026-12-20";

// ============================================================================================
// ⚠️ YAYIN ÖNCESİ DOLDUR / FILL IN BEFORE LAUNCH
// Hizmeti sunan gerçek veya tüzel kişinin bilgileri (KVKK'da “veri sorumlusu”).
// Ortam değişkeni (NEXT_PUBLIC_LEGAL_ENTITY, NEXT_PUBLIC_LEGAL_ADDRESS, NEXT_PUBLIC_CONTACT_EMAIL)
// tanımlıysa o kullanılır; değilse buradaki değer. Boş bırakılan alan sayfada uyarı olarak görünür.
// ============================================================================================
export const LEGAL_OWNER = {
  entity: "", // ör. ticari unvan veya şahıs şirketi sahibinin adı soyadı
  address: "", // ör. açık posta adresi (KVKK aydınlatma yükümlülüğü için gerekli)
  email: "", // ör. gizlilik ve destek talepleri için e-posta adresi
};

/** Yasal metinlerde kullanılan sahip bilgileri. Öncelik: yönetim paneli (GET /site-info) → ortam değişkeni → LEGAL_OWNER. */
export type LegalOwner = { entity: string; address: string; email: string; supportEmail: string };

/** GET /site-info yanıtı (yönetim paneli → Entegrasyonlar → Yasal ve iletişim). */
export type SiteInfo = {
  legal_entity: string | null;
  legal_address: string | null;
  contact_email: string | null;
  support_email: string | null;
};

export const envLegalOwner: LegalOwner = {
  entity: process.env.NEXT_PUBLIC_LEGAL_ENTITY || LEGAL_OWNER.entity,
  address: process.env.NEXT_PUBLIC_LEGAL_ADDRESS || LEGAL_OWNER.address,
  email: process.env.NEXT_PUBLIC_CONTACT_EMAIL || LEGAL_OWNER.email,
  supportEmail: process.env.NEXT_PUBLIC_CONTACT_EMAIL || LEGAL_OWNER.email,
};

/** Panel değerleri ortam değişkeni / LEGAL_OWNER değerlerinin önüne geçer; boş alan geri düşer. */
export function mergeLegalOwner(info: SiteInfo | null | undefined): LegalOwner {
  const email = info?.contact_email || envLegalOwner.email;
  return {
    entity: info?.legal_entity || envLegalOwner.entity,
    address: info?.legal_address || envLegalOwner.address,
    email,
    supportEmail: info?.support_email || email || envLegalOwner.supportEmail,
  };
}

/** Unvan, adres veya iletişim e-postası eksikse yasal metin yayına hazır değildir. */
export const legalIncomplete = (o: LegalOwner) => !o.entity || !o.address || !o.email;

/** Doldurulmamış alanlar için açıkça işaretli yer tutucu (uydurma bilgi yerine). */
const ph = (tr: boolean, what: "entity" | "address" | "email") =>
  tr
    ? { entity: "[ŞİRKET UNVANI — doldurulmalı]", address: "[ADRES — doldurulmalı]", email: "[İLETİŞİM E-POSTASI — doldurulmalı]" }[what]
    : { entity: "[COMPANY NAME — to be filled in]", address: "[ADDRESS — to be filled in]", email: "[CONTACT EMAIL — to be filled in]" }[what];

export function legalDoc(doc: LegalDoc, locale: string, owner: LegalOwner = envLegalOwner): Doc {
  const tr = locale === "tr";
  // Adres panelde birden çok satır girilebilir; metin içinde virgülle birleşir
  const entity = (tr: boolean) => owner.entity || ph(tr, "entity");
  const address = (tr: boolean) => owner.address.split("\n").map((l) => l.trim()).filter(Boolean).join(", ") || ph(tr, "address");
  const email = (tr: boolean) => owner.email || ph(tr, "email");
  const who = (tr: boolean) =>
    tr
      ? `Photomunity hizmeti ${entity(true)} (adres: ${address(true)}) tarafından sunulur. KVKK ve GDPR bakımından veri sorumlusu bu kuruluştur.`
      : `Photomunity is operated by ${entity(false)} (address: ${address(false)}), which is the data controller under the KVKK and the GDPR.`;
  const contact = (tr: boolean) => (tr ? `Sorular ve talepler için: ${email(true)}` : `Questions and requests: ${email(false)}`);
  if (doc === "privacy") {
    return tr
      ? {
          title: "Gizlilik politikası",
          lead: "Hangi verileri neden işlediğimizi, kimlerle paylaştığımızı, ne kadar sakladığımızı ve haklarını sade bir dille anlatıyoruz.",
          updated: "Son güncelleme",
          sections: [
            { h: "Veri sorumlusu", p: [who(true), contact(true)] },
            {
              h: "Topladığımız veriler",
              p: [
                "Hesap: ad, kullanıcı adı, e-posta adresi, şifrenin geri döndürülemez özeti, dil tercihi; Apple veya Google ile girersen bu sağlayıcının verdiği kimlik, ad ve e-posta (Apple ile girerken e-postanı gizlemeyi seçebilirsin).",
                "Profil ve içerik: profil ve kapak fotoğrafı, biyografi, isteğe bağlı konum (şehir/bölge), ekipman bilgisi; yüklediğin fotoğraflar, başlık ve açıklamalar, etiketler, yorumlar, eleştiriler, beğeniler, takip ettiklerin, topluluk, etkinlik ve yarışma katılımların, yarışma oyların.",
                "Çekim bilgisi (EXIF): makine, objektif, diyafram, enstantane, ISO gibi bilgiler fotoğrafın yanında gösterilir. Fotoğraftaki GPS konumu ayrı saklanır ve herkese açık kopyalara hiçbir zaman yazılmaz.",
                "Mesajlar: birebir ve grup mesajların, gönderdiğin fotoğraflar, GIF'ler, paylaştığın konumlar ve okundu bilgisi.",
                "Arama kayıtları (meta veri): sesli ve görüntülü aramalarda kimin kimi aradığı, aramanın başlangıç/bitiş zamanı, süresi ve sonucu (cevaplandı, cevapsız, reddedildi). Aramaların sesi ve görüntüsü kaydedilmez ve saklanmaz.",
                "Cihaz ve bildirim: bildirim göndermek için cihaz belirteçleri (Firebase Cloud Messaging ve iOS'ta arama bildirimleri için Apple PushKit/VoIP belirteci), işletim sistemi, uygulama sürümü, cihaz modeli.",
                "Teknik veriler ve kayıtlar: IP adresi, tarayıcı bilgisi, istek zamanları ve hata kayıtları. IP adresi güvenlik, istek sınırlama ve yarışma oylarında hileyi önlemek için kullanılır.",
                "Satın alma durumu: Pro aboneliği sunulduğunda ödeme bilgilerini (kart numarası vb.) biz görmeyiz; ödeme Apple, Google veya Stripe üzerinden yapılır, bize yalnızca abonelik durumu, planı ve yenilenme tarihi iletilir.",
                "Şikâyet ve güvenlik: yaptığın veya hakkında yapılan şikâyetler, engellediğin kullanıcılar, yönetici işlemleri.",
                "Otomatik etiketler: fotoğrafların için yapay zekâ ile üretilen arama etiketleri (aşağıda ayrıca anlatılıyor).",
              ],
            },
            {
              h: "Konum",
              p: [
                "Konum izni isteğe bağlıdır ve yalnızca uygulamayı kullanırken (“uygulama kullanımdayken”) istenir; arka planda konumun alınmaz ve izlenmez.",
                "Konumu şu durumlarda kullanırız: gökyüzü ve astrofotoğraf planlama araçları (güneş, ay, Samanyolu hesapları), haritalar, fotoğrafa veya profiline isteğe bağlı konum eklemen ve bir mesajda konumunu bilerek paylaşman. Haritada gösterilen konumlar gizlilik için yaklaşık 5 km'ye yuvarlanır.",
                "Konum iznini istediğin zaman cihaz ayarlarından kapatabilirsin; uygulamanın geri kalanı çalışmaya devam eder.",
              ],
            },
            {
              h: "Kamera, mikrofon ve fotoğraf arşivi",
              p: [
                "Kamera: mesajda fotoğraf çekmek, gökyüzü artırılmış gerçeklik (AR) görünümü ve görüntülü aramalar için; yalnızca bu özellikleri kullandığında açılır.",
                "Mikrofon: yalnızca sesli ve görüntülü aramalar için. Aramalar kaydedilmez.",
                "Fotoğraf arşivi: yalnızca senin seçtiğin fotoğraflar yüklenir; arşivinin geri kalanına erişmeyiz.",
                "Bu izinleri istediğin zaman cihaz ayarlarından geri alabilirsin.",
              ],
            },
            {
              h: "Mesajlar ve aramalar",
              p: [
                "Mesajlar sunucularımızda saklanır ve aktarım sırasında şifrelenir (HTTPS/TLS); uçtan uca şifreli değildir. Bir mesajı sildiğinde sistemimizden kaldırılır; alıcının cihazında daha önce görüntülenmiş olabilir.",
                "Bir kullanıcı şikâyet ettiğinde, şikâyetin incelenmesi için ilgili mesaj veya içerik yöneticiler tarafından görüntülenebilir. Bunun dışında mesajlarını okumayız.",
                "Sesli ve görüntülü aramalar kendi sunucularımızda çalışan LiveKit altyapısıyla taşınır; ses ve görüntü kaydedilmez, yalnızca yukarıdaki arama meta verisi tutulur. iOS'ta gelen aramalar Apple CallKit ile gösterilir; bu nedenle aramalar cihazının “Son Aramalar” listesinde görünebilir.",
              ],
            },
            {
              h: "Yapay zekâ ile otomatik etiketleme",
              p: [
                "Fotoğraflarını akıllı aramada bulunabilir kılmak için, yayınlanan her fotoğrafın küçültülmüş ve konum bilgisi içermeyen bir kopyası Anthropic'in Claude API'sine gönderilir ve Türkçe/İngilizce arama etiketleri üretilir.",
                "Modele kişileri tanımlamaması, isim tahmin etmemesi ve etnik köken, din, sağlık, yaş veya cinsel yönelim gibi hassas özellikler çıkarmaması talimatı verilir. Anthropic, ticari API koşulları gereği bu verileri modellerini eğitmek için kullanmaz.",
                "Etiketler fotoğrafının yanında görünür; fotoğrafın sahibi olarak istemediğin etiketi istediğin zaman kaldırabilirsin. Fotoğrafı sildiğinde etiketleri de silinir.",
              ],
            },
            {
              h: "Verileri neden işliyoruz",
              p: [
                "Hizmeti sunmak (hesap, paylaşım, mesajlaşma, aramalar, topluluklar, yarışmalar, arama ve öneriler); sözleşmenin kurulması ve ifası kapsamında.",
                "Güvenliği sağlamak, kötüye kullanımı, spam'i ve sahte oyları önlemek, şikâyetleri incelemek, uygunsuz içeriği kaldırmak; meşru menfaat ve hukuki yükümlülük kapsamında.",
                "Hesabınla ilgili e-postalar (doğrulama, şifre sıfırlama) ve izin verdiğin bildirimler ile haftalık özet e-postası göndermek. Haftalık özetten e-postadaki bağlantıyla tek tıkla veya ayarlardan çıkabilirsin.",
                "Reklam göstermek (reklamlar sunulduğunda): kişiselleştirilmiş reklamlar yalnızca açık rızanla gösterilir; aşağıdaki “Reklamlar ve izleme” bölümüne bak.",
              ],
            },
            {
              h: "Reklamlar ve izleme",
              p: [
                "Photomunity'nin şu anki iOS sürümünde reklam yoktur. İleride reklam gösterildiğinde (uygulamada Google AdMob, web'de Google AdSense) önce Google'ın onay penceresi (UMP) ile rızan sorulur; iOS'ta ayrıca Apple'ın Uygulama Takibi Şeffaflığı (ATT) izni istenir.",
                "İzin vermezsen reklam kimliğin (IDFA) kullanılmaz ve yalnızca kişiselleştirilmemiş reklamlar gösterilir. Rızanı istediğin zaman uygulama ayarlarından veya iOS Ayarlar > Gizlilik ve Güvenlik > Takip bölümünden geri alabilirsin. Pro üyeler reklam görmez.",
                "Verilerini üçüncü taraflara satmayız ve izin vermediğin sürece seni diğer şirketlerin uygulama ve sitelerinde izlemeyiz.",
              ],
            },
            {
              h: "Kimlerle paylaşıyoruz",
              p: [
                "Hizmeti sunmak için çalıştığımız sağlayıcılar verileri yalnızca bizim adımıza ve talimatımızla, gereken ölçüde işler:",
                "Barındırma, veritabanı ve fotoğraf depolama: sunucularımız ve barındırma sağlayıcımız. Sesli/görüntülü aramalar: kendi sunucularımızda çalışan LiveKit (üçüncü bir arama şirketine aktarılmaz).",
                "Google (Firebase Cloud Messaging): anlık bildirimler. Apple (APNs ve PushKit): iOS bildirimleri ve gelen arama bildirimleri.",
                "Apple ve Google: “Apple ile giriş” ve “Google ile giriş”. Hesabını sildiğinde Apple ile girişin izni de Apple nezdinde iptal edilir.",
                "Anthropic (Claude API): fotoğraflar için otomatik arama etiketleri (konum bilgisi gönderilmez).",
                "Resend: e-posta gönderimi (doğrulama, şifre sıfırlama, haftalık özet).",
                "Cloudflare Turnstile: yarışma oylarında ve formlarda bot doğrulaması.",
                "AWS Rekognition (Amazon Web Services): yönetici tarafından etkinleştirildiğinde, yüklenen görsellerin uygunsuz içerik açısından otomatik denetimi.",
                "GIPHY: mesajlarda GIF arama; arama sözcüğün ve IP adresin GIPHY'ye iletilir.",
                "CARTO ve OpenStreetMap: harita döşemeleri; haritayı görüntülerken cihazın bu sunuculardan harita görselleri indirir (IP adresi görülebilir).",
                "Sunulduğunda: Google AdMob / AdSense (reklam), RevenueCat ve Apple App Store (iOS uygulama içi abonelik), Google Play (Android abonelik), Stripe (web üzerinden ödeme).",
                "Verilerini satmıyoruz. Yasal bir zorunluluk olduğunda veya hakların ve kullanıcıların güvenliği için gerektiğinde yetkili makamlarla paylaşabiliriz.",
              ],
            },
            {
              h: "Yurt dışına aktarım",
              p: [
                "Yukarıdaki sağlayıcıların bir kısmı (ör. Google, Apple, Anthropic, Resend, Cloudflare, AWS, GIPHY) verileri Türkiye ve AB dışında, özellikle ABD'de işler. Bu aktarımlar KVKK'nın 9. maddesi ve GDPR kapsamındaki güvencelere (ör. standart sözleşme hükümleri) dayanılarak yapılır.",
              ],
            },
            {
              h: "Ne kadar saklıyoruz",
              p: [
                "Hesap, profil, fotoğraf, yorum, mesaj ve arama kayıtları: hesabın açık olduğu sürece veya sen silene kadar.",
                "Hesabı silinen kullanıcının verileri canlı sistemden hemen kaldırılır; günlük veritabanı yedeklerinde en fazla 14 gün daha kalır ve sonra kendiliğinden silinir.",
                "Sunucu ve güvenlik kayıtları (IP adresi vb.): güvenlik ve kötüye kullanımı önleme için gereken kısa süre boyunca.",
                "Şikâyet ve yaptırım kayıtları: incelemenin tamamlanması ve aynı kişinin tekrar kötüye kullanımının önlenmesi için gereken süre boyunca.",
                "Satın alma ve fatura kayıtları: vergi ve ticaret mevzuatının öngördüğü süre boyunca (bu kayıtlar ödeme sağlayıcısında da tutulur).",
              ],
            },
            {
              h: "Hesabını silme",
              p: [
                "Hesabını istediğin zaman uygulamada Ayarlar > Hesabı sil adımından (web'de de Ayarlar'dan) kalıcı olarak silebilirsin; e-posta göndermene gerek yoktur.",
                "Silindiğinde hesabın, profilin, fotoğrafların ve tüm boyutlardaki kopyaları, etiketlerin, yorumların, eleştirilerin, beğenilerin, takiplerin, mesajların, arama kayıtların, bildirim belirteçlerin ve abonelik kayıtların kalıcı olarak kaldırılır; Apple ile giriş yaptıysan Apple izni iptal edilir. Bu işlem geri alınamaz.",
                "Uygulama içi bir abonelik varsa hesabı silmek aboneliği iptal etmez; aboneliği App Store veya Google Play hesap ayarlarından ayrıca iptal etmelisin.",
              ],
            },
            {
              h: "Çerezler",
              p: [
                "Web sitesinde oturumunu açık tutmak ve dil tercihini hatırlamak için zorunlu çerezler kullanırız. Reklam ortakları, reklamlar sunulduğunda ve onay verirsen kendi çerezlerini kullanabilir.",
              ],
            },
            {
              h: "Güvenlik",
              p: [
                "Bağlantılar HTTPS/TLS ile şifrelenir, şifreler geri döndürülemez biçimde saklanır, erişim yetkili kişilerle sınırlıdır. Hiçbir sistem tamamen güvenli değildir; bir veri ihlali olursa yasaların öngördüğü şekilde seni ve ilgili otoriteyi bilgilendiririz.",
              ],
            },
            {
              h: "Hakların",
              p: [
                "Verilerine erişme, düzeltme, silme, işlenmesini kısıtlama, işlemeye itiraz etme, verilerinin bir kopyasını taşınabilir biçimde alma ve rızanı istediğin zaman geri çekme hakkın var. Türkiye'de KVKK'nın 11. maddesi, AB/AEA'da GDPR kapsamındaki haklar geçerlidir.",
                `Talebini ${email(true)} adresine iletebilirsin; en geç 30 gün içinde yanıtlarız. Ayrıca Kişisel Verileri Koruma Kurumu'na veya bulunduğun ülkenin veri koruma otoritesine şikâyette bulunabilirsin.`,
              ],
            },
            {
              h: "Çocuklar",
              p: [
                "Photomunity 13 yaşından küçükler için değildir ve bilerek 13 yaşından küçüklerin verilerini toplamayız. Bulunduğun ülkede daha yüksek bir yaş sınırı varsa o geçerlidir. 13 yaşından küçük bir kullanıcı olduğunu fark edersek hesabı sileriz.",
              ],
            },
            { h: "Değişiklikler", p: ["Bu politikayı güncellediğimizde tarihini değiştirir, önemli değişiklikleri uygulama içinde duyururuz."] },
            { h: "İletişim", p: [contact(true), `Posta adresi: ${address(true)}`] },
          ],
        }
      : {
          title: "Privacy policy",
          lead: "What data we process and why, who we share it with, how long we keep it, and your rights, in plain language.",
          updated: "Last updated",
          sections: [
            { h: "Data controller", p: [who(false), contact(false)] },
            {
              h: "Data we collect",
              p: [
                "Account: name, username, email address, an irreversible hash of your password, language preference; if you sign in with Apple or Google, the identifier, name and email that provider shares (with Apple you can choose to hide your email).",
                "Profile and content: profile and cover photo, bio, optional location (city/region), equipment; photos you upload, titles and descriptions, tags, comments, critiques, likes, who you follow, community, event and contest participation, and contest votes.",
                "Shooting data (EXIF): camera, lens, aperture, shutter speed, ISO and similar are shown with your photo. GPS location in a photo is stored separately and never written to public copies.",
                "Messages: your one-to-one and group messages, photos, GIFs and locations you send, and read receipts.",
                "Call records (metadata): for voice and video calls, who called whom, start and end time, duration and outcome (answered, missed, declined). The audio and video of calls are not recorded or stored.",
                "Device and notifications: device tokens to deliver notifications (Firebase Cloud Messaging and, on iOS, an Apple PushKit/VoIP token for incoming calls), operating system, app version and device model.",
                "Technical data and logs: IP address, browser information, request times and error logs. IP addresses are used for security, rate limiting and preventing contest vote fraud.",
                "Purchase status: when the Pro subscription is offered, we never see your payment details (card number etc.); payment is handled by Apple, Google or Stripe and we only receive the subscription status, plan and renewal date.",
                "Reports and safety: reports you make or that are made about you, users you block, and moderator actions.",
                "Automatic tags: search tags generated by AI for your photos (explained below).",
              ],
            },
            {
              h: "Location",
              p: [
                "Location permission is optional and is only requested while you use the app (“While Using the App”); we do not collect or track your location in the background.",
                "We use location for: sky and astrophotography planning tools (sun, moon and Milky Way calculations), maps, optionally adding a location to a photo or your profile, and when you deliberately share your location in a message. Locations shown on maps are rounded to about 5 km for privacy.",
                "You can turn off location access at any time in your device settings; the rest of the app keeps working.",
              ],
            },
            {
              h: "Camera, microphone and photo library",
              p: [
                "Camera: to take photos in messages, for the sky augmented-reality (AR) view and for video calls; it is only active while you use these features.",
                "Microphone: only for voice and video calls. Calls are not recorded.",
                "Photo library: only the photos you pick are uploaded; we do not access the rest of your library.",
                "You can revoke these permissions at any time in your device settings.",
              ],
            },
            {
              h: "Messages and calls",
              p: [
                "Messages are stored on our servers and encrypted in transit (HTTPS/TLS); they are not end-to-end encrypted. When you delete a message it is removed from our systems; the recipient may already have seen it.",
                "When a user reports a message or other content, moderators may view it to review the report. Otherwise we do not read your messages.",
                "Voice and video calls are carried by LiveKit running on our own servers; audio and video are not recorded, only the call metadata above is kept. On iOS incoming calls are shown with Apple CallKit, so calls may appear in your device's Recents list.",
              ],
            },
            {
              h: "AI photo tagging",
              p: [
                "To make your photos findable in smart search, a reduced-size copy of each published photo, without location data, is sent to Anthropic's Claude API to generate Turkish/English search tags.",
                "The model is instructed not to identify people or guess names, and not to infer sensitive traits such as ethnicity, religion, health, age or sexuality. Under its commercial API terms Anthropic does not use this data to train its models.",
                "Tags are shown with your photo; as the owner you can remove any tag at any time. Deleting the photo deletes its tags.",
              ],
            },
            {
              h: "Why we process data",
              p: [
                "To provide the service (account, sharing, messaging, calls, communities, contests, search and recommendations), as necessary to enter into and perform our contract with you.",
                "To keep the service secure, prevent abuse, spam and fake votes, handle reports and remove objectionable content; based on legitimate interest and legal obligations.",
                "To send account emails (verification, password reset), the notifications you allow, and the weekly digest email. You can unsubscribe from the digest with one click in the email or in Settings.",
                "To show ads (when ads are offered): personalised ads only with your consent; see “Ads and tracking” below.",
              ],
            },
            {
              h: "Ads and tracking",
              p: [
                "The current iOS version of Photomunity shows no ads. If ads are shown in future (Google AdMob in the app, Google AdSense on the web), you are first asked for consent through Google's consent dialog (UMP); on iOS Apple's App Tracking Transparency (ATT) permission is also requested.",
                "If you decline, your advertising identifier (IDFA) is not used and only non-personalised ads are shown. You can withdraw consent at any time in the app settings or in iOS Settings > Privacy & Security > Tracking. Pro members see no ads.",
                "We do not sell your data and, unless you allow it, we do not track you across other companies' apps and websites.",
              ],
            },
            {
              h: "Who we share data with",
              p: [
                "Providers that help us run the service process data only on our behalf, on our instructions and to the extent needed:",
                "Hosting, database and photo storage: our servers and hosting provider. Voice/video calls: LiveKit running on our own servers (not passed to a third-party calling company).",
                "Google (Firebase Cloud Messaging): push notifications. Apple (APNs and PushKit): iOS notifications and incoming-call notifications.",
                "Apple and Google: Sign in with Apple and Sign in with Google. When you delete your account, the Sign in with Apple authorisation is also revoked with Apple.",
                "Anthropic (Claude API): automatic search tags for photos (no location data is sent).",
                "Resend: email delivery (verification, password reset, weekly digest).",
                "Cloudflare Turnstile: bot protection for contest votes and forms.",
                "AWS Rekognition (Amazon Web Services): when enabled by an administrator, automated screening of uploaded images for objectionable content.",
                "GIPHY: GIF search in messages; your search term and IP address are sent to GIPHY.",
                "CARTO and OpenStreetMap: map tiles; when you view a map your device downloads map images from these servers (your IP address may be visible to them).",
                "When offered: Google AdMob / AdSense (ads), RevenueCat and the Apple App Store (iOS in-app subscriptions), Google Play (Android subscriptions), Stripe (web payments).",
                "We do not sell your data. We may share it with authorities where the law requires or where needed to protect the rights and safety of users.",
              ],
            },
            {
              h: "International transfers",
              p: [
                "Some of the providers above (e.g. Google, Apple, Anthropic, Resend, Cloudflare, AWS, GIPHY) process data outside Türkiye and the EU, in particular in the United States. These transfers rely on the safeguards under Article 9 of the KVKK and the GDPR (e.g. standard contractual clauses).",
              ],
            },
            {
              h: "How long we keep data",
              p: [
                "Account, profile, photos, comments, messages and call records: for as long as your account exists or until you delete them.",
                "When an account is deleted its data is removed from the live system immediately; it may remain in daily database backups for up to 14 more days, after which it is deleted automatically.",
                "Server and security logs (IP address etc.): for the short period needed for security and abuse prevention.",
                "Report and enforcement records: for as long as needed to complete the review and prevent repeat abuse by the same person.",
                "Purchase and invoice records: for the period required by tax and commercial law (these records are also kept by the payment provider).",
              ],
            },
            {
              h: "Deleting your account",
              p: [
                "You can permanently delete your account at any time in the app under Settings > Delete account (and in Settings on the web); no email is needed.",
                "Deletion permanently removes your account, profile, photos and all their copies, tags, comments, critiques, likes, follows, messages, call records, notification tokens and subscription records; if you signed in with Apple, the Apple authorisation is revoked. This cannot be undone.",
                "Deleting your account does not cancel an in-app subscription; cancel it separately in your App Store or Google Play account settings.",
              ],
            },
            {
              h: "Cookies",
              p: [
                "On the website we use essential cookies to keep you signed in and remember your language. When ads are offered and you consent, advertising partners may use their own cookies.",
              ],
            },
            {
              h: "Security",
              p: [
                "Connections are encrypted with HTTPS/TLS, passwords are stored irreversibly hashed and access is limited to authorised people. No system is perfectly secure; if a data breach occurs we will notify you and the relevant authority as the law requires.",
              ],
            },
            {
              h: "Your rights",
              p: [
                "You have the right to access, correct and delete your data, to restrict or object to processing, to receive a copy of your data in a portable format and to withdraw consent at any time. Rights under the Turkish KVKK (Art. 11) and, in the EU/EEA, the GDPR apply.",
                `Send requests to ${email(false)}; we respond within 30 days at the latest. You can also complain to the Turkish Personal Data Protection Authority (KVKK) or your local data protection authority.`,
              ],
            },
            {
              h: "Children",
              p: [
                "Photomunity is not for children under 13 and we do not knowingly collect data from children under 13. If your country sets a higher age, that age applies. If we learn that a user is under 13, we delete the account.",
              ],
            },
            { h: "Changes", p: ["When we update this policy we change the date above and announce significant changes in the app."] },
            { h: "Contact", p: [contact(false), `Postal address: ${address(false)}`] },
          ],
        };
  }
  return tr
    ? {
        title: "Kullanım koşulları",
        lead: "Photomunity'yi kullanırken geçerli kurallar (son kullanıcı lisans sözleşmesi). Hesap oluşturarak veya uygulamayı kullanarak bu koşulları kabul etmiş olursun.",
        updated: "Son güncelleme",
        sections: [
          {
            h: "Hizmet",
            p: [
              who(true),
              "Photomunity fotoğrafçıların karelerini paylaştığı, yorum ve eleştiri yaptığı, mesajlaştığı, sesli ve görüntülü aradığı, topluluklar kurduğu ve yarışmalar düzenlediği bir platformdur.",
              contact(true),
            ],
          },
          {
            h: "Apple ve uygulama mağazaları",
            p: [
              "Bu koşullar Apple'ın standart Son Kullanıcı Lisans Sözleşmesi'ni (Standard EULA) tamamlar; uygulamayı App Store'dan indirdiysen ikisi birlikte uygulanır, çelişki halinde bu koşullardaki topluluk kuralları ve sıfır tolerans politikası da geçerliliğini korur.",
              "Bu sözleşme Apple ile değil, seninle bizim aramızdadır. Uygulamadan ve içeriğinden Apple değil biz sorumluyuz; Apple'ın uygulama için bakım veya destek sağlama yükümlülüğü yoktur. Uygulamayla ilgili ürün sorumluluğu, yasal uyumluluk veya fikri mülkiyet taleplerini Apple değil biz ele alırız.",
              "Uygulama mağazasının kullanım kurallarına uymalısın. Apple ve bağlı şirketleri bu koşulların üçüncü taraf lehtarıdır ve koşulları kabul etmenle birlikte bunları sana karşı uygulama hakkına sahiptir.",
            ],
          },
          {
            h: "Uygulamayı kullanma lisansı",
            p: [
              "Sana uygulamayı sahip olduğun veya kontrol ettiğin cihazlarda, kişisel ve ticari olmayan amaçla kullanman için kişisel, devredilemez, münhasır olmayan ve geri alınabilir bir lisans veririz. Uygulamayı kopyalayamaz, tersine mühendislikle çözemez, kiralayamaz veya hizmeti otomatik araçlarla kazıyamazsın.",
            ],
          },
          {
            h: "Hesabın",
            p: [
              "Hesap açmak için en az 13 yaşında olmalısın (bulunduğun ülkede daha yüksek bir sınır varsa o geçerlidir). Verdiğin bilgilerin doğru olmasından ve şifreni korumaktan sen sorumlusun.",
              "Hesabını istediğin zaman uygulamada Ayarlar > Hesabı sil adımından kalıcı olarak silebilirsin.",
            ],
          },
          {
            h: "İçeriğin sana ait",
            p: [
              "Yüklediğin fotoğrafların ve yazdığın içeriğin hakları sende kalır. Photomunity'ye yalnızca hizmeti sunmak için gereken ölçüde; içeriği sitede ve uygulamada göstermek, saklamak, uygun boyutlarda kopyalarını oluşturmak, aramada bulunabilir kılmak (otomatik etiketleme dahil) ve paylaşım bağlantılarında önizlemek için dünya çapında, ücretsiz, münhasır olmayan bir izin verirsin. İçeriği veya hesabını sildiğinde bu izin sona erer (başkalarının zaten gördüğü veya yedeklerde kısa süre kalan kopyalar hariç).",
              "Yalnızca hakkına sahip olduğun içerikleri yükle. Başkasının fotoğrafını kendi adınla paylaşamazsın; fotoğraftaki kişilerin haklarına ve mahremiyetine saygı göstermelisin. Telif hakkının ihlal edildiğini düşünüyorsan içeriği şikâyet edebilir veya bize yazabilirsin.",
            ],
          },
          {
            h: "Topluluk kuralları: sıfır tolerans",
            p: [
              "Photomunity'de uygunsuz içeriğe ve taciz eden, kötü niyetli kullanıcılara karşı SIFIR TOLERANS uygulanır. Bu koşulları kabul ederek aşağıdakileri paylaşmayacağını ve yapmayacağını kabul edersin:",
              "Çıplaklık, pornografi veya cinsel içerik; çocukları cinselleştiren veya istismar eden her türlü içerik (yetkililere bildirilir); şiddet, kan, işkence veya kendine zarar vermeyi öven ya da teşvik eden içerik; nefret söylemi, ırk, etnik köken, din, cinsiyet, cinsel yönelim, engellilik gibi özelliklere dayalı aşağılama veya ayrımcılık; taciz, zorbalık, tehdit, ısrarlı istenmeyen mesaj veya arama; başkalarının kişisel bilgilerini izinsiz paylaşmak; yasa dışı faaliyetler, uyuşturucu veya silah satışı; terör veya şiddet içeren örgütlerin propagandası; dolandırıcılık, spam, zararlı bağlantılar; başkasının kimliğine bürünmek; başkasına ait içeriği izinsiz paylaşmak; sahte hesaplarla veya otomatik araçlarla oy, beğeni ya da takipçi toplamak; hizmetin güvenliğini aşmaya çalışmak.",
              "Mesajlarda, yorumlarda ve adlarda küfür ve hakaret filtresi uygulanır; etkinse yüklenen görseller otomatik olarak denetlenir. Bu filtreler kurallara uyma sorumluluğunu ortadan kaldırmaz.",
            ],
          },
          {
            h: "Şikâyet, engelleme ve yaptırımlar",
            p: [
              "Uygunsuz bulduğun fotoğrafları, yorumları, mesajları ve kullanıcıları uygulama içindeki “Şikâyet et” seçeneğiyle bildirebilirsin. Bir kullanıcıyı engellediğinde seninle mesajlaşamaz, seni arayamaz ve içeriği sana gösterilmez.",
              "Şikâyetler yöneticilerimiz tarafından incelenir ve 24 saat içinde işleme alınır. Kurallara aykırı içerik kaldırılır; ihlali yapan kullanıcı uyarılır, hesabı askıya alınır veya kalıcı olarak kapatılır. Ağır ihlallerde (ör. çocuk istismarı, ciddi tehdit) hesap derhal ve uyarı yapılmadan kapatılır ve gerektiğinde yetkili makamlara bildirilir.",
              "Kapatılan hesabın sahibi yeni hesap açarak yaptırımı aşmaya çalışamaz. Bir karara itiraz etmek istersen bize yazabilirsin.",
            ],
          },
          {
            h: "Mesajlar, gruplar ve aramalar",
            p: [
              "Birebir ve grup mesajlarında, sesli ve görüntülü aramalarda da aynı topluluk kuralları geçerlidir. Karşı tarafın rızası olmadan arama veya görüşmeyi kaydetmek, ekran görüntüsünü ya da içeriğini yaymak yasaktır.",
              "Grup yöneticileri gruptaki düzeni sağlamakla yükümlüdür ve kuralları çiğneyen üyeleri gruptan çıkarabilir; bu, bizim yaptırım uygulama hakkımızı ortadan kaldırmaz. Kimlerin sana mesaj atabileceğini ve seni arayabileceğini gizlilik ayarlarından seçebilirsin.",
            ],
          },
          {
            h: "Yarışmalar",
            p: [
              "Yarışmaları topluluk yöneticileri düzenler; kurallar, ödüller ve ödüllerin teslimi düzenleyen topluluğun sorumluluğundadır. Photomunity yalnızca altyapıyı sağlar. Apple yarışmaların sponsoru değildir ve yarışmalarla hiçbir şekilde ilgili değildir.",
              "Halk oylaması bot doğrulamasıyla korunur; hileli oylar tespit edilirse sayılmaz ve katılım geçersiz sayılabilir.",
            ],
          },
          {
            h: "Yapay zekâ etiketleri",
            p: [
              "Fotoğrafların akıllı aramada bulunabilmesi için yapay zekâ (Anthropic Claude) ile otomatik etiketlenir. Etiketler otomatik üretilir ve hatalı olabilir; sahibi olarak istemediğin etiketi kaldırabilirsin. Ayrıntılar gizlilik politikasındadır.",
            ],
          },
          {
            h: "Pro abonelik (sunulduğunda)",
            p: [
              "Pro sunulduğunda aylık veya yıllık otomatik yenilenen bir aboneliktir. Fiyat ve dönem satın almadan önce gösterilir. iOS'ta ödeme, satın almayı onayladığında Apple Kimliği hesabından alınır.",
              "Abonelik, mevcut dönem bitmeden en az 24 saat önce iptal edilmezse aynı süre ve fiyatla otomatik olarak yenilenir; yenileme ücreti dönem bitmeden önceki 24 saat içinde hesabından alınır.",
              "Uygulama içinden alınan abonelikleri App Store hesap ayarlarından (Ayarlar > [adın] > Abonelikler) veya Google Play'den yönetebilir ve iptal edebilirsin; web'den alınanlar Pro sayfasından yönetilir. İptal, mevcut dönemin sonunda geçerli olur. İadeler satın almanın yapıldığı mağazanın kurallarına tabidir. Hesabını silmek aboneliği iptal etmez.",
            ],
          },
          {
            h: "Reklamlar (sunulduğunda)",
            p: [
              "Ücretsiz kullanımda reklam gösterilebilir. Reklam ve izleme tercihlerin gizlilik politikasında anlatıldığı şekilde rızana bağlıdır.",
            ],
          },
          {
            h: "Sorumluluk",
            p: [
              "Hizmeti olduğu gibi sunarız ve kesintisiz veya hatasız çalışacağını garanti edemeyiz. Kullanıcıların paylaştığı içerikten ve görüşmelerden o içeriği paylaşan kişi sorumludur. Yasanın izin verdiği ölçüde dolaylı zararlardan sorumlu değiliz; tüketici olarak sahip olduğun zorunlu haklar saklıdır.",
            ],
          },
          {
            h: "Fesih",
            p: [
              "Hesabını istediğin zaman silerek bu sözleşmeyi sona erdirebilirsin. Bu koşulları ihlal edersen hesabını askıya alabilir veya kapatabilir, hizmete erişimini engelleyebiliriz.",
            ],
          },
          { h: "Değişiklikler", p: ["Koşulları güncellediğimizde tarihini değiştirir, önemli değişiklikleri önceden duyururuz. Değişiklikten sonra hizmeti kullanmaya devam etmen yeni koşulları kabul ettiğin anlamına gelir."] },
          { h: "Uygulanacak hukuk", p: ["Bu koşullara Türkiye Cumhuriyeti hukuku uygulanır; tüketici olarak sahip olduğun zorunlu haklar saklıdır."] },
          { h: "İletişim", p: [contact(true), `Posta adresi: ${address(true)}`] },
        ],
      }
    : {
        title: "Terms of use",
        lead: "The rules for using Photomunity (end user licence agreement). By creating an account or using the app you accept these terms.",
        updated: "Last updated",
        sections: [
          {
            h: "The service",
            p: [
              who(false),
              "Photomunity is a platform where photographers share their work, comment and critique, message each other, make voice and video calls, build communities and run contests.",
              contact(false),
            ],
          },
          {
            h: "Apple and app stores",
            p: [
              "These terms supplement Apple's Standard End User License Agreement (Standard EULA); if you downloaded the app from the App Store both apply, and the community rules and zero-tolerance policy in these terms continue to apply in any case.",
              "This agreement is between you and us, not Apple. We, not Apple, are responsible for the app and its content; Apple has no obligation to provide maintenance or support for the app. We, not Apple, handle any product liability, legal compliance or intellectual property claims relating to the app.",
              "You must comply with the app store's usage rules. Apple and its subsidiaries are third-party beneficiaries of these terms and, once you accept them, have the right to enforce them against you.",
            ],
          },
          {
            h: "Licence to use the app",
            p: [
              "We grant you a personal, non-transferable, non-exclusive, revocable licence to use the app on devices you own or control for personal, non-commercial purposes. You may not copy, reverse engineer or rent the app, or scrape the service with automated tools.",
            ],
          },
          {
            h: "Your account",
            p: [
              "You must be at least 13 to create an account (or older if your country sets a higher age). You are responsible for the accuracy of your information and for keeping your password safe.",
              "You can permanently delete your account at any time in the app under Settings > Delete account.",
            ],
          },
          {
            h: "Your content stays yours",
            p: [
              "You keep the rights to the photos you upload and the content you write. You give Photomunity a worldwide, free, non-exclusive permission only as needed to run the service: to show your content on the site and in the app, store it, create copies at suitable sizes, make it findable in search (including automatic tagging) and preview it in shared links. The permission ends when you delete the content or your account (except for copies others have already seen or that remain briefly in backups).",
              "Upload only content you have the rights to. You may not post someone else's photo as your own, and you must respect the rights and privacy of people in your photos. If you believe your copyright is infringed, report the content or contact us.",
            ],
          },
          {
            h: "Community rules: zero tolerance",
            p: [
              "Photomunity has ZERO TOLERANCE for objectionable content and abusive users. By accepting these terms you agree not to post or do any of the following:",
              "Nudity, pornography or sexual content; any content that sexualises or exploits children (reported to the authorities); content that glorifies or encourages violence, gore, torture or self-harm; hate speech or degrading or discriminating against people based on race, ethnicity, religion, gender, sexual orientation, disability or similar traits; harassment, bullying, threats, or persistent unwanted messages or calls; sharing other people's personal information without permission; illegal activity, drug or weapon sales; propaganda for terrorist or violent organisations; fraud, spam or malicious links; impersonation; posting other people's content without permission; collecting votes, likes or followers with fake accounts or automated tools; attempting to break the security of the service.",
              "Profanity filtering is applied to messages, comments and names and, when enabled, uploaded images are screened automatically. These filters do not remove your responsibility to follow the rules.",
            ],
          },
          {
            h: "Reporting, blocking and enforcement",
            p: [
              "You can report photos, comments, messages and users you find objectionable with the in-app “Report” option. When you block a user, they can no longer message or call you and their content is hidden from you.",
              "Reports are reviewed by our moderators and acted on within 24 hours. Content that breaks the rules is removed, and the user who posted it is warned, suspended or permanently banned. For severe violations (e.g. child exploitation, serious threats) the account is closed immediately without warning and, where appropriate, reported to the authorities.",
              "Banned users may not try to get around a ban by creating a new account. If you want to appeal a decision, contact us.",
            ],
          },
          {
            h: "Messages, groups and calls",
            p: [
              "The same community rules apply in one-to-one and group messages and in voice and video calls. Recording a call, or distributing screenshots or content of a conversation, without the other person's consent is prohibited.",
              "Group admins are expected to keep order in their groups and may remove members who break the rules; this does not limit our right to enforce these terms. You can choose who may message or call you in your privacy settings.",
            ],
          },
          {
            h: "Contests",
            p: [
              "Contests are run by community admins; rules, prizes and prize delivery are the organising community's responsibility. Photomunity only provides the platform. Apple is not a sponsor of, and is not involved in, any contest.",
              "Public voting is protected by a bot check; fraudulent votes are excluded and the entry may be disqualified.",
            ],
          },
          {
            h: "AI tags",
            p: [
              "Your photos are tagged automatically with AI (Anthropic Claude) so they can be found in smart search. Tags are generated automatically and may be inaccurate; as the owner you can remove any tag. See the privacy policy for details.",
            ],
          },
          {
            h: "Pro subscription (where offered)",
            p: [
              "Where offered, Pro is a monthly or yearly auto-renewing subscription. The price and period are shown before purchase. On iOS, payment is charged to your Apple ID account when you confirm the purchase.",
              "The subscription renews automatically for the same period and price unless cancelled at least 24 hours before the end of the current period; your account is charged for renewal within the 24 hours before the period ends.",
              "Subscriptions bought in the app can be managed and cancelled in your App Store account settings (Settings > [your name] > Subscriptions) or in Google Play; web subscriptions on the Pro page. Cancellation takes effect at the end of the current period. Refunds follow the rules of the store where you purchased. Deleting your account does not cancel a subscription.",
            ],
          },
          {
            h: "Ads (where offered)",
            p: ["Ads may be shown on the free plan. Ad and tracking choices depend on your consent as described in the privacy policy."],
          },
          {
            h: "Liability",
            p: [
              "We provide the service as is and cannot guarantee it will be uninterrupted or error-free. Users are responsible for the content they share and their conversations. To the extent permitted by law we are not liable for indirect damages; mandatory consumer rights you have are not affected.",
            ],
          },
          {
            h: "Termination",
            p: [
              "You can end this agreement at any time by deleting your account. If you break these terms we may suspend or close your account and block your access to the service.",
            ],
          },
          { h: "Changes", p: ["When we update these terms we change the date above and announce significant changes in advance. Continuing to use the service after a change means you accept the new terms."] },
          { h: "Governing law", p: ["These terms are governed by the laws of the Republic of Türkiye; mandatory consumer rights you have are not affected."] },
          { h: "Contact", p: [contact(false), `Postal address: ${address(false)}`] },
        ],
      };
}
