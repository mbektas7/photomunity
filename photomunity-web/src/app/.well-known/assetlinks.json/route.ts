/**
 * Android App Links doğrulaması. ANDROID_CERT_SHA256: Play Console → Uygulama bütünlüğü → imzalama anahtarının
 * SHA-256 parmak izi (birden fazlaysa virgülle). Boşsa liste boş döner ve bağlantılar tarayıcıda açılır.
 */
const PACKAGE = process.env.ANDROID_PACKAGE || "app.photomunity.photomunity";
// Play uygulama imzalama sertifikaları (gizli değil; Play Console → Uygulama imzalama). Cihazın Android sürümüne göre
// farklı anahtar görülebildiği için güncel ve önceki anahtarların hepsi listelenir. Ortam değişkeni verilirse o geçerlidir.
const PLAY_CERTS = [
  "77:AD:71:EE:CA:B8:6A:7A:93:FF:5B:08:D3:23:57:B8:BC:34:C0:53:25:8B:F0:8B:C2:50:80:F4:4C:A8:9C:B4",
  "CC:31:6B:49:EC:43:4B:77:4F:1A:25:D9:F1:DE:0A:53:75:83:6F:6A:E8:B2:FC:C0:86:ED:34:88:44:FB:9E:E7",
  "E7:77:C3:9D:40:37:5B:2B:EB:85:3F:63:30:B1:5E:54:20:44:40:E0:3A:FD:C4:73:39:4E:57:78:EE:9A:C6:18",
].join(",");
const FINGERPRINTS = (process.env.ANDROID_CERT_SHA256 || PLAY_CERTS).split(",").map((s) => s.trim()).filter(Boolean);

export function GET() {
  return Response.json(
    FINGERPRINTS.length
      ? [{ relation: ["delegate_permission/common.handle_all_urls"],
           target: { namespace: "android_app", package_name: PACKAGE, sha256_cert_fingerprints: FINGERPRINTS } }]
      : [],
  );
}
