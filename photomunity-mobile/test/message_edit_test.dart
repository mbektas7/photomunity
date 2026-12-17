// Mesaj düzenleme: uzun basma menüsü, düzenleme şeridi, iyimser güncelleme, hata, "düzenlendi" etiketi.
// Sahte API (Dio adaptörü) ile gerçek ChatScreen çizilir; cihaz ya da sunucu gerekmez.
//
// Ekran görüntüsü almak için:
//   flutter test test/message_edit_test.dart --dart-define=RENDER_OUT=/tmp/shots
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:photomunity/core/api_client.dart';
import 'package:photomunity/core/l10n.dart';
import 'package:photomunity/core/models.dart';
import 'package:photomunity/core/theme.dart';
import 'package:photomunity/core/token_store.dart';
import 'package:photomunity/screens/messages_screens.dart';
import 'package:photomunity/state/call_controller.dart';
import 'package:photomunity/state/providers.dart';

const _out = String.fromEnvironment('RENDER_OUT');

Map<String, dynamic> _user(String id, String name, String username) => {
  'id': id,
  'username': username,
  'display_name': name,
  'avatar_url': null,
};

final _me = _user('me', 'Mirac B.', 'mirac');
final _other = _user('u2', 'Ayşe Yılmaz', 'ayse');

String _ago(int minutes) => DateTime.now().toUtc().subtract(Duration(minutes: minutes)).toIso8601String();

Map<String, dynamic> _msg(
  String id,
  String sender,
  String? body, {
  required int minutesAgo,
  bool edited = false,
  Map<String, dynamic>? replyTo,
  String? groupId,
}) => {
  'id': id,
  'conversation_id': groupId == null ? 'c1' : null,
  'group_id': groupId,
  'kind': 'text',
  'sender_id': sender,
  if (groupId != null) 'sender': sender == 'me' ? _me : _other,
  'body': body,
  'reply_to': replyTo,
  'reactions': <dynamic>[],
  'created_at': _ago(minutesAgo),
  'edited_at': edited ? _ago(minutesAgo - 1 < 0 ? 0 : minutesAgo - 1) : null,
};

class _Tokens extends TokenStore {
  @override
  Future<Tokens?> read() async => const Tokens('a', 'r');
}

class _FakeAuth extends AuthController {
  @override
  Future<Me?> build() async => Me.fromJson({..._me, 'email': 'm@example.test'});
}

/// Yolu yanıta eşleyen sahte HTTP katmanı; PATCH istekleri kaydedilir.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.messages);
  final List<Map<String, dynamic>> messages;
  final patches = <({String path, Map<String, dynamic> body})>[];

  /// Verilirse PATCH bu hatayla (422) döner.
  ({String code, String message})? patchError;

  ResponseBody _json(Object data, [int status = 200]) => ResponseBody.fromString(
    jsonEncode(data),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final path = o.path;
    if (o.method == 'PATCH') {
      final body = (o.data is String ? jsonDecode(o.data as String) : o.data) as Map<String, dynamic>;
      patches.add((path: path, body: body));
      final err = patchError;
      if (err != null) {
        return _json({
          'error': {'code': err.code, 'message': err.message},
        }, 422);
      }
      final id = path.split('/').last;
      final m = messages.firstWhere((x) => x['id'] == id);
      final text = body['body'] as String;
      return _json({...m, 'body': text.isEmpty ? null : text, 'edited_at': DateTime.now().toUtc().toIso8601String()});
    }
    if (path == '/conversations/c1') {
      return _json({
        'id': 'c1',
        'other': _other,
        'status': 'accepted',
        'last_message_at': _ago(1),
        'other_last_read_at': null,
      });
    }
    if (path == '/groups/g1') {
      return _json({'id': 'g1', 'name': 'Sabah Yürüyüşü', 'last_message_at': _ago(1), 'member_count': 3});
    }
    if (path == '/groups/g1/members') return _json(<dynamic>[]);
    if (path.endsWith('/messages')) return _json({'items': messages, 'next_cursor': null});
    return _json(<String, dynamic>{});
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _loadFont(String family, String path) async {
  final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
  await loader.load();
}

String _flutterRoot() =>
    Platform.environment['FLUTTER_ROOT'] ??
    File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.parent.path;

String _pubPackage(String name) {
  final cfg = jsonDecode(File('.dart_tool/package_config.json').readAsStringSync()) as Map;
  final pkg = (cfg['packages'] as List).cast<Map>().firstWhere((p) => p['name'] == name);
  return Uri.parse(pkg['rootUri'] as String).toFilePath();
}

/// Sahte API yanıtlarının (gerçek zaman uyumsuz işler) ekrana yansımasını bekler.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
  }
}

