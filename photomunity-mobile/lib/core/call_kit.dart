import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';

import 'api_client.dart';
import 'token_store.dart';

/// Sistem arama arayüzü (iOS CallKit, Android tam ekran gelen arama bildirimi).
///
/// iOS'ta gelen arama VoIP push'u ile AppDelegate.swift'te (yerel kodda) CallKit'e bildirilir;
/// Android'de FCM veri mesajı ([firebaseBackgroundHandler]) aynı arayüzü buradan açar.
/// Arama kimliği (UUID) CallKit kimliği olarak da kullanılır.
class CallKit {
  static bool get supported => !kIsWeb && (Platform.isIOS || Platform.isAndroid);

  /// Sunucudaki çalma süresiyle aynı (40 sn sonra cevapsız sayılır).
  static const ringMillis = 40000;

  static CallKitParams params({
    required String id,
    required String callerName,
    String? username,
    String? avatar,
    required bool video,
    String? conversationId,
    bool tr = true,
  }) => CallKitParams(
    id: id,
    nameCaller: callerName,
    appName: 'Photomunity',
    avatar: avatar,
    handle: username == null ? null : '@$username',
    type: video ? 1 : 0,
    duration: ringMillis,
    // Cevapsız arama bildirimini sunucu (call_missed) gönderir
    missedCallNotification: const NotificationParams(showNotification: false),
    callingNotification: NotificationParams(
      showNotification: true,
      isShowCallback: true,
      subtitle: tr ? 'Görüşme sürüyor' : 'Call in progress',
      callbackText: tr ? 'Kapat' : 'Hang up',
    ),
    extra: {'call_id': id, 'conversation_id': ?conversationId, 'kind': video ? 'video' : 'audio'},
    android: AndroidParams(
      isCustomNotification: true,
      isShowLogo: false,
      ringtonePath: 'system_ringtone_default',
      backgroundColor: '#14110F',
      actionColor: '#4CAF50',
      textColor: '#ffffff',
      incomingCallNotificationChannelName: tr ? 'Gelen aramalar' : 'Incoming calls',
      missedCallNotificationChannelName: tr ? 'Cevapsız aramalar' : 'Missed calls',
      isShowCallID: false,
      isShowFullLockedScreen: true,
      textAccept: tr ? 'Cevapla' : 'Accept',
      textDecline: tr ? 'Reddet' : 'Decline',
    ),
    ios: const IOSParams(
      handleType: 'generic',
      supportsVideo: true,
      maximumCallGroups: 1,
      maximumCallsPerCallGroup: 1,
      supportsDTMF: false,
      supportsHolding: false,
      supportsGrouping: false,
      supportsUngrouping: false,
      includesCallsInRecents: false,
      ringtonePath: 'system_ringtone_default',
    ),
  );

  /// Android: FCM `call_incoming` verisinden gelen arama ekranını açar.
  static Future<void> showIncomingFromData(Map<String, dynamic> d) async {
    final id = d['call_id'] as String?;
    if (id == null) return;
    final tr = PlatformDispatcher.instance.locale.languageCode != 'en';
    final avatar = d['caller_avatar'] as String?;
    await FlutterCallkitIncoming.showCallkitIncoming(
      params(
        id: id,
        callerName: (d['caller_name'] as String?) ?? 'Photomunity',
        username: d['caller_username'] as String?,
        avatar: avatar == null || avatar.isEmpty || avatar == 'None' ? null : avatar,
        video: d['kind'] == 'video',
        conversationId: d['conversation_id'] as String?,
        tr: tr,
      ),
    );
  }

  /// Sistem arama arayüzündeki aramayı kapatır (çalıyorsa susturur, sürüyorsa bitirir).
  static Future<void> end(String id) async {
    if (!supported) return;
    try {
      await FlutterCallkitIncoming.endCall(id);
    } catch (_) {}
  }

  /// Android: süren arama bildirimi ve ön plan hizmeti; uygulama arka plana geçince mikrofon ve kamera
  /// kesilmez. Hizmet o an verilmiş izinlere göre açılır, bu yüzden mikrofon/kamera açıldıktan sonra çağrılır.
  static Future<void> startOngoing(CallKitParams p) async {
    if (!supported || !Platform.isAndroid) return;
    try {
      await FlutterCallkitIncoming.startCall(p);
    } catch (_) {}
  }

  static Future<void> connected(String id) async {
    if (!supported) return;
    try {
      await FlutterCallkitIncoming.setCallConnected(id);
    } catch (_) {}
  }

  static Future<void> endAll() async {
    if (!supported) return;
    try {
      await FlutterCallkitIncoming.endAllCalls();
    } catch (_) {}
  }

  /// Sistem arayüzündeki aramalar (iOS: CallKit'teki tümü, Android: sonuncusu).
  static Future<List<CallKitParams>> active() async {
    if (!supported) return const [];
    try {
      return await FlutterCallkitIncoming.activeCalls();
    } catch (_) {
      return const [];
    }
  }

  /// iOS PushKit (VoIP) cihaz token'ı; Android'de boş.
  static Future<String?> voipToken() async {
    if (!supported || !Platform.isIOS) return null;
    try {
      final t = await FlutterCallkitIncoming.getDevicePushTokenVoIP();
      return t == null || t.isEmpty ? null : t;
    } catch (_) {
      return null;
    }
  }
}

/// Arka planda (uygulama kapalı/arka planda) gelen FCM veri mesajları.
/// Android'de gelen arama tam ekran arama arayüzüyle gösterilir; biten arama arayüzden kaldırılır.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  final type = message.data['type'];
  if (type != 'call_incoming' && type != 'call_ended') return;
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp();
  } catch (_) {}
  if (type == 'call_ended') {
    final id = message.data['call_id'] as String?;
    if (id == null) return;
    // Arama başka cihazda açıldığında da gelir: bu cihazda kabul edilmiş aramayı kapatma
    final active = await CallKit.active();
    if (active.any((k) => k.id.toLowerCase() == id.toLowerCase() && k.isAccepted)) return;
    await CallKit.end(id);
    return;
  }
  // Uygulama kapalıyken "Reddet"e basılırsa sunucuya bildirmek için arka plan dinleyicisi
  if (Platform.isAndroid) {
    try {
      await FlutterCallkitIncoming.onBackgroundMessage(callKitBackgroundHandler);
    } catch (_) {}
  }
  await CallKit.showIncomingFromData(message.data);
}

/// Android: uygulamanın arayüzü yokken CallKit olayları (ör. bildirimden reddetme).
/// Kabul, uygulama açılınca etkin aramalar sorgulanarak işlenir (bkz. CallController.reconcile).
@pragma('vm:entry-point')
Future<void> callKitBackgroundHandler(CallEvent event) async {
  if (event is! CallEventActionCallDecline) return;
  final id = event.callKitParams.id;
  final api = ApiClient(tokens: TokenStore(), localeCode: () => 'tr');
  try {
    await api.post<dynamic>('/calls/$id/decline');
  } catch (_) {}
}
