// Mesajlaşma: tek liste (sohbetler + gruplar), alıntıya/sabitlenene kaydırma ve vurgu, sabitleme, grupta düzenleme,
// görsel gönderimi (yerel önizleme, yankı eşleştirme, belirsiz gönderimde çift mesaj olmaması).
// Sahte API (Dio adaptörü) ile gerçek ekranlar çizilir; cihaz ya da sunucu gerekmez.
//
// Ekran görüntüleri için: flutter test test/chat_features_test.dart --dart-define=RENDER_OUT=/tmp/shots
import 'dart:async';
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
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:photomunity/core/api_client.dart';
import 'package:photomunity/core/l10n.dart';
import 'package:photomunity/core/models.dart';
import 'package:photomunity/core/theme.dart';
import 'package:photomunity/core/token_store.dart';
import 'package:photomunity/screens/messages_screens.dart';
import 'package:photomunity/state/call_controller.dart';
import 'package:photomunity/state/providers.dart';
import 'package:photomunity/widgets/chat_extras.dart';
import 'package:photomunity/widgets/common.dart';

const _out = String.fromEnvironment('RENDER_OUT');

Map<String, dynamic> _user(String id, String name, String username) => {
  'id': id,
  'username': username,
  'display_name': name,
  'avatar_url': null,
};

final _me = _user('me', 'Mirac B.', 'mirac');
final _ayse = _user('u2', 'Ayşe Yılmaz', 'ayse');
final _kerem = _user('u3', 'Kerem Aydın', 'kerem');

final _base = DateTime.now().toUtc();
String _at(int minutesAgo) => _base.subtract(Duration(minutes: minutesAgo)).toIso8601String();

Map<String, dynamic> _msg(
  String id,
  Map<String, dynamic> sender,
  String? body, {
  required int minutesAgo,
  String? groupId,
  Map<String, dynamic>? replyTo,
  Map<String, dynamic>? system,
  Map<String, dynamic>? image,
}) => {
  'id': id,
  'conversation_id': groupId == null ? 'c1' : null,
  'group_id': groupId,
  'kind': system != null ? 'system' : (image != null ? 'image' : 'text'),
  'sender_id': sender['id'],
  if (groupId != null) 'sender': sender,
  'system': system,
  'body': body,
  'image': image,
  'reply_to': replyTo,
  'reactions': <dynamic>[],
  'created_at': _at(minutesAgo),
  'edited_at': null,
};

class _Tokens extends TokenStore {
  @override
  Future<Tokens?> read() async => const Tokens('a', 'r');
}

class _FakeAuth extends AuthController {
  @override
  Future<Me?> build() async => Me.fromJson({..._me, 'email': 'm@example.test'});
}

typedef _Req = ({String method, String path, Map<String, dynamic> query, Object? body});
typedef _Res = ({int status, Object? data});

/// Yolu yanıta eşleyen sahte HTTP katmanı. [handle] null dönerse boş nesne. Tüm istekler kaydedilir.
class _Fake implements HttpClientAdapter {
  _Fake(this.handle);
  final FutureOr<_Res?> Function(_Req r) handle;
  final log = <_Req>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    Object? body = o.data;
    if (body is String && body.isNotEmpty) body = jsonDecode(body);
    if (requestStream != null) await requestStream.drain<void>();
    final r = (method: o.method, path: o.path, query: o.queryParameters, body: body);
    log.add(r);
    final res = await handle(r) ?? (status: 200, data: <String, dynamic>{});
    if (res.status == -1) {
      throw DioException.receiveTimeout(timeout: const Duration(seconds: 1), requestOptions: o);
    }
    return ResponseBody.fromString(
      jsonEncode(res.data),
      res.status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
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

Future<void> settle(WidgetTester tester, [int rounds = 4]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
  }
}

/// Sonsuz animasyon (yükleme halkası) varken pumpAndSettle bitmez: belirli sayıda kare çizilir.
Future<void> spin(WidgetTester tester, [int rounds = 10]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Küçük, geçerli bir PNG (test görseli).
Future<Uint8List> _png(int w, int h, {Color color = const Color(0xFF3366CC)}) async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = color);
  final img = await rec.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  final shotKey = GlobalKey();

