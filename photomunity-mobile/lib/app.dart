import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/config.dart';
import 'core/diagnostics.dart';
import 'core/l10n.dart';
import 'core/theme.dart';
import 'router.dart';
import 'widgets/crash_report_dialog.dart';
import 'screens/call_screen.dart';
import 'state/call_controller.dart';
import 'state/providers.dart';
import 'widgets/design.dart' show openWebRoute;

class PhotomunityApp extends ConsumerWidget {
  const PhotomunityApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    ref.watch(
      realtimeProvider,
    ); // oturum açıkken WebSocket bağlantısını canlı tutar
    // RevenueCat kullanıcısını oturumla eşler (Pro kapalıyken RevenueCat hiç başlatılmaz)
    if (AppConfig.proEnabled) ref.watch(purchasesProvider);
    ref.listen(authProvider, (_, next) {
      final me = next.asData?.value;
      // Reklam kapalıyken AdMob, izin formu ve izleme izni (ATT) hiç başlatılmaz
      if (AppConfig.adsEnabled && me != null && !me.isPro) {
        ref
            .read(adsProvider)
            .start(); // izin formu + AdMob, yalnızca reklam görecekler için
      }
    });
    ref.listen(authProvider, (prev, next) {
      final wasIn = prev?.asData?.value != null;
      final isIn = next.asData?.value != null;
      if (isIn && !wasIn) ref.read(pushProvider).enable();
    });
    ref.listen(pendingRouteProvider, (_, route) {
      if (route == null) return;
      ref.read(pendingRouteProvider.notifier).clear();
      if (ref.read(authProvider).asData?.value == null) return;
      if (!openWebRoute(route, ref.read(localeProvider).languageCode)) router.push(route);
    });
    // Arama ekranı: gelen/giden arama başlayınca (oturum açılış yönlendirmesi bittikten sonra) açılır
    ref.listen(callProvider, (prev, next) {
      if (next == null || !next.showScreen || next.phase == CallPhase.ended) return;
      if (prev != null && prev.call.id == next.call.id && prev.showScreen) return;
      openCallScreen(router);
    });
    // Uygulama önceki kullanımda beklenmedik şekilde kapandıysa kaydı göster (Android, kapalı test)
    ref.listen(crashReportProvider, (_, next) {
      final report = next.asData?.value;
      if (report != null) showCrashReport(router, report);
    });
    return MaterialApp.router(
      title: 'Photomunity',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      locale: ref.watch(localeProvider),
      supportedLocales: L10n.supported,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      routerConfig: router,
    );
  }
}
