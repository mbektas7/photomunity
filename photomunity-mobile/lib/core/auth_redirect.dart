/// Yönlendirme için oturum durumu.
enum AuthGate {
  /// Kayıtlı token'lar okunuyor / profil yükleniyor
  loading,
  signedIn,
  signedOut,

  /// Token var ama profil ağ/sunucu hatasıyla yüklenemedi: girişe atılmaz, tekrar dene ekranı açılır
  offline,
}

/// Router'ın oturuma göre yönlendirme kuralları (test edilebilsin diye widget'lardan ayrı).
class AuthRedirect {
  static const publicPaths = {'/welcome', '/login', '/register', '/forgot-password'};
  // E-posta bağlantıları oturumdan bağımsız açılır
  static const openPaths = {'/verify-email', '/reset-password'};

  /// Açılışta ya da giriş gerektiren bir bağlantıyla gelindiyse oturum çözülünce / girişten sonra oraya dönülür
  String? afterLogin;

  /// Oturum yokken girişten sonraya saklanan bağlantılar
  static bool _needsSignIn(String path) =>
      path.startsWith('/invite/') ||
      path.startsWith('/contests/') ||
      path.startsWith('/c/') ||
      path.startsWith('/p/') ||
      path.startsWith('/u/');

  String? call({
    required AuthGate gate,
    required Uri uri,
    required String path,
    bool welcomePending = false,
  }) {
    // Web bağlantıları dil önekiyle gelebilir (/tr/p/…, /en/contests/…)
    final localized = RegExp(r'^/(tr|en)(/.*)?$').firstMatch(uri.path);
    if (localized != null) {
      final rest = localized.group(2) ?? '/feed';
      return uri.hasQuery ? '$rest?${uri.query}' : rest;
    }
    if (openPaths.contains(path)) return null;
    switch (gate) {
      case AuthGate.loading:
        // Yeniden deneme sürerken hata ekranı yerinde kalır (yükleniyor gösterir)
        if (path == '/splash' || path == '/offline') return null;
        // Soğuk açılışta gelen bağlantı (universal link) splash'e giderken kaybolmasın
        _remember(uri, path);
        return '/splash';
      case AuthGate.offline:
        if (path == '/offline') return null;
        if (path != '/splash') _remember(uri, path);
        return '/offline';
      case AuthGate.signedIn:
      case AuthGate.signedOut:
        break;
    }
    final signedIn = gate == AuthGate.signedIn;
    if (path == '/splash' || path == '/offline') {
      final next = afterLogin;
      if (signedIn) {
        afterLogin = null;
        return next ?? '/feed';
      }
      // Oturum yok: giriş isteyen bağlantı girişten sonraya saklanır, diğerleri unutulur
      if (next != null && !_needsSignIn(Uri.parse(next).path)) afterLogin = null;
      return '/welcome';
    }
    if (path == '/settings' && !signedIn) return '/welcome';
    if (!signedIn && !publicPaths.contains(path)) {
      if (_needsSignIn(path)) afterLogin = uri.toString();
      return '/welcome';
    }
    if (signedIn && publicPaths.contains(path)) {
      if (welcomePending) return '/onboarding';
      final next = afterLogin;
      afterLogin = null;
      return next ?? '/feed';
    }
    return null;
  }

  void _remember(Uri uri, String path) {
    if (publicPaths.contains(path) || path == '/feed') return;
    afterLogin = uri.toString();
  }
}
