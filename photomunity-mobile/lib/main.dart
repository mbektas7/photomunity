import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'state/call_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  // Hatalı bir istek (ör. 404) sessizce tekrar denenmesin; kullanıcı "Tekrar dene" ile karar verir.
  final container = ProviderContainer(retry: (retryCount, error) => null);
  // Aramalar arayüzden bağımsız başlar: iOS'ta VoIP push uygulamayı ekransız açtığında da
  // CallKit'ten gelen "Cevapla/Reddet" işlenir.
  container.read(callProvider);
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const PhotomunityApp(),
    ),
  );
}
