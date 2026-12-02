import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'call_kit.dart';

/// FCM kaydı ve bildirime dokunma yönlendirmesi.
/// Firebase yapılandırılmamışsa (google-services dosyaları yoksa) sessizce devre dışı kalır.
class PushService {
  PushService({
    required this.api,
    required this.onOpen,
    required this.onForeground,
    this.inCall,
  });

  final ApiClient api;
  final void Function(Map<String, String> data) onOpen;
  final void Function() onForeground;

  /// Bu cihaz bu aramanın içinde mi (açık olan aramaya gelen "call_ended" yok sayılır).
  final bool Function(String callId)? inCall;

  bool _ready = false;
  String? _token;
  final _subs = <StreamSubscription<dynamic>>[];

  Future<void> _init() async {
    if (_ready) return;
    try {
      await Firebase.initializeApp();
      _ready = true;
    } catch (e) {
      debugPrint('Push devre dışı: $e');
      return;
    }
    // Android: uygulama kapalı/arka plandayken gelen arama veri mesajları
    FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
    final m = FirebaseMessaging.instance;
    // Uygulama kapalıyken bildirime dokunulduysa
    final initial = await m.getInitialMessage();
    if (initial != null) onOpen(_data(initial));
    _subs
      ..add(
        FirebaseMessaging.onMessageOpenedApp.listen(
          (msg) => onOpen(_data(msg)),
        ),
      )
      ..add(FirebaseMessaging.onMessage.listen(_foreground))
      ..add(m.onTokenRefresh.listen(_register));
  }

  void _foreground(RemoteMessage msg) {
    final type = msg.data['type'];
    // Ön planda gelen arama gerçek zamanlı bağlantıyla uygulama içinde gösterilir
    if (type == 'call_incoming') return;
    if (type == 'call_ended') {
      final id = msg.data['call_id'] as String?;
      if (id != null && !(inCall?.call(id) ?? false)) CallKit.end(id);
      return;
    }
    onForeground();
  }

  Map<String, String> _data(RemoteMessage m) =>
      m.data.map((k, v) => MapEntry(k, '$v'));

  /// Bildirim izni sorulurken tamamlanmamış olur; "Nasıl çalışır" tanıtımları sistem penceresinin üstüne açılmasın diye bekler.
  static Future<void> permissionPrompt = Future.value();

  /// Oturum açıldığında çağrılır: izin ister, token'ı backend'e kaydeder.
  Future<void> enable() async {
    unawaited(registerVoip());
    final prompt = Completer<void>();
    permissionPrompt = prompt.future;
    try {
      await _enable(prompt);
    } finally {
      if (!prompt.isCompleted) prompt.complete();
    }
  }

  Future<void> _enable(Completer<void> prompt) async {
    await _init();
    if (!_ready) return;
    final m = FirebaseMessaging.instance;
    final settings = await m.requestPermission();
    prompt.complete();
    if (settings.authorizationStatus == AuthorizationStatus.denied) return;
    if (Platform.isIOS && await m.getAPNSToken() == null) {
      // APNs token'ı ilk açılışta birkaç saniye gecikebilir
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    final token = await m.getToken();
    if (token != null) await _register(token);
  }

  Future<void> _register(String token) async {
    _token = token;
    try {
      await api.post<dynamic>('/devices', {
        'token': token,
        'platform': Platform.isIOS ? 'ios' : 'android',
      });
    } catch (e) {
      debugPrint('Cihaz kaydı başarısız: $e');
    }
  }

  String? _voipToken;

  /// iOS: PushKit (VoIP) token'ı gelen aramalar için kaydedilir (normal bildirimlerde kullanılmaz).
  Future<void> registerVoip() async {
    final token = await CallKit.voipToken();
    if (token == null || token == _voipToken) return;
    try {
      await api.post<dynamic>('/devices', {'token': token, 'platform': 'ios_voip'});
      _voipToken = token;
    } catch (e) {
      debugPrint('VoIP cihaz kaydı başarısız: $e');
    }
  }

  /// Çıkışta (token'lar silinmeden önce) çağrılır; bu cihaz artık bu hesabın bildirimlerini almaz.
  Future<void> disable() async {
    final voip = _voipToken;
    if (voip != null) {
      try {
        await api.delete<dynamic>('/devices/${Uri.encodeComponent(voip)}');
      } catch (_) {}
      _voipToken = null;
    }
    final token = _token;
    if (token == null) return;
    try {
      await api.delete<dynamic>('/devices/${Uri.encodeComponent(token)}');
    } catch (_) {}
    _token = null;
  }

  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
  }
}
