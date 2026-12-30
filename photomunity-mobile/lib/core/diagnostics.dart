import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Kapalı test için çökme kaydı (yalnızca Android). Rapor telefonda kalır; kullanıcı isterse kopyalar.
class Diagnostics {
  static const _channel = MethodChannel('photomunity/diagnostics');

  /// Arama adımını kaydeder; uygulama kapanırsa raporda son adım görünür. İçerik ya da kişi bilgisi yazılmaz.
  static void step(String name) {
    if (!Platform.isAndroid) return;
    unawaited(_channel.invokeMethod<void>('step', name).catchError((_) {}));
  }

  static Future<String?> takeReport() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('takeReport');
    } catch (_) {
      return null;
    }
  }
}

/// Önceki oturum beklenmedik şekilde kapandıysa rapor (yoksa null).
final crashReportProvider = FutureProvider<String?>((ref) => Diagnostics.takeReport());
