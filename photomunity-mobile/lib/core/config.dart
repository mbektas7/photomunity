/// Derleme anında verilir:
/// flutter run --dart-define=API_URL=http://10.0.2.2:8000/api/v1 --dart-define=GOOGLE_SERVER_CLIENT_ID=...
class AppConfig {
  static const apiUrl = String.fromEnvironment(
    'API_URL',
    defaultValue: 'http://localhost:8000/api/v1',
  );

  /// Gerçek zamanlı mesajlar. Verilmezse API adresinden türetilir (http→ws, sonuna /ws).
  static const _wsUrl = String.fromEnvironment('WS_URL');
  static String get wsUrl => _wsUrl.isNotEmpty
      ? _wsUrl
      : '${apiUrl.replaceFirst(RegExp('^http'), 'ws')}/ws';

  /// Harita altlığı (raster). CARTO artık uygulamalar için anahtar istiyor; üretim adresleri (anahtarlı) repoya girmeyen config/prod.keys.json'da.
  /// Anahtarsız varsayılanlar yerel geliştirmede "API key required" görseli gösterebilir.
  static const mapTilesLight = String.fromEnvironment(
    'MAP_TILES_LIGHT',
    defaultValue:
        'https://{s}.basemaps.cartocdn.com/light_all/{z}/{x}/{y}{r}.png',
  );
  static const mapTilesDark = String.fromEnvironment(
    'MAP_TILES_DARK',
    defaultValue:
        'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png',
  );
  static const mapAttribution = String.fromEnvironment(
    'MAP_ATTRIBUTION',
    defaultValue: '© OpenStreetMap katkıcıları © CARTO',
  );

  /// Yayın anahtarları. Varsayılan kapalı: ilk App Store sürümü reklamsız ve aboneliksiz.
  /// Kapalıyken AdMob ve RevenueCat hiç başlatılmaz, reklam alanları ve Pro satın alma girişleri gizlenir,
  /// izleme izni (ATT) istenmez. Açmak için config/prod.json'da "ADS_ENABLED": "true" / "PRO_ENABLED": "true".
  /// Reklamı açarken: Info.plist'e NSUserTrackingUsageDescription + SKAdNetworkItems, Podfile'a
  /// PERMISSION_APP_TRACKING_TRANSPARENCY=1, Secrets.xcconfig'e gerçek ADMOB_APP_ID ve gerçek ADMOB_BANNER_IOS gerekir.
  static const adsEnabled = bool.fromEnvironment('ADS_ENABLED');
  static const proEnabled = bool.fromEnvironment('PRO_ENABLED');

  /// AdMob reklam birimleri. Varsayılanlar Google'ın resmi TEST birimleridir; yayından önce gerçekleriyle değiştirin.
  static const admobBannerAndroid = String.fromEnvironment(
    'ADMOB_BANNER_ANDROID',
    defaultValue: 'ca-app-pub-3940256099942544/6300978111',
  );
  static const admobBannerIos = String.fromEnvironment(
    'ADMOB_BANNER_IOS',
    defaultValue: 'ca-app-pub-3940256099942544/2934735716',
  );

  /// RevenueCat herkese açık SDK anahtarları (platform başına).
  static const revenueCatIos = String.fromEnvironment('RC_IOS_KEY');
  static const revenueCatAndroid = String.fromEnvironment('RC_ANDROID_KEY');

  /// Yönetim ekranları (yarışma kurma, jüri, topluluk ayarları) web'de açılır.
  static const webUrl = String.fromEnvironment(
    'WEB_URL',
    defaultValue: 'http://localhost:3000',
  );

  /// Google'ın id_token'ı backend için imzalaması için web (server) client id. Backend'in GOOGLE_CLIENT_IDS listesinde olmalı.
  static const googleServerClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
  );

  /// iOS için ayrı client id (Android'de gerekmez).
  static const googleIosClientId = String.fromEnvironment(
    'GOOGLE_IOS_CLIENT_ID',
  );

  // Backend varsayılanlarıyla aynı; kesin kontrol sunucudadır.
  static const minBytes = 0;
  static const maxBytes = 40000000;
  static const minLongEdge = 1080;
}