void main() {
  final key = GlobalKey();

  setUpAll(() async {
    if (_out.isEmpty) return;
    await _loadFont('BricolageGrotesque', 'assets/fonts/BricolageGrotesque-Variable.ttf');
    await _loadFont('packages/lucide_icons_flutter/Lucide', '${_pubPackage('lucide_icons_flutter')}/assets/lucide.ttf');
    await _loadFont('MaterialIcons', '${_flutterRoot()}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  });

  Future<void> shot(WidgetTester tester, String name) async {
    if (_out.isEmpty) return;
    await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(_out).createSync(recursive: true);
      File('$_out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<_FakeAdapter> open(
    WidgetTester tester,
    List<Map<String, dynamic>> messages, {
    String? groupId,
    Locale locale = const Locale('tr'),
  }) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final adapter = _FakeAdapter(messages);
    final container = ProviderContainer(overrides: [
      apiProvider.overrideWith((ref) {
        final api = ApiClient(tokens: _Tokens(), localeCode: () => locale.languageCode);
        api.dio.httpClientAdapter = adapter;
        return api;
      }),
      authProvider.overrideWith(_FakeAuth.new),
      callsEnabledProvider.overrideWith((ref) async => false),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        locale: locale,
        supportedLocales: L10n.supported,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: RepaintBoundary(
          key: key,
          child: groupId != null ? ChatScreen(groupId: groupId) : const ChatScreen(conversationId: 'c1'),
        ),
      ),
    ));
    await settle(tester);
    return adapter;
  }

  testWidgets('düzenle: menü, şerit, iyimser güncelleme, düzenlendi etiketi, alıntı', (tester) async {
    final msgs = [
      _msg('m1', 'u2', 'Yarın sabah Galata’da çekime var mısın?', minutesAgo: 40),
      _msg('m0', 'me', 'Eski mesajım (süresi geçti)', minutesAgo: 30),
      _msg('m2', 'me', 'Olur, saat 7 gibi buluşalım', minutesAgo: 5),
      _msg('m3', 'u2', 'Tamam, kahveler benden', minutesAgo: 4, edited: true, replyTo: {
        'id': 'm2',
        'sender_id': 'me',
        'kind': 'text',
        'preview': 'Olur, saat 7 gibi buluşalım',
      }),
      _msg('m4', 'me', 'Tripodu unutma :)', minutesAgo: 2),
    ];
    final api = await open(tester, msgs);
    expect(find.textContaining('düzenlendi'), findsOneWidget); // karşı tarafın düzenlenmiş mesajı

    // Süresi geçmiş kendi mesajım: Düzenle yok
    await tester.longPress(find.text('Eski mesajım (süresi geçti)'));
    await tester.pumpAndSettle();
    expect(find.text('Düzenle'), findsNothing);
    expect(find.text('Sil'), findsOneWidget);
    Navigator.of(tester.element(find.text('Sil'))).pop();
    await tester.pumpAndSettle();

    // Karşı tarafın mesajı: Düzenle yok
    await tester.longPress(find.text('Tamam, kahveler benden'));
    await tester.pumpAndSettle();
    expect(find.text('Düzenle'), findsNothing);
    Navigator.of(tester.element(find.text('Cevapla'))).pop();
    await tester.pumpAndSettle();

    // Taslak varken düzenlemeye gir; iptal edince taslak geri gelir
    await tester.enterText(find.byType(TextField), 'yarım taslak');
    await tester.longPress(find.text('Olur, saat 7 gibi buluşalım').last);
    await tester.pumpAndSettle();
    expect(find.text('Düzenle'), findsOneWidget);
    await tester.tap(find.text('Düzenle'));
    await tester.pumpAndSettle();
    expect(find.text('Mesajı düzenle'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'Olur, saat 7 gibi buluşalım');
    expect(field.controller!.selection.baseOffset, field.controller!.text.length);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(find.byTooltip('Kaydet'), findsOneWidget);
    expect(find.byIcon(LucideIcons.plus), findsNothing); // ekleme düğmesi gizli
    await shot(tester, 'chat_edit_banner');

    await tester.tap(find.byTooltip('Vazgeç').first);
    await tester.pumpAndSettle();
    expect(find.text('Mesajı düzenle'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'yarım taslak');
    expect(find.byTooltip('Gönder'), findsOneWidget);

    // Tekrar düzenle ve kaydet (ifade → emoji çevirisi de uygulanır)
    await tester.longPress(find.text('Olur, saat 7 gibi buluşalım').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Düzenle'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Olur, saat 6:30 gibi buluşalım :D');
    await tester.tap(find.byTooltip('Kaydet'));
    await settle(tester);

    expect(api.patches, hasLength(1));
    expect(api.patches.single.path, '/conversations/c1/messages/m2');
    expect(api.patches.single.body, {'body': 'Olur, saat 6:30 gibi buluşalım 😄'});
    // Baloncuk ve onu alıntılayan mesajdaki önizleme
    expect(find.text('Olur, saat 6:30 gibi buluşalım 😄'), findsNWidgets(2));
    expect(find.textContaining('düzenlendi'), findsNWidgets(2));
    // Taslak geri geldi, şerit kalktı
    expect(find.text('Mesajı düzenle'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'yarım taslak');
    // Alıntı önizlemesi de yeni metni gösterir
    expect(find.text('Olur, saat 7 gibi buluşalım'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    await shot(tester, 'chat_edited');
  });

  testWidgets('düzenleme hatası: eski metin geri gelir, sunucu mesajı gösterilir', (tester) async {
    final api = await open(tester, [_msg('m2', 'me', 'Merhaba', minutesAgo: 1)]);
    api.patchError = (code: 'message_profanity', message: 'Küfür içeriyor');
    await tester.longPress(find.text('Merhaba'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Düzenle'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'kötü söz');
    await tester.tap(find.byTooltip('Kaydet'));
    await settle(tester);
    expect(api.patches, hasLength(1));
    expect(find.text('Merhaba'), findsNWidgets(2)); // baloncuk + düzenleme şeridindeki asıl metin
    expect(find.textContaining('düzenlendi'), findsNothing);
    // Küfür hatasında düzeltilsin diye düzenleme modu yazılan metinle geri açılır
    expect(find.text('Mesajı düzenle'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'kötü söz');
    expect(find.byType(SnackBar), findsOneWidget);

    // Süre dolduysa: yalnız sunucu mesajı (önce bildirim kapansın, gönder düğmesini örtüyor)
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    api.patchError = (code: 'edit_window_passed', message: 'Düzenleme süresi doldu.');
    await tester.enterText(find.byType(TextField), 'başka');
    await tester.tap(find.byTooltip('Kaydet'));
    await settle(tester);
    expect(find.text('Merhaba'), findsOneWidget);
    expect(find.text('Düzenleme süresi doldu.'), findsOneWidget);
    expect(find.text('Mesajı düzenle'), findsNothing);
  });

  testWidgets('Esc ve geri tuşu düzenlemeyi iptal eder', (tester) async {
    await open(tester, [_msg('m2', 'me', 'Merhaba', minutesAgo: 1)]);
    await tester.longPress(find.text('Merhaba'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Düzenle'));
    await tester.pumpAndSettle();
    expect(find.text('Mesajı düzenle'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Mesajı düzenle'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');

    await tester.longPress(find.text('Merhaba'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Düzenle'));
    await tester.pumpAndSettle();
    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(handled, isTrue);
    expect(find.text('Mesajı düzenle'), findsNothing);
    expect(find.text('Merhaba'), findsOneWidget); // ekran kapanmadı
  });

  testWidgets('grupta düzenlenen mesaj ve İngilizce etiket', (tester) async {
    final api = await open(
      tester,
      [
        _msg('g1m1', 'u2', 'Good morning everyone', minutesAgo: 10, edited: true, groupId: 'g1'),
        _msg('g1m2', 'me', 'Morning! Ready at 7', minutesAgo: 3, edited: true, groupId: 'g1'),
      ],
      groupId: 'g1',
      locale: const Locale('en'),
    );
    expect(find.textContaining('· edited'), findsNWidgets(2));
    await tester.longPress(find.text('Morning! Ready at 7'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit message'), findsOneWidget);
    await shot(tester, 'group_edit_banner_en');
    await tester.enterText(find.byType(TextField), 'Morning! Ready at 8');
    await tester.tap(find.byTooltip('Save'));
    await settle(tester);
    expect(api.patches.single.path, '/groups/g1/messages/g1m2');
    expect(find.text('Morning! Ready at 8'), findsOneWidget);
  });

  test('canEdit: yalnız kendi, gönderilmiş, metinli ve 15 dakikadan yeni mesaj', () {
    ChatMessage m(String sender, String? body, int min, {String kind = 'text'}) => ChatMessage.fromJson({
      ..._msg('x', sender, body, minutesAgo: min),
      'kind': kind,
    });
    expect(m('me', 'hi', 14).canEdit('me'), isTrue);
    expect(m('me', 'hi', 16).canEdit('me'), isFalse);
    expect(m('u2', 'hi', 1).canEdit('me'), isFalse);
    expect(m('me', null, 1).canEdit('me'), isFalse); // silinmiş / metinsiz
    expect(m('me', 'x', 1, kind: 'system').canEdit('me'), isFalse);
    final pending = ChatMessage.pending(id: 'l', senderId: 'me', payload: const {'body': 'hi'}, body: 'hi');
    expect(pending.canEdit('me'), isFalse);
    expect(pending.withSendState('failed').canEdit('me'), isFalse);
  });
}
