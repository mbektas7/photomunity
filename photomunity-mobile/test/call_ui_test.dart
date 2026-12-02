// Arama ekranları (sahte veriyle) ve sohbet yazma alanındaki ifade → emoji çevirisi.
//
// Ekran görüntüsü almak için:
//   flutter test test/call_ui_test.dart --dart-define=RENDER_OUT=/tmp/shots
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photomunity/core/l10n.dart';
import 'package:photomunity/core/models.dart';
import 'package:photomunity/core/theme.dart';
import 'package:photomunity/screens/call_screen.dart';
import 'package:photomunity/state/call_controller.dart';
import 'package:photomunity/widgets/chat_extras.dart';

const _out = String.fromEnvironment('RENDER_OUT');

Map<String, dynamic> _user(String id, String name, String username) => {
  'id': id,
  'username': username,
  'display_name': name,
  'avatar_url': null,
};

CallInfo _call({String status = 'ringing', String kind = 'video'}) => CallInfo.fromJson({
  'id': '6f1c2a10-1111-4b4b-9c9c-0123456789ab',
  'conversation_id': 'c1',
  'kind': kind,
  'status': status,
  'caller': _user('u1', 'Ayşe Yılmaz', 'ayse'),
  'callee': _user('u2', 'Mehmet Demir', 'mehmet'),
  'created_at': '2026-12-02T10:00:00Z',
  'answered_at': status == 'ongoing' ? DateTime.now().toUtc().subtract(const Duration(seconds: 95)).toIso8601String() : null,
});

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

Widget _app(Widget child, {Brightness b = Brightness.light}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildTheme(b),
  locale: const Locale('tr'),
  supportedLocales: L10n.supported,
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  home: child,
);

Widget _fakeVideo(Color a, Color b, String label) => DecoratedBox(
  decoration: BoxDecoration(gradient: LinearGradient(colors: [a, b], begin: Alignment.topLeft, end: Alignment.bottomRight)),
  child: Center(child: Text(label, style: const TextStyle(color: Colors.white54, fontSize: 18))),
);

