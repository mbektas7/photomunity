// Canlı yerel API'ye karşı sohbet akışları (gönder, düzenle). Normal `flutter test` çalıştırmasında atlanır:
//   flutter test test/live_chat_test.dart \
//     --dart-define=API_URL=http://localhost:8010/api/v1 \
//     --dart-define=LIVE_LOGIN=email:parola \
//     --dart-define=LIVE_GROUP=<grup kimliği> [--dart-define=LIVE_PIN=true (yönetici)] [--dart-define=LIVE_RT=true]
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photomunity/core/config.dart';
import 'package:photomunity/core/l10n.dart';
import 'package:photomunity/core/theme.dart';
import 'package:photomunity/core/token_store.dart';
import 'package:photomunity/screens/messages_screens.dart';
import 'package:photomunity/state/call_controller.dart';
import 'package:photomunity/state/providers.dart';

const _login = String.fromEnvironment('LIVE_LOGIN');
const _group = String.fromEnvironment('LIVE_GROUP');

class _MemoryTokens extends TokenStore {
  _MemoryTokens(this._t);
  Tokens? _t;
  @override
  Future<Tokens?> read() async => _t;
  @override
  Future<void> save(Tokens t) async => _t = t;
  @override
  Future<void> clear() async => _t = null;
}

void main() {
  testWidgets('canlı: grupta gönder ve düzenle', (tester) async {
    if (_login.isEmpty || _group.isEmpty) return;
    HttpOverrides.global = null;
    Tokens? tokens;
    await tester.runAsync(() async {
      final sep = _login.indexOf(':');
      final c = HttpClient();
      final req = await c.postUrl(Uri.parse('${AppConfig.apiUrl}/auth/login'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'email': _login.substring(0, sep), 'password': _login.substring(sep + 1)}));
      final body = jsonDecode(await (await req.close()).transform(utf8.decoder).join()) as Map<String, dynamic>;
      tokens = Tokens.fromJson((body['tokens'] ?? body) as Map<String, dynamic>);
    });
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      tokenStoreProvider.overrideWithValue(_MemoryTokens(tokens)),
      callsEnabledProvider.overrideWith((ref) async => false),
    ]);
    // Gerçek zamanlı modda arama denetleyicisi de kurulur; onun kapanışı test kabının dışında kalsın
    if (!const bool.fromEnvironment('LIVE_RT')) addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: const Locale('tr'),
        supportedLocales: L10n.supported,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const ChatScreen(groupId: _group),
      ),
    ));
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    if (const bool.fromEnvironment('LIVE_RT')) container.read(realtimeProvider);
    await settle();
    final text = 'canlı test ${DateTime.now().millisecondsSinceEpoch % 100000}';
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('Gönder'));
    await settle();
    expect(find.text(text), findsOneWidget);
    await tester.longPress(find.text(text));
    await tester.pump(const Duration(milliseconds: 400));
    debugPrint('menu has Düzenle: ${find.text('Düzenle').evaluate().isNotEmpty}');
    await tester.tap(find.text('Düzenle'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField), '$text (düzenlendi)');
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byTooltip('Kaydet'));
    await settle();
    expect(find.text('$text (düzenlendi)'), findsOneWidget);
    // Sabitle (yönetici hesabıyla): şerit ve sistem satırı
    if (const bool.fromEnvironment('LIVE_PIN')) {
      await tester.longPress(find.text('$text (düzenlendi)'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Sabitle'));
      await settle();
      expect(find.textContaining('Sabitlenmiş mesaj'), findsOneWidget);
      expect(find.text('Bir mesajı sabitledin'), findsWidgets);
      await tester.tap(find.byTooltip('Sabitlemeyi kaldır'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Sabitlemeyi kaldır').last);
      await settle();
      expect(find.textContaining('Sabitlenmiş mesaj'), findsNothing);
      expect(find.text('Sabitlemeyi kaldırdın'), findsWidgets);
    }
    if (const bool.fromEnvironment('LIVE_RT')) container.read(realtimeProvider).stop();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 25));
  });
}
