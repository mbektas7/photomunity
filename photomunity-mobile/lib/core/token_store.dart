import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class Tokens {
  const Tokens(this.access, this.refresh);
  final String access;
  final String refresh;

  factory Tokens.fromJson(Map<String, dynamic> j) =>
      Tokens(j['access_token'] as String, j['refresh_token'] as String);
}

/// Token'lar iOS Keychain / Android Keystore'da saklanır.
class TokenStore {
  TokenStore([FlutterSecureStorage? storage])
    : _s = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;
  Tokens? _cache;

  static const _a = 'fg_access';
  static const _r = 'fg_refresh';

  // iOS: asıl kayıtlar yalnızca kilit açıkken okunabilir. Kilitli telefonda gelen bir aramayı
  // (VoIP push uygulamayı arka planda başlatır) kabul/ret edebilmek için ilk kilit açılışından
  // sonra okunabilen, yalnız bu cihazda kalan (yedeğe girmeyen) bir kopya da tutulur.
  static const _bgA = 'fg_access_bg';
  static const _bgR = 'fg_refresh_bg';
  static const _bgOptions = IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device);

  Future<Tokens?> read() async {
    if (_cache != null) return _cache;
    if (Platform.isIOS) {
      // Kopya her kayıtta güncellenir, kilitliyken de okunabilir: önce o
      try {
        final a = await _s.read(key: _bgA, iOptions: _bgOptions);
        final r = await _s.read(key: _bgR, iOptions: _bgOptions);
        if (a != null && r != null) return _cache = Tokens(a, r);
      } catch (_) {}
    }
    final a = await _s.read(key: _a);
    final r = await _s.read(key: _r);
    if (a == null || r == null) return null;
    _cache = Tokens(a, r);
    await _writeBg(_cache!); // eski sürümden gelen oturum: kopyayı oluştur
    return _cache;
  }

  Future<void> _writeBg(Tokens t) async {
    if (!Platform.isIOS) return;
    try {
      await _s.write(key: _bgA, value: t.access, iOptions: _bgOptions);
      await _s.write(key: _bgR, value: t.refresh, iOptions: _bgOptions);
    } catch (_) {}
  }

  Future<void> save(Tokens t) async {
    _cache = t;
    if (Platform.isIOS) {
      await _writeBg(t);
      // Kilitliyken asıl kayda yazılamaz; okuma önce kopyaya baktığı için yenilenen token kaybolmaz
      try {
        await _s.write(key: _a, value: t.access);
        await _s.write(key: _r, value: t.refresh);
      } catch (_) {}
      return;
    }
    await _s.write(key: _a, value: t.access);
    await _s.write(key: _r, value: t.refresh);
  }

  Future<void> clear() async {
    _cache = null;
    if (Platform.isIOS) {
      try {
        await _s.delete(key: _bgA, iOptions: _bgOptions);
        await _s.delete(key: _bgR, iOptions: _bgOptions);
      } catch (_) {}
    }
    await _s.delete(key: _a);
    await _s.delete(key: _r);
  }
}
