// Akıllı fotoğraf araması, otomatik etiketler (fotoğraf detayı) ve haftalık özet ayarı.
// Sahte API (Dio adaptörü) ile gerçek ekranlar çizilir; cihaz ya da sunucu gerekmez.
//
// Ekran görüntüleri için: flutter test test/ai_search_test.dart --dart-define=RENDER_OUT=/tmp/shots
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
import 'package:photomunity/screens/photo_screen.dart';
import 'package:photomunity/screens/search_screen.dart';
import 'package:photomunity/state/call_controller.dart';
import 'package:photomunity/state/providers.dart';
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

Map<String, dynamic> _card(String id, int w, int h, {Map<String, dynamic>? user}) => {
  'id': id,
  'user': user ?? _ayse,
  'title': 'Kare $id',
  'images': {
    'thumb': {'url': 'http://img.test/$id/t.jpg', 'width': w ~/ 4, 'height': h ~/ 4},
    'feed': {'url': 'http://img.test/$id/f.jpg', 'width': w, 'height': h},
    'full': {'url': 'http://img.test/$id/full.jpg', 'width': w, 'height': h},
  },
  'like_count': 3,
  'liked_by_me': false,
  'published_at': DateTime.now().toUtc().toIso8601String(),
};

Map<String, dynamic> _detail(String id, {Map<String, dynamic>? user, List<String> aiTags = const []}) => {
  ..._card(id, 1600, 1067, user: user),
  'title': 'Sisli sabah, Uzungöl',
  'description': null,
  'tags': ['karadeniz'],
  'ai_tags': aiTags,
  'status': 'published',
  'comment_policy': 'everyone',
  'can_comment': true,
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

class _Fake implements HttpClientAdapter {
  _Fake(this.handle);
  final FutureOr<_Res?> Function(_Req r) handle;
  final log = <_Req>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    Object? body = o.data;
    if (body is String && body.isNotEmpty) body = jsonDecode(body);
    // Yol içine gömülü sorgu (?tag=…) da ayrıştırılır
    final uri = o.uri;
    final r = (method: o.method, path: uri.path.replaceFirst(RegExp(r'^.*?(?=/(photos|search|users|me)\b)'), ''), query: {...uri.queryParameters, ...o.queryParameters}, body: body);
    log.add(r);
    final res = await handle(r) ?? (status: 200, data: <String, dynamic>{});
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

  // Riverpod hata sonrası yeniden deneme zamanlayıcıları test sonunda beklemesin
  late ProviderContainer current;
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    current.dispose();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<GoRouter> pump(WidgetTester tester, _Fake api, String initialRoute, {Locale locale = const Locale('tr')}) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    // Her kare farklı tonda: ızgaranın kırpmadan dizildiği görülsün
    debugNetImage = (url, fit) => SizedBox.expand(child: ColoredBox(color: Color(0xFF8FA3BF - (url.hashCode % 0x30) * 0x010101)));
    addTearDown(() => debugNetImage = null);
    final container = ProviderContainer(overrides: [
      apiProvider.overrideWith((ref) {
        final client = ApiClient(tokens: _Tokens(), localeCode: () => locale.languageCode);
        client.dio.httpClientAdapter = api;
        return client;
      }),
      authProvider.overrideWith(_FakeAuth.new),
      callsEnabledProvider.overrideWith((ref) async => false),
    ]);
    current = container;
    final router = GoRouter(
      initialLocation: initialRoute,
      routes: [
        GoRoute(path: '/p/:id', builder: (_, s) => PhotoScreen(id: s.pathParameters['id']!)),
        GoRoute(
          path: '/search',
          builder: (_, s) => UserSearchScreen(
            key: ValueKey(s.uri.toString()),
            initialQuery: s.uri.queryParameters['q'] ?? '',
          ),
        ),
        GoRoute(path: '/u/:username', builder: (_, s) => const Scaffold()),
      ],
    );
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        locale: locale,
        supportedLocales: L10n.supported,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, child) => RepaintBoundary(key: shotKey, child: child),
        routerConfig: router,
      ),
    ));
    await settle(tester);
    return router;
  }

  final sizes = [(1600, 1067), (1067, 1600), (1600, 900), (1200, 1200), (1600, 1067), (900, 1600), (1600, 1000), (1600, 700), (1067, 1600)];

  _Res? searchApi(_Req r) {
    if (r.path == '/users/search') return (status: 200, data: [_ayse]);
    if (r.path == '/search/photos') {
      final page2 = r.query['cursor'] == 'c2';
      return (
        status: 200,
        data: {
          'items': [
            for (final (i, (w, h)) in sizes.indexed)
              if (!page2 || i < 3) _card('${page2 ? 'b' : 'a'}$i', w, h),
          ],
          'next_cursor': page2 ? null : 'c2',
        },
      );
    }
    return null;
  }

  testWidgets('/search?q= sorguyu doldurur ve fotoğrafları kırpmadan dizer', (tester) async {
    final api = _Fake(searchApi);
    await pump(tester, api, '/search?q=sis');

    final req = api.log.firstWhere((r) => r.path == '/search/photos');
    expect(req.query['q'], 'sis');
    expect(find.text('Fotoğraflar'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'sis'), findsOneWidget);
    final photos = find.byType(NetPhoto);
    expect(photos, findsWidgets);
    // Hiçbir kare kırpılmaz: kutunun oranı görselin oranıyla aynı
    for (final e in photos.evaluate().take(6)) {
      final size = (e.renderObject! as RenderBox).size;
      final id = RegExp(r'/a(\d)/').firstMatch((e.widget as NetPhoto).url)!.group(1)!;
      final (w, h) = sizes[int.parse(id)];
      expect(size.width / size.height, closeTo(w / h, 0.02));
    }
    await shot(tester, 'search_photos');

    // Sonuna kaydırınca next_cursor ile sonraki sayfa
    await tester.fling(find.byType(CustomScrollView), const Offset(0, -3000), 3000);
    await settle(tester);
    expect(api.log.any((r) => r.path == '/search/photos' && r.query['cursor'] == 'c2'), isTrue);

    // Kişiler sekmesi hâlâ çalışır
    await tester.tap(find.text('Kişiler'));
    await settle(tester);
    expect(api.log.any((r) => r.path == '/users/search' && r.query['q'] == 'sis'), isTrue);
    expect(find.text('Ayşe Yılmaz'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('boşken örnek sorgular; dokununca arar', (tester) async {
    final api = _Fake(searchApi);
    await pump(tester, api, '/search');
    expect(find.text('samanyolu'), findsOneWidget);
    expect(find.text('gün batımı'), findsOneWidget);
    await shot(tester, 'search_empty');
    expect(api.log.where((r) => r.path == '/search/photos'), isEmpty);

    await tester.tap(find.text('samanyolu'));
    await settle(tester);
    expect(api.log.last.path, '/search/photos');
    expect(api.log.last.query['q'], 'samanyolu');
    expect(find.byType(NetPhoto), findsWidgets);
    await finish(tester);
  });

  testWidgets('İngilizce örnekler', (tester) async {
    await pump(tester, _Fake(searchApi), '/search', locale: const Locale('en'));
    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('milky way'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('fotoğraf detayı: etiketler görünür, dokununca arama açılır (ziyaretçi, ×yok)', (tester) async {
    final api = _Fake((r) {
      if (r.path == '/photos/p1') return (status: 200, data: _detail('p1', aiTags: ['sis', 'göl', 'orman', 'sabah', 'dağ']));
      if (r.path == '/users/ayse') return (status: 404, data: {'error': {'code': 'not_found', 'message': 'x'}});
      return searchApi(r);
    });
    await pump(tester, api, '/p/p1');
    expect(find.text('Etiketler'), findsOneWidget);
    expect(find.text('otomatik'), findsOneWidget);
    expect(find.byIcon(LucideIcons.x), findsNothing);
    await tester.ensureVisible(find.text('göl'));
    await settle(tester);
    await shot(tester, 'photo_ai_tags_visitor');

    await tester.tap(find.text('göl'));
    await settle(tester);
    expect(find.byType(UserSearchScreen), findsOneWidget);
    expect(find.widgetWithText(TextField, 'göl'), findsOneWidget);
    expect(api.log.any((r) => r.path == '/search/photos' && r.query['q'] == 'göl'), isTrue);
    await finish(tester);
  });

  testWidgets('sahibi: × ile kaldırır (iyimser), hata olursa geri gelir', (tester) async {
    Completer<void>? gate;
    final api = _Fake((r) async {
      if (r.path == '/photos/p2') return (status: 200, data: _detail('p2', user: _me, aiTags: ['sis', 'göl', 'orman']));
      if (r.path == '/photos/p2/ai-tags' && r.method == 'DELETE') {
        if (gate != null) await gate.future;
        return gate != null
            ? (status: 500, data: {'error': {'code': 'internal', 'message': 'x'}})
            : (status: 200, data: _detail('p2', user: _me, aiTags: ['sis', 'orman']));
      }
      if (r.path == '/users/mirac') return (status: 404, data: {'error': {'code': 'not_found', 'message': 'x'}});
      return null;
    });
    await pump(tester, api, '/p/p2');
    expect(find.text('otomatik · yanlışsa kaldır'), findsOneWidget);
    await tester.ensureVisible(find.text('göl'));
    await settle(tester);
    await shot(tester, 'photo_ai_tags_owner');

    Finder removeOf(String tag) => find.bySemanticsLabel('"$tag" etiketini kaldır');
    await tester.tap(removeOf('göl'));
    await settle(tester);
    final del = api.log.lastWhere((r) => r.method == 'DELETE');
    expect(del.path, '/photos/p2/ai-tags');
    expect(del.query['tag'], 'göl');
    expect(find.text('göl'), findsNothing);

    gate = Completer<void>();
    await tester.longPress(find.text('orman'));
    await tester.pump();
    expect(find.text('orman'), findsNothing); // iyimser
    expect(api.log.lastWhere((r) => r.method == 'DELETE').query['tag'], 'orman');
    gate.complete();
    await settle(tester);
    expect(find.text('orman'), findsOneWidget); // hata: geri geldi
    expect(find.text('sis'), findsOneWidget);
    await finish(tester);
  });
}