void main() {
  final key = GlobalKey();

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

  setUpAll(() async {
    if (_out.isEmpty) return;
    await _loadFont('BricolageGrotesque', 'assets/fonts/BricolageGrotesque-Variable.ttf');
    await _loadFont('packages/lucide_icons_flutter/Lucide', '${_pubPackage('lucide_icons_flutter')}/assets/lucide.ttf');
    await _loadFont('MaterialIcons', '${_flutterRoot()}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  });

  Future<void> render(WidgetTester tester, CallSession s, String name, {bool fakeVideo = false}) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(RepaintBoundary(
      key: key,
      child: CallView(
        session: s,
        remoteVideoBuilder: fakeVideo ? (_) => _fakeVideo(const Color(0xFF35506B), const Color(0xFF1B2A38), 'uzak görüntü') : null,
        localVideoBuilder: fakeVideo ? (_) => _fakeVideo(const Color(0xFF6B4E35), const Color(0xFF38291B), 'ben') : null,
      ),
    )));
    await tester.pump(const Duration(milliseconds: 300));
    await shot(tester, name);
  }

  testWidgets('giden arama', (tester) async {
    final c = _call();
    await render(tester, CallSession(call: c, outgoing: true, peer: c.callee, phase: CallPhase.outgoing, camOn: false), 'call_outgoing');
    expect(find.text('Aranıyor…'), findsOneWidget);
    expect(find.text('Mehmet Demir'), findsOneWidget);
    expect(find.text('İptal'), findsOneWidget);
  });

  testWidgets('gelen arama', (tester) async {
    final c = _call();
    await render(tester, CallSession(call: c, outgoing: false, peer: c.caller, phase: CallPhase.incoming), 'call_incoming');
    expect(find.text('Görüntülü arama'), findsOneWidget);
    expect(find.text('Cevapla'), findsOneWidget);
    expect(find.text('Reddet'), findsOneWidget);
  });

  testWidgets('görüntülü görüşme', (tester) async {
    final c = _call(status: 'ongoing');
    await render(
      tester,
      CallSession(
        call: c,
        outgoing: true,
        peer: c.callee,
        phase: CallPhase.active,
        camOn: true,
        speakerOn: true,
        remoteJoined: true,
        since: c.answeredAt,
      ),
      'call_video_active',
      fakeVideo: true,
    );
    expect(find.text('01:35'), findsOneWidget);
    expect(find.text('Çevir'), findsOneWidget);
    // Küçük pencere sürüklenip köşeye oturur
    await tester.drag(find.text('ben'), const Offset(-300, 500));
    await tester.pumpAndSettle();
  });

  testWidgets('sesli görüşme', (tester) async {
    final c = _call(status: 'ongoing', kind: 'audio');
    await render(
      tester,
      CallSession(call: c, outgoing: false, peer: c.caller, phase: CallPhase.active, micOn: false, since: c.answeredAt),
      'call_audio_active',
    );
    expect(find.text('Ayşe Yılmaz'), findsOneWidget);
    expect(find.text('Sesi aç'), findsOneWidget);
    expect(find.text('Çevir'), findsNothing);
  });

  testWidgets('bitti', (tester) async {
    final c = _call(status: 'declined');
    await render(
      tester,
      CallSession(call: c, outgoing: true, peer: c.callee, phase: CallPhase.ended, endReason: 'declined'),
      'call_ended',
    );
    expect(find.text('Arama reddedildi'), findsOneWidget);
  });

  testWidgets('sohbetteki arama kayıtları', (tester) async {
    tester.view.physicalSize = const Size(780, 700);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    CallSummary s(String kind, String status, [int? d]) =>
        CallSummary.fromJson({'kind': kind, 'status': status, 'duration_sec': d});
    await tester.pumpWidget(_app(Scaffold(
      body: RepaintBoundary(
        key: key,
        child: ColoredBox(
          color: Colors.white,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CallHistoryLine(summary: s('video', 'completed', 185), mine: true, onCallBack: () {}),
              CallHistoryLine(summary: s('video', 'missed'), mine: false, onCallBack: () {}),
              CallHistoryLine(summary: s('audio', 'declined'), mine: true, onCallBack: () {}),
              CallHistoryLine(summary: s('audio', 'cancelled'), mine: false, onCallBack: () {}),
              CallHistoryLine(summary: s('audio', 'completed', 42), mine: false, onCallBack: () {}),
            ],
          ),
        ),
      ),
    )));
    await shot(tester, 'call_history');
    expect(find.text('Görüntülü arama · 3 dk'), findsOneWidget);
    expect(find.text('Cevapsız görüntülü arama'), findsOneWidget);
    expect(find.text('Sesli arama · Reddedildi'), findsOneWidget);
    expect(find.text('Sesli arama · İptal edildi'), findsOneWidget);
    expect(find.text('Sesli arama · 42 sn'), findsOneWidget);
  });

  group('ifade → emoji', () {
    final f = EmoticonFormatter();
    TextEditingValue type(String before, String ch) {
      final old = TextEditingValue(text: before, selection: TextSelection.collapsed(offset: before.length));
      final next = before + ch;
      return f.formatEditUpdate(old, TextEditingValue(text: next, selection: TextSelection.collapsed(offset: next.length)));
    }

    test('boşlukla çevrilir, imleç sonda kalır', () {
      final v = type('selam :D', ' ');
      expect(v.text, 'selam 😄 ');
      expect(v.selection.baseOffset, v.text.length);
      expect(type(':)', ' ').text, '🙂 ');
      expect(type('çok güzel <3', '\n').text, 'çok güzel ❤️\n');
      expect(type("of :'(", ' ').text, 'of 😢 ');
      expect(type('xD', ' ').text, '😆 ');
    });

    test('tek başına durmayan simgeler değişmez', () {
      expect(type('saat 10:30', ' ').text, 'saat 10:30 ');
      expect(type('http://', ' ').text, 'http:// ');
      expect(type('a:D', ' ').text, 'a:D ');
      expect(type(':d', ' ').text, ':d ');
    });

    test('ortadaki düzenleme', () {
      // İmleç metnin ortasındayken de çalışır
      const old = TextEditingValue(text: 'a :) b', selection: TextSelection.collapsed(offset: 4));
      const next = TextEditingValue(text: 'a :)  b', selection: TextSelection.collapsed(offset: 5));
      final v = f.formatEditUpdate(old, next);
      expect(v.text, 'a 🙂  b');
      expect(v.selection.baseOffset, 'a 🙂 '.length);
    });

    test('gönderirken sondaki simge', () {
      expect(EmoticonFormatter.finalize('tamam :P'), 'tamam 😛');
      expect(EmoticonFormatter.finalize('10:30'), '10:30');
    });
  });

  test('görsel türü', () {
    expect(imageMimeOf(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0])), 'image/jpeg');
    expect(imageMimeOf(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0, 0, 0, 0, 0])), 'image/png');
    expect(imageMimeOf(Uint8List.fromList('GIF89a......'.codeUnits)), isNull);
  });
}
