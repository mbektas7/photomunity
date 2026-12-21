// Soğuk açılışta gelen bağlantılar splash'te kaybolmaz; ağ hatası oturumu kapatmaz; yeni metinler TR/EN.
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photomunity/core/api_client.dart';
import 'package:photomunity/core/auth_redirect.dart';
import 'package:photomunity/core/l10n.dart';

String? go(AuthRedirect r, AuthGate gate, String location, {bool welcomePending = false}) {
  final uri = Uri.parse(location);
  return r(gate: gate, uri: uri, path: uri.path, welcomePending: welcomePending);
}

void main() {
  test('açılıştaki bağlantı oturum çözülünce açılır', () {
    final r = AuthRedirect();
    expect(go(r, AuthGate.loading, '/p/abc'), '/splash');
    expect(go(r, AuthGate.loading, '/splash'), isNull);
    expect(go(r, AuthGate.signedIn, '/splash'), '/p/abc');
    // Bir kez kullanılır
    expect(go(r, AuthGate.signedIn, '/splash'), '/feed');
  });

  test('oturum yoksa giriş isteyen bağlantı girişten sonra açılır', () {
    final r = AuthRedirect();
    expect(go(r, AuthGate.loading, '/invite/community?token=t1'), '/splash');
    expect(go(r, AuthGate.signedOut, '/splash'), '/welcome');
    expect(go(r, AuthGate.signedIn, '/login'), '/invite/community?token=t1');
  });

  test('e-posta bağlantıları oturum beklemeden açılır', () {
    final r = AuthRedirect();
    expect(go(r, AuthGate.loading, '/reset-password?token=x'), isNull);
    expect(go(r, AuthGate.signedOut, '/verify-email?token=y'), isNull);
    expect(go(r, AuthGate.signedIn, '/reset-password?token=x'), isNull);
  });

  test('dil önekli bağlantı önce çözülür', () {
    final r = AuthRedirect();
    expect(go(r, AuthGate.loading, '/tr/p/abc'), '/p/abc');
    expect(go(r, AuthGate.loading, '/en/reset-password?token=z'), '/reset-password?token=z');
  });

  test('ağ hatası girişe değil tekrar dene ekranına götürür', () {
    final r = AuthRedirect();
    expect(go(r, AuthGate.loading, '/u/ayse'), '/splash');
    expect(go(r, AuthGate.offline, '/splash'), '/offline');
    expect(go(r, AuthGate.offline, '/offline'), isNull);
    // Yeniden denenirken hata ekranında kalınır
    expect(go(r, AuthGate.loading, '/offline'), isNull);
    expect(go(r, AuthGate.signedIn, '/offline'), '/u/ayse');
  });

  test('varsayılanlar korunur', () {
    final r = AuthRedirect();
    expect(go(r, AuthGate.loading, '/feed'), '/splash');
    expect(go(r, AuthGate.signedOut, '/splash'), '/welcome');
    expect(go(r, AuthGate.signedOut, '/settings'), '/welcome');
    expect(go(r, AuthGate.signedIn, '/login'), '/feed');
    expect(go(r, AuthGate.signedIn, '/login', welcomePending: true), '/onboarding');
    expect(go(r, AuthGate.signedIn, '/feed'), isNull);
    // Oturum yokken giriş istemeyen kayıtlı rota unutulur
    expect(go(r, AuthGate.loading, '/settings'), '/splash');
    expect(go(r, AuthGate.signedOut, '/splash'), '/welcome');
    expect(go(r, AuthGate.signedIn, '/login'), '/feed');
  });

  test('ham istisna metni kullanıcıya gösterilmez', () {
    final e = ApiException.from(StateError('Null check operator used on a null value'));
    expect(e.code, 'unknown');
    expect(e.message, isEmpty);
    // HTML gövdeli 5xx "çevrimdışısın" sayılmaz; yalnızca yanıt hiç yoksa 'network'
    final o = RequestOptions(path: '/me');
    final html = DioException(requestOptions: o, response: Response(requestOptions: o, statusCode: 502, data: '<html>'));
    expect(ApiException.from(html).code, 'server');
    expect(ApiException.from(DioException.connectionError(requestOptions: o, reason: 'x')).code, 'network');
  });

  test('yeni metinler TR/EN', () {
    for (final code in ['tr', 'en']) {
      final t = L10n(Locale(code));
      for (final k in ['common.not_found', 'common.go_feed', 'location.denied', 'location.blocked',
          'location.services_off', 'location.failed', 'location.open_settings']) {
        expect(t(k), isNot(k), reason: '$code $k');
      }
    }
  });
}