  setUpAll(() async {
    if (_out.isEmpty) return;
    await _loadFont('BricolageGrotesque', 'assets/fonts/BricolageGrotesque-Variable.ttf');
    await _loadFont('packages/lucide_icons_flutter/Lucide', '${_pubPackage('lucide_icons_flutter')}/assets/lucide.ttf');
    await _loadFont('MaterialIcons', '${_flutterRoot()}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  });

  Future<void> shot(WidgetTester tester, String name) async {
    if (_out.isEmpty) return;
    await tester.runAsync(() async {
      final boundary = shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(_out).createSync(recursive: true);
      File('$_out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<ProviderContainer> pump(
    WidgetTester tester,
    _Fake api, {
    Widget? home,
    String? initialRoute,
    _Fake? storage,
    Locale locale = const Locale('tr'),
  }) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    debugNetImage = (url, fit) => const ColoredBox(color: Color(0xFFB8C4D6));
    addTearDown(() => debugNetImage = null);
    final container = ProviderContainer(overrides: [
      apiProvider.overrideWith((ref) {
        final client = ApiClient(tokens: _Tokens(), localeCode: () => locale.languageCode);
        client.dio.httpClientAdapter = api;
        if (storage != null) client.storage.httpClientAdapter = storage;
        return client;
      }),
      authProvider.overrideWith(_FakeAuth.new),
      callsEnabledProvider.overrideWith((ref) async => false),
    ]);
    addTearDown(container.dispose);
    final app = initialRoute == null
        ? MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(Brightness.light),
            locale: locale,
            supportedLocales: L10n.supported,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            builder: (_, child) => RepaintBoundary(key: shotKey, child: child),
            home: home,
          )
        : MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(Brightness.light),
            locale: locale,
            supportedLocales: L10n.supported,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            builder: (_, child) => RepaintBoundary(key: shotKey, child: child),
            routerConfig: GoRouter(
              initialLocation: initialRoute,
              routes: [
                GoRoute(
                  path: '/messages',
                  builder: (_, s) => ConversationsScreen(tab: s.uri.queryParameters['tab']),
                ),
                GoRoute(path: '/messages/groups/:gid', builder: (_, s) => ChatScreen(groupId: s.pathParameters['gid'])),
                GoRoute(path: '/messages/:id', builder: (_, s) => ChatScreen(conversationId: s.pathParameters['id'])),
              ],
            ),
          );
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: app));
    await settle(tester);
    return container;
  }

  Map<String, dynamic> conv({Map<String, dynamic>? pinned, String status = 'accepted', Map<String, dynamic>? last, int unread = 0, int minutesAgo = 1, String id = 'c1', Map<String, dynamic>? other}) => {
    'id': id,
    'other': other ?? _ayse,
    'status': status,
    'is_request_to_me': status == 'request',
    'last_message': last,
    'unread': unread,
    'last_message_at': _at(minutesAgo),
    'other_last_read_at': null,
    'pinned': pinned,
  };

  Map<String, dynamic> group({String id = 'g1', String name = 'Kapadokya 2026', String role = 'member', Map<String, dynamic>? pinned, Map<String, dynamic>? last, int unread = 0, int minutesAgo = 1, bool muted = false, int members = 4}) => {
    'id': id,
    'name': name,
    'photo': null,
    'last_message_at': _at(minutesAgo),
    'my_role': role,
    'my_status': 'active',
    'muted': muted,
    'member_count': members,
    'members_preview': [_ayse, _kerem],
    'last_message': last,
    'unread': unread,
    'pinned': pinned,
  };

  // ------------------------------------------------------------------ tek liste

  testWidgets('tek liste: sohbetler ve gruplar son etkinliğe göre, istekler satırı, sekme yok', (tester) async {
    final api = _Fake((r) {
      if (r.path == '/conversations' && r.query['folder'] == 'inbox') {
        return (status: 200, data: [
          conv(last: _msg('a1', _ayse, 'Yarın sabah Galata’da?', minutesAgo: 5), unread: 2, minutesAgo: 5),
          conv(id: 'c2', other: _kerem, last: _msg('k1', _me, 'Fotoğrafları yolladım', minutesAgo: 300), minutesAgo: 300),
        ]);
      }
      if (r.path == '/conversations' && r.query['folder'] == 'requests') {
        return (status: 200, data: [conv(id: 'c9', status: 'request', other: _user('u9', 'Lena Berg', 'lena'), last: _msg('l1', _user('u9', 'Lena Berg', 'lena'), 'Merhaba!', minutesAgo: 30))]);
      }
      if (r.path == '/groups') {
        return (status: 200, data: [
          group(
            last: _msg('gs', _ayse, null, minutesAgo: 1, groupId: 'g1', system: {'code': 'pinned', 'actor': _ayse, 'message_id': 'x'}),
            unread: 1,
            minutesAgo: 1,
          ),
          group(id: 'g2', name: 'Gece çekimi ekibi', muted: true, members: 2, last: _msg('g2m', _kerem, 'Samanyolu 23:00’te', minutesAgo: 60, groupId: 'g2'), minutesAgo: 60),
        ]);
      }
      if (r.path == '/groups/invites') return (status: 200, data: [group(id: 'g5', name: 'Trabzon yürüyüş')]);
      return (status: 200, data: <String, dynamic>{});
    });
    await pump(tester, api, initialRoute: '/messages?tab=groups'); // eski bağlantı: listeyi açar
    expect(find.byType(TabBar), findsNothing);
    expect(find.text('İstekler'), findsOneWidget);
    expect(find.text('1 mesaj isteği · 1 grup daveti'), findsOneWidget);
    // Sıra: Kapadokya (1 dk) → Ayşe (5 dk) → Gece (60 dk) → Kerem (300 dk)
    final order = ['Kapadokya 2026', 'Ayşe Yılmaz', 'Gece çekimi ekibi', 'Kerem Aydın']
        .map((n) => tester.getTopLeft(find.text(n)).dy)
        .toList();
    expect(order, [...order]..sort());
    expect(find.text('Ayşe bir mesajı sabitledi'.replaceFirst('Ayşe', 'Ayşe Yılmaz')), findsOneWidget);
    expect(find.text('Sen: Fotoğrafları yolladım'), findsOneWidget);
    expect(find.byTooltip('Yeni mesaj'), findsOneWidget);
    expect(find.byTooltip('Yeni grup'), findsOneWidget);
    await shot(tester, 'messages_unified_list');

    await tester.tap(find.text('İstekler'));
    await settle(tester);
    expect(find.text('Grup davetleri'), findsOneWidget);
    expect(find.text('Mesaj istekleri'), findsOneWidget);
    expect(find.text('Trabzon yürüyüş'), findsOneWidget);
    expect(find.text('Lena Berg'), findsOneWidget);
    await shot(tester, 'messages_requests');
  });

  // ------------------------------------------------------------------ alıntıya kaydırma

  /// 130 mesajlık birebir sohbet; sayfalar 40'ar mesaj (before imleciyle). Son mesaj ilk mesajı alıntılar.
  _Fake pagedChat({Map<String, dynamic>? pinned, List<Map<String, dynamic>> extra = const [], String status = 'accepted'}) {
    final all = <Map<String, dynamic>>[
      for (var i = 0; i < 130; i++)
        _msg('m$i', i.isEven ? _ayse : _me, i == 0 ? 'İlk mesaj: Kapadokya planı' : 'Mesaj $i${i % 7 == 0 ? '\nikinci satır\nüçüncü satır' : ''}', minutesAgo: 600 - i * 4),
      ...extra,
      _msg('mq', _me, 'Bunu hatırlıyor musun?', minutesAgo: 1, replyTo: {'id': 'm0', 'sender_id': 'u2', 'kind': 'text', 'preview': 'İlk mesaj: Kapadokya planı'}),
      _msg('mz', _me, 'Silinen alıntı', minutesAgo: 0, replyTo: {'id': 'gone', 'sender_id': 'u2', 'kind': 'deleted'}),
    ];
    return _Fake((r) {
      if (r.path == '/conversations/c1') return (status: 200, data: conv(pinned: pinned, status: status));
      if (r.path == '/conversations/c1/messages' && r.method == 'GET') {
        final before = r.query['before'] as String?;
        final older = before == null ? all : all.where((m) => (m['created_at'] as String).compareTo(before) < 0).toList();
        final page = older.length > 40 ? older.sublist(older.length - 40) : older;
        return (status: 200, data: {'items': page, 'next_cursor': older.length > 40 ? page.first['created_at'] : null});
      }
      return null;
    });
  }

  testWidgets('alıntıya dokununca eski sayfalar yüklenir, mesaja kaydırılır ve vurgulanır', (tester) async {
    final api = pagedChat();
    final container = await pump(tester, api, home: const ChatScreen(conversationId: 'c1'));
    expect(find.text('İlk mesaj: Kapadokya planı'), findsOneWidget); // yalnız alıntıda
    await tester.tap(find.text('İlk mesaj: Kapadokya planı'));
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    final state = container.read(messagesProvider('c1'));
    expect(state.items.first.id, 'm0'); // tüm sayfalar yüklendi
    expect(api.log.where((r) => r.path == '/conversations/c1/messages').length, greaterThanOrEqualTo(4));
    // Asıl mesaj (alıntı kutusundaki değil) kuruldu ve görünür alanda
    final bubble = find.byWidgetPredicate((w) => w is Text && w.data == 'İlk mesaj: Kapadokya planı').evaluate().where(
      (e) => e.findAncestorWidgetOfExactType<QuoteBlock>() == null,
    );
    expect(bubble, hasLength(1));
    final target = tester.getCenter(find.byElementPredicate((e) => e == bubble.first));
    expect(target.dy, inInclusiveRange(80, 780)); // görünür alanda
    await shot(tester, 'chat_jump_highlight');
    // Vurgu ~1,2 sn sonra söner
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
  });

  testWidgets('silinmiş alıntı ve bulunamayan mesaj: "Mesaj artık mevcut değil"', (tester) async {
    await pump(tester, pagedChat(), home: const ChatScreen(conversationId: 'c1'));
    await tester.tap(find.text('Bu mesaj silindi'));
    await tester.pump();
    expect(find.text('Mesaj artık mevcut değil'), findsOneWidget);
  });

  // ------------------------------------------------------------------ sabitleme

  testWidgets('sabit şerit: dokununca mesaja gider; X onayla kaldırır; menüden sabitle', (tester) async {
    final pinnedMsg = _msg('m3', _me, 'Mesaj 3', minutesAgo: 600 - 12);
    Map<String, dynamic>? pinned = {'message': pinnedMsg, 'pinned_by': _ayse, 'pinned_at': _at(10)};
    final paged = pagedChat(
      pinned: pinned,
      extra: [_msg('sys1', _ayse, null, minutesAgo: 9, system: {'code': 'pinned', 'actor': _ayse, 'message_id': 'm3'})],
    );
    final api = _Fake((r) {
      if (r.path == '/conversations/c1/pin' && r.method == 'DELETE') {
        pinned = null;
        return (status: 200, data: conv(pinned: null));
      }
      if (r.path == '/conversations/c1/pin' && r.method == 'PUT') {
        pinned = {'message': _msg('mq', _me, 'Bunu hatırlıyor musun?', minutesAgo: 1), 'pinned_by': _me, 'pinned_at': _at(0)};
        return (status: 200, data: conv(pinned: pinned));
      }
      if (r.path == '/conversations/c1') return (status: 200, data: conv(pinned: pinned));
      return paged.handle(r);
    });
    final container = await pump(tester, api, home: const ChatScreen(conversationId: 'c1'));
    expect(find.text('Sabitlenmiş mesaj · Sen'), findsOneWidget);
    expect(find.text('Ayşe Yılmaz bir mesajı sabitledi'), findsOneWidget);
    await shot(tester, 'chat_pinned_bar');

    // Şeride dokun → m3'e (üçüncü sayfada) kaydırılır
    await tester.tap(find.text('Sabitlenmiş mesaj · Sen'));
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(container.read(messagesProvider('c1')).items.any((m) => m.id == 'm3'), isTrue);
    final rows = find.text('Mesaj 3');
    expect(rows, findsNWidgets(2)); // şerit + baloncuk
    expect(tester.getCenter(rows.last).dy, inInclusiveRange(120, 780));
    await shot(tester, 'chat_pinned_jump_highlight');
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();

    // X → onay → DELETE
    await tester.tap(find.byTooltip('Sabitlemeyi kaldır'));
    await tester.pumpAndSettle();
    expect(find.text('Sabitleme kaldırılsın mı?'), findsOneWidget);
    await tester.tap(find.text('Sabitlemeyi kaldır').last);
    await settle(tester);
    expect(api.log.where((r) => r.method == 'DELETE' && r.path == '/conversations/c1/pin'), hasLength(1));
    expect(find.textContaining('Sabitlenmiş mesaj'), findsNothing);

    // Gerçek zamanlı: karşı taraf sabitledi (olay şeridi hemen günceller)
    container.read(pinnedProvider('c1').notifier).set(PinnedMessage.fromJson({'message': pinnedMsg, 'pinned_by': _ayse, 'pinned_at': _at(0)}));
    await tester.pumpAndSettle();
    expect(find.text('Sabitlenmiş mesaj · Sen'), findsOneWidget);
    // Sabitlenen mesaj düzenlenince şerit de değişir; silinince kalkar
    container.read(messagesProvider('c1').notifier).replaceMessage(ChatMessage.fromJson({...pinnedMsg, 'body': 'Mesaj 3 (düzenlendi)'}));
    await tester.pumpAndSettle();
    expect(find.text('Mesaj 3 (düzenlendi)'), findsWidgets);
    container.read(messagesProvider('c1').notifier).removeIds(['m3']);
    await tester.pumpAndSettle();
    expect(find.textContaining('Sabitlenmiş mesaj'), findsNothing);
  });

  testWidgets('menü: kabul edilmiş birebir sohbette Sabitle → PUT; istekte Sabitle yok', (tester) async {
    final paged = pagedChat();
    Map<String, dynamic>? pinned;
    final api = _Fake((r) {
      if (r.path == '/conversations/c1/pin' && r.method == 'PUT') {
        pinned = {'message': _msg('mq', _me, 'Bunu hatırlıyor musun?', minutesAgo: 1), 'pinned_by': _me, 'pinned_at': _at(0)};
        return (status: 200, data: conv(pinned: pinned));
      }
      if (r.path == '/conversations/c1') return (status: 200, data: conv(pinned: pinned));
      return paged.handle(r);
    });
    await pump(tester, api, home: const ChatScreen(conversationId: 'c1'));
    await tester.longPress(find.text('Bunu hatırlıyor musun?'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sabitle'));
    await settle(tester);
    final put = api.log.where((r) => r.method == 'PUT' && r.path == '/conversations/c1/pin').single;
    expect(put.body, {'message_id': 'mq'});
    expect(find.text('Sabitlenmiş mesaj · Sen'), findsOneWidget);
    // Menüde artık "Sabitlemeyi kaldır"
    await tester.longPress(find.text('Bunu hatırlıyor musun?').last);
    await tester.pumpAndSettle();
    expect(find.text('Sabitlemeyi kaldır'), findsOneWidget);
  });

  testWidgets('grupta yalnız yönetici sabitleyebilir', (tester) async {
    for (final role in ['member', 'admin']) {
      final msgs = [_msg('g1m1', _ayse, 'Herkes 6’da otelde', minutesAgo: 5, groupId: 'g1')];
      final api = _Fake((r) {
        if (r.path == '/groups/g1') return (status: 200, data: group(role: role));
        if (r.path == '/groups/g1/members') return (status: 200, data: <dynamic>[]);
        if (r.path == '/groups/g1/messages') return (status: 200, data: {'items': msgs, 'next_cursor': null});
        return null;
      });
      await pump(tester, api, home: const ChatScreen(key: ValueKey('g'), groupId: 'g1'));
      await tester.longPress(find.text('Herkes 6’da otelde'));
      await tester.pumpAndSettle();
      expect(find.text('Sabitle'), role == 'admin' ? findsOneWidget : findsNothing);
      Navigator.of(tester.element(find.text('Cevapla'))).pop();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    }
  });

  // ------------------------------------------------------------------ grupta düzenleme (uçtan uca)

  testWidgets('grup: gönder (yankı yanıttan önce), uzun bas → Düzenle → Kaydet, gerçek zamanlı düzenleme', (tester) async {
    final msgs = [
      _msg('g1m1', _ayse, 'Günaydın, plan ne?', minutesAgo: 6, groupId: 'g1'),
    ];
    final postGate = Completer<void>();
    late ProviderContainer container;
    var n = 0;
    final api = _Fake((r) async {
      if (r.path == '/groups/g1') return (status: 200, data: group());
      if (r.path == '/groups/g1/members') return (status: 200, data: <dynamic>[]);
      if (r.path == '/groups/g1/messages' && r.method == 'GET') return (status: 200, data: {'items': msgs, 'next_cursor': null});
      if (r.path == '/groups/g1/messages' && r.method == 'POST') {
        final body = (r.body as Map)['body'] as String;
        final m = _msg('srv${n++}', _me, body, minutesAgo: 0, groupId: 'g1');
        // WebSocket yankısı HTTP yanıtından önce düşer
        container.read(messagesProvider('g:g1').notifier).receive(ChatMessage.fromJson(m));
        await postGate.future;
        return (status: 201, data: m);
      }
      if (r.method == 'PATCH' && r.path.startsWith('/groups/g1/messages/')) {
        final id = r.path.split('/').last;
        return (status: 200, data: {
          ..._msg(id, _me, (r.body as Map)['body'] as String, minutesAgo: 0, groupId: 'g1'),
          'edited_at': _at(0),
        });
      }
      return null;
    });
    container = await pump(tester, api, home: const ChatScreen(groupId: 'g1'));
    await tester.enterText(find.byType(TextField), 'Saat 7’de lobide');
    await tester.pump();
    await tester.tap(find.byTooltip('Gönder'));
    await settle(tester, 2);
    // Yankı yerel kopyanın yerine geçti: tek baloncuk, gönderildi durumunda (yanıt hâlâ yolda)
    expect(find.text('Saat 7’de lobide'), findsOneWidget);
    expect(find.text('Gönderiliyor…'), findsNothing);
    postGate.complete();
    await settle(tester);
    expect(find.text('Saat 7’de lobide'), findsOneWidget);
    expect(container.read(messagesProvider('g:g1')).items.where((m) => m.isLocal), isEmpty);

    await tester.longPress(find.text('Saat 7’de lobide'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Düzenle'));
    await tester.pumpAndSettle();
    expect(find.text('Mesajı düzenle'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Saat 7:30’da lobide');
    await tester.pump();
    await tester.tap(find.byTooltip('Kaydet'));
    await settle(tester);
    final patch = api.log.where((r) => r.method == 'PATCH').single;
    expect(patch.path, '/groups/g1/messages/srv0');
    expect(patch.body, {'body': 'Saat 7:30’da lobide'});
    expect(find.text('Saat 7:30’da lobide'), findsOneWidget);
    expect(find.textContaining('düzenlendi'), findsOneWidget);

    // Başkasının düzenlemesi gerçek zamanlı gelir (group_message_edited)
    container.read(messagesProvider('g:g1').notifier).replaceMessage(ChatMessage.fromJson({
      ..._msg('g1m1', _ayse, 'Günaydın, plan değişti mi?', minutesAgo: 6, groupId: 'g1'),
      'edited_at': _at(0),
    }));
    await tester.pumpAndSettle();
    expect(find.text('Günaydın, plan değişti mi?'), findsOneWidget);

    // Sohbet açıkken gelen mesaj (group_message) listeye eklenir ve sonra düzenlenince yerinde değişir.
    // Hata: receive() eşleşen yerel kopya yokken RangeError fırlatıyordu; canlı gelen mesajlar listeye hiç
    // girmediği için onların düzenlemesi de görünmüyordu.
    final ctrl = container.read(messagesProvider('g:g1').notifier);
    ctrl.receive(ChatMessage.fromJson(_msg('g1m9', _kerem, 'Ben 10 dk geç kalırım', minutesAgo: 0, groupId: 'g1')));
    await tester.pumpAndSettle();
    expect(find.text('Ben 10 dk geç kalırım'), findsOneWidget);
    ctrl.replaceMessage(ChatMessage.fromJson({
      ..._msg('g1m9', _kerem, 'Ben 5 dk geç kalırım', minutesAgo: 0, groupId: 'g1'),
      'edited_at': _at(0),
    }));
    await tester.pumpAndSettle();
    expect(find.text('Ben 5 dk geç kalırım'), findsOneWidget);
    expect(find.text('Ben 10 dk geç kalırım'), findsNothing);
  });

  // ------------------------------------------------------------------ görsel gönderimi

  testWidgets('görsel: yerel önizleme hemen, yükleme → mesaj; yankı önce gelse de tek baloncuk', (tester) async {
    final gate = Completer<void>();
    late ProviderContainer container;
    final api = _Fake((r) async {
      if (r.path == '/conversations/c1') return (status: 200, data: conv());
      if (r.path == '/conversations/c1/messages' && r.method == 'GET') {
        return (status: 200, data: {'items': [_msg('a', _ayse, 'Fotoğrafı at', minutesAgo: 2)], 'next_cursor': null});
      }
      if (r.path == '/me/images/upload-url') {
        return (status: 201, data: {'upload_url': 'http://storage.test/up', 'fields': {'key': 'uploads/me/k1.png', 'Content-Type': 'image/png'}});
      }
      if (r.path == '/conversations/c1/messages' && r.method == 'POST') {
        final m = _msg('img1', _me, null, minutesAgo: 0, image: {'url': 'http://cdn.test/a.webp', 'width': 800, 'height': 600});
        container.read(messagesProvider('c1').notifier).receive(ChatMessage.fromJson(m)); // yankı önce
        await gate.future;
        return (status: 201, data: m);
      }
      return null;
    });
    final storage = _Fake((r) => (status: 204, data: null));
    container = await pump(tester, api, home: const ChatScreen(conversationId: 'c1'), storage: storage);
    final state = tester.state(find.byType(ChatScreen));
    final bytes = await tester.runAsync(() => _png(800, 600));
    // Klavyeden eklenen/yapıştırılan görselle aynı yol
    final send = (state as dynamic).debugSendImageBytes as Future<void> Function(Uint8List);
    unawaited(send(bytes!));
    await spin(tester, 15);
    final items = container.read(messagesProvider('c1')).items;
    expect(items.where((m) => m.image != null || m.localImage != null), hasLength(1)); // çift baloncuk yok
    expect(items.last.id, 'img1');
    expect(ChatImageCache.of('img1'), isNotNull); // ağ görseli inene dek yerel kare
    final post = api.log.where((r) => r.method == 'POST' && r.path == '/conversations/c1/messages').single;
    expect(post.body, {'image_key': 'uploads/me/k1.png'});
    expect(api.log.where((r) => r.path == '/me/images/upload-url').single.body, containsPair('content_type', 'image/png'));
    expect(storage.log, hasLength(1));
    gate.complete();
    await spin(tester);
    expect(container.read(messagesProvider('c1')).items.where((m) => m.image != null), hasLength(1));
    await shot(tester, 'chat_image_sent');
  });

  testWidgets('görsel: yanıt gelmedi (zaman aşımı) → tekrar dene önce sunucuya bakar, çift göndermez', (tester) async {
    var posts = 0;
    var serverHas = false;
    final api = _Fake((r) {
      if (r.path == '/conversations/c1') return (status: 200, data: conv());
      if (r.path == '/conversations/c1/messages' && r.method == 'GET') {
        return (status: 200, data: {
          'items': [
            _msg('a', _ayse, 'Fotoğrafı at', minutesAgo: 2),
            if (serverHas) _msg('img1', _me, null, minutesAgo: 0, image: {'url': 'http://cdn.test/a.webp', 'width': 800, 'height': 600}),
          ],
          'next_cursor': null,
        });
      }
      if (r.path == '/me/images/upload-url') {
        return (status: 201, data: {'upload_url': 'http://storage.test/up', 'fields': {'key': 'uploads/me/k1.png'}});
      }
      if (r.path == '/conversations/c1/messages' && r.method == 'POST') {
        posts++;
        serverHas = true; // sunucu mesajı kaydetti ama yanıt yolda kayboldu
        return (status: -1, data: null);
      }
      return null;
    });
    final container = await pump(tester, api, home: const ChatScreen(conversationId: 'c1'), storage: _Fake((r) => (status: 204, data: null)));
    final state = tester.state(find.byType(ChatScreen)) as dynamic;
    final bytes = await tester.runAsync(() => _png(640, 480));
    unawaited((state.debugSendImageBytes as Future<void> Function(Uint8List))(bytes!));
    await spin(tester, 15);
    var items = container.read(messagesProvider('c1')).items;
    expect(items.last.sendState, 'failed');
    await shot(tester, 'chat_image_failed');
    await tester.tap(find.byIcon(LucideIcons.rotateCw));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tekrar dene'));
    await spin(tester, 15);
    items = container.read(messagesProvider('c1')).items;
    expect(posts, 1); // yeniden gönderilmedi
    expect(items.where((m) => m.isLocal), isEmpty);
    expect(items.last.id, 'img1');
  });

  // ------------------------------------------------------------------ birim

  test('isEchoedBy: yankı eşleştirme', () {
    ChatMessage srv(Map<String, dynamic> j) => ChatMessage.fromJson(j);
    final text = ChatMessage.pending(id: 'l1', senderId: 'me', payload: const {'body': 'selam'}, body: 'selam');
    expect(text.isEchoedBy(srv(_msg('s1', _me, 'selam', minutesAgo: 0))), isTrue);
    expect(text.isEchoedBy(srv(_msg('s1', _ayse, 'selam', minutesAgo: 0))), isFalse); // başkası
    expect(text.isEchoedBy(srv(_msg('s1', _me, 'selam!', minutesAgo: 0))), isFalse);
    expect(text.withSendState('failed').isEchoedBy(srv(_msg('s1', _me, 'selam', minutesAgo: 0))), isFalse);
    final reply = ChatMessage.pending(id: 'l2', senderId: 'me', payload: const {'body': 'ok', 'reply_to_id': 'm9'}, body: 'ok');
    expect(reply.isEchoedBy(srv(_msg('s2', _me, 'ok', minutesAgo: 0))), isFalse); // alıntı farklı
    expect(
      reply.isEchoedBy(srv(_msg('s2', _me, 'ok', minutesAgo: 0, replyTo: {'id': 'm9', 'sender_id': 'u2', 'kind': 'text'}))),
      isTrue,
    );
    final local = LocalImage(bytes: Uint8List(1), width: 4, height: 3);
    final uploading = ChatMessage.pending(id: 'l3', senderId: 'me', payload: const {}, localImage: local);
    final image = srv(_msg('s3', _me, null, minutesAgo: 0, image: {'url': 'u', 'width': 4, 'height': 3}));
    expect(uploading.isEchoedBy(image), isFalse); // henüz istek gitmedi (başka cihazdan gelen görsel olabilir)
    expect(uploading.withPayload({'image_key': 'k'}).isEchoedBy(image), isTrue);
    expect(text.isEchoedBy(image), isFalse);
    expect(uploading.removed, isFalse);
    expect(uploading.kind, 'image');
  });

  testWidgets('prepareChatImage: küçük görsel büyütülür, GIF PNG olur, normal görsel olduğu gibi kalır', (tester) async {
    await tester.runAsync(() async {
      final small = await prepareChatImage(await _png(120, 80), flatten: true);
      expect(small!.mime, 'image/png');
      expect((small.width, small.height), (400, 267));
      final ok = await _png(1200, 900);
      final same = await prepareChatImage(ok);
      expect(identical(same!.bytes, ok), isTrue);
      expect((same.width, same.height), (1200, 900));
      // 1x1 GIF (sunucu GIF kabul etmez) → PNG
      final gif = Uint8List.fromList(base64Decode('R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw=='));
      final conv = await prepareChatImage(gif);
      expect(conv!.mime, 'image/png');
      expect(imageMimeOf(conv.bytes), 'image/png');
      expect(await prepareChatImage(Uint8List.fromList(List.filled(64, 7))), isNull);
    });
  });
}

