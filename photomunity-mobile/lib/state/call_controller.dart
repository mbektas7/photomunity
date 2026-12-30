import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:livekit_client/livekit_client.dart';

import '../core/api_client.dart';
import '../core/call_kit.dart';
import '../core/diagnostics.dart';
import '../core/models.dart';
import 'providers.dart';

/// GET /calls/config: aramalar sunucuda açık mı (LiveKit yapılandırılmış mı).
final callsEnabledProvider = FutureProvider<bool>((ref) async {
  final me = ref.watch(authProvider.select((a) => a.asData?.value?.id));
  if (me == null) return false;
  try {
    final r = await ref.read(apiProvider).get<Map<String, dynamic>>('/calls/config');
    return r['enabled'] == true;
  } catch (_) {
    return false;
  }
});

enum CallPhase {
  /// Ben arıyorum, karşı taraf henüz açmadı.
  outgoing,

  /// Bana gelen arama çalıyor.
  incoming,

  /// Kabul edildi, odaya bağlanılıyor.
  connecting,

  /// Görüşme sürüyor.
  active,

  /// Bitti; ekran kısa bir mesajla kapanıyor.
  ended,
}

class CallSession {
  const CallSession({
    required this.call,
    required this.outgoing,
    required this.peer,
    required this.phase,
    this.endReason,
    this.micOn = true,
    this.camOn = false,
    this.speakerOn = false,
    this.frontCamera = true,
    this.localVideo,
    this.remoteVideo,
    this.remoteCamOn = true,
    this.remoteJoined = false,
    this.since,
    this.showScreen = true,
    this.viaCallKit = false,
  });

  final CallInfo call;
  final bool outgoing;
  final UserCard peer;
  final CallPhase phase;

  /// declined | missed | cancelled | ended | failed | busy (yalnız [CallPhase.ended]'de).
  final String? endReason;
  final bool micOn;
  final bool camOn;
  final bool speakerOn;
  final bool frontCamera;
  final VideoTrack? localVideo;
  final VideoTrack? remoteVideo;
  final bool remoteCamOn;
  final bool remoteJoined;

  /// Sayaç başlangıcı (görüşme açıldığı an).
  final DateTime? since;

  /// Uygulama içi arama ekranı gösterilsin mi (yalnız CallKit'te çalan aramada false).
  final bool showScreen;

  /// Arama sistem arayüzünde (CallKit / Android arama bildirimi) de görünüyor.
  final bool viaCallKit;

  bool get video => call.video;

  CallSession copyWith({
    CallInfo? call,
    CallPhase? phase,
    String? endReason,
    bool? micOn,
    bool? camOn,
    bool? speakerOn,
    bool? frontCamera,
    VideoTrack? Function()? localVideo,
    VideoTrack? Function()? remoteVideo,
    bool? remoteCamOn,
    bool? remoteJoined,
    DateTime? since,
    bool? showScreen,
    bool? viaCallKit,
  }) => CallSession(
    call: call ?? this.call,
    outgoing: outgoing,
    peer: peer,
    phase: phase ?? this.phase,
    endReason: endReason ?? this.endReason,
    micOn: micOn ?? this.micOn,
    camOn: camOn ?? this.camOn,
    speakerOn: speakerOn ?? this.speakerOn,
    frontCamera: frontCamera ?? this.frontCamera,
    localVideo: localVideo != null ? localVideo() : this.localVideo,
    remoteVideo: remoteVideo != null ? remoteVideo() : this.remoteVideo,
    remoteCamOn: remoteCamOn ?? this.remoteCamOn,
    remoteJoined: remoteJoined ?? this.remoteJoined,
    since: since ?? this.since,
    showScreen: showScreen ?? this.showScreen,
    viaCallKit: viaCallKit ?? this.viaCallKit,
  );
}

final callProvider = NotifierProvider<CallController, CallSession?>(CallController.new);

/// Birebir görüntülü/sesli aramanın tüm akışı: API (POST /calls…), gerçek zamanlı `call` olayları,
/// LiveKit odası ve sistem arama arayüzü (CallKit). Ekranlar yalnızca bu durumu çizer.
class CallController extends Notifier<CallSession?> {
  Room? _room;
  EventsListener<RoomEvent>? _listener;
  Timer? _ringTimer;
  Timer? _clearTimer;
  Timer? _aloneTimer;
  StreamSubscription<CallEvent?>? _kitSub;
  AppLifecycleListener? _life;
  Future<void>? _reconciling;

  /// Kendi kapattığımız CallKit aramaları: dönen "bitti/reddedildi" olayı yeniden işlenmez.
  final _quiet = <String>{};

  /// iOS: CallKit'e (VoIP push ile) bildirilmiş aramalar.
  final _kitShown = <String>{};

  /// Android: ön plan hizmeti başlatılan arama; [_ongoingConnected] görüşme açıldı olarak da işaretlendi.
  String? _ongoingId;
  bool _ongoingConnected = false;
  Timer? _ongoingTimer;

  ApiClient get _api => ref.read(apiProvider);
  String? get _meId => ref.read(authProvider).asData?.value?.id;
  bool get _foreground {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == null || s == AppLifecycleState.resumed;
  }

  @override
  CallSession? build() {
    if (CallKit.supported) {
      _kitSub = FlutterCallkitIncoming.onEvent.listen(_onKitEvent, onError: (_) {});
    }
    _life = AppLifecycleListener(onResume: _onResume);
    ref.listen(authProvider, (prev, next) {
      final was = prev?.asData?.value?.id;
      final now = next.asData?.value?.id;
      if (now != null && now != was) {
        reconcile();
      } else if (now == null && was != null) {
        _teardown();
      }
    }, fireImmediately: true);
    ref.onDispose(() {
      _kitSub?.cancel();
      _life?.dispose();
      _teardown();
    });
    return null;
  }

  bool get busy => state != null && state!.phase != CallPhase.ended;

  /// Bu cihaz bu aramayı açtı / içinde: başka cihazlar için gelen "call_ended" yok sayılır.
  bool inCall(String id) {
    final s = state;
    return s != null && _same(s.call.id, id) && s.phase != CallPhase.incoming && s.phase != CallPhase.ended;
  }

  // ------------------------------------------------------------ Giden arama

  /// Arama başlatır. Hata ([ApiException]) çağırana döner: sunucunun mesajı gösterilir.
  Future<void> start({required String conversationId, required UserCard peer, required bool video, bool camera = true}) async {
    if (busy) return;
    final res = await _api.post<Map<String, dynamic>>('/calls', {
      'conversation_id': conversationId,
      'kind': video ? 'video' : 'audio',
    });
    final c = CallInfo.fromJson(res);
    _clearTimer?.cancel();
    state = CallSession(call: c, outgoing: true, peer: peer, phase: CallPhase.outgoing, camOn: video && camera, speakerOn: video);
    _armRingTimeout(c.id);
    // Odaya hemen bağlan: karşı taraf katıldığı an görüşme başlar
    unawaited(_join(c));
  }

  // ------------------------------------------------------------ Gelen arama

  void _incoming(CallInfo c, {bool viaCallKit = false}) {
    final me = _meId;
    if (me == null) return;
    _clearTimer?.cancel();
    final kit = viaCallKit || _kitShown.contains(c.id);
    state = CallSession(
      call: c,
      outgoing: false,
      peer: c.caller,
      phase: CallPhase.incoming,
      camOn: c.video,
      speakerOn: c.video,
      viaCallKit: kit,
      // Sistem arayüzünde çalıyorsa ya da uygulama arka plandaysa uygulama içi ekran açılmaz
      showScreen: !kit && _foreground,
    );
    _armRingTimeout(c.id);
    if (!kit && Platform.isIOS && CallKit.supported) {
      // VoIP push ile CallKit de çalabilir; çalarsa uygulama içi ekranı kapat (çift arayüz olmasın)
      Future<void>.delayed(const Duration(milliseconds: 1500), () async {
        final s = state;
        if (s == null || s.call.id != c.id || s.phase != CallPhase.incoming) return;
        final active = await CallKit.active();
        if (active.any((k) => _same(k.id, c.id)) || _kitShown.contains(c.id)) {
          state = s.copyWith(viaCallKit: true, showScreen: false);
        }
      });
    }
  }

  /// Gelen aramayı kabul eder ve odaya katılır.
  Future<void> accept({bool camera = true}) async {
    final s = state;
    if (s == null || s.phase != CallPhase.incoming) return;
    state = s.copyWith(
      phase: CallPhase.connecting,
      showScreen: s.showScreen || _foreground,
      camOn: s.camOn && camera,
    );
    try {
      final c = CallInfo.fromJson(await _api.post<Map<String, dynamic>>('/calls/${s.call.id}/accept'));
      if (state?.call.id != c.id || state?.phase == CallPhase.ended) return;
      state = state!.copyWith(call: c, since: c.answeredAt ?? DateTime.now());
      _ringTimer?.cancel();
      await _join(c);
    } catch (e) {
      final err = ApiException.from(e);
      await _finish(err.code == 'call_not_ringing' ? 'missed' : 'failed');
    }
  }

  Future<void> decline() async {
    final s = state;
    if (s == null || s.phase != CallPhase.incoming) return;
    unawaited(_api.post<dynamic>('/calls/${s.call.id}/decline').catchError((_) => null));
    await _finish('declined', quiet: true);
  }

  /// Kapat: çalarken iptal, görüşmedeyken bitir.
  Future<void> hangup() async {
    final s = state;
    if (s == null || s.phase == CallPhase.ended) return;
    if (s.phase == CallPhase.incoming) return decline();
    unawaited(_api.post<dynamic>('/calls/${s.call.id}/end').catchError((_) => null));
    await _finish(s.phase == CallPhase.outgoing ? 'cancelled' : 'ended', quiet: true);
  }

  // ------------------------------------------------------------ Sunucu olayları

  /// Gerçek zamanlı `{type: "call"}` olayı (her durum değişikliğinde iki tarafa da gelir).
  void onRealtime(CallInfo c) {
    final s = state;
    if (s != null && s.call.id == c.id) {
      if (s.phase == CallPhase.ended) return;
      if (c.finished) {
        _finish(c.status);
        return;
      }
      if (c.status == 'ongoing') {
        if (s.phase == CallPhase.outgoing) {
          _ringTimer?.cancel();
          state = s.copyWith(call: c, phase: CallPhase.active, since: c.answeredAt ?? DateTime.now());
          _syncOngoing();
        } else if (s.phase == CallPhase.incoming) {
          // Başka bir cihazda açıldı
          _finish('answered_elsewhere', quiet: true);
        }
      }
      return;
    }
    if (c.status == 'ringing' && c.callee.id == _meId && !busy) {
      _incoming(c);
    } else if (c.finished) {
      _endKit(c.id);
    }
  }

  /// Uygulama açılışı / öne gelme / yeniden bağlanma: sunucudaki etkin aramayla eşitle.
  Future<void> reconcile() => _reconciling ??= _reconcile().whenComplete(() => _reconciling = null);

  Future<void> _reconcile() async {
    final me = _meId;
    if (me == null) return;
    CallInfo? c;
    try {
      final r = await _api.get<Map<String, dynamic>?>('/calls/active');
      c = r == null ? null : CallInfo.fromJson(r);
    } catch (_) {
      return; // çevrimdışı: bir sonraki fırsatta
    }
    final kit = await CallKit.active();
    final s = state;
    if (c == null) {
      if (s != null && s.phase != CallPhase.ended) {
        // Kaçırdığımız bir bitiş olayı
        try {
          final cur = CallInfo.fromJson(await _api.get<Map<String, dynamic>>('/calls/${s.call.id}'));
          if (cur.finished) await _finish(cur.status);
        } catch (_) {}
      } else {
        for (final k in kit) {
          _endKit(k.id);
        }
      }
      return;
    }
    if (s != null && s.call.id == c.id) {
      onRealtime(c);
      if (state?.phase == CallPhase.incoming && _foreground && !state!.showScreen) {
        final accepted = kit.any((k) => _same(k.id, c!.id) && k.isAccepted);
        if (accepted) {
          await accept();
        } else if (Platform.isAndroid) {
          // Bildirime dokunarak açıldı: çalan bildirimi kaldırıp uygulama içi ekranı göster
          _endKit(c.id);
          state = state!.copyWith(showScreen: true, viaCallKit: false);
        }
      }
      return;
    }
    if (busy) return; // başka bir aramadayız (sunucu ikinci aramayı zaten reddeder)
    final accepted = kit.any((k) => _same(k.id, c!.id) && k.isAccepted);
    final inKit = kit.any((k) => _same(k.id, c!.id));
    if (c.status == 'ringing' && c.callee.id == me) {
      // Android'de uygulama içi ekranı göster, sistem bildirimini kaldır
      final keepKit = inKit && (Platform.isIOS || !_foreground || accepted);
      if (inKit && !keepKit) _endKit(c.id);
      _incoming(c, viaCallKit: keepKit);
      if (accepted) await accept();
      return;
    }
    // Uygulama yeniden başladı ama arama sürüyor: odaya geri katıl
    try {
      // GET /calls/active jetonu da döner; yoksa ayrıntıdan al
      final full = c.token != null ? c : CallInfo.fromJson(await _api.get<Map<String, dynamic>>('/calls/${c.id}'));
      if (full.finished || busy) return;
      final outgoing = full.caller.id == me;
      state = CallSession(
        call: full,
        outgoing: outgoing,
        peer: full.other(me),
        phase: full.status == 'ongoing' ? CallPhase.connecting : CallPhase.outgoing,
        camOn: full.video,
        speakerOn: full.video,
        since: full.answeredAt,
        viaCallKit: inKit,
      );
      if (full.status == 'ringing') _armRingTimeout(full.id);
      await _join(full);
    } catch (_) {}
  }

  void _onResume() {
    reconcile();
    final s = state;
    if (s != null && s.phase != CallPhase.ended && !s.showScreen && s.phase != CallPhase.incoming) {
      state = s.copyWith(showScreen: true);
    }
    _syncOngoing();
    // Arka planda kapatılan kamera öne gelince geri açılır
    if (s != null && s.phase == CallPhase.active && s.video && s.camOn && s.localVideo == null) {
      _setCamera(true);
    }
  }

  // ------------------------------------------------------------ CallKit

  Future<void> _onKitEvent(CallEvent? e) async {
    if (e == null) return;
    switch (e) {
      case CallEventActionDidUpdateDevicePushTokenVoip():
        ref.read(pushProvider).registerVoip();
      case CallEventActionCallIncoming(:final callKitParams):
        _kitShown.add(callKitParams.id.toLowerCase());
        final s = state;
        if (s != null && _same(s.call.id, callKitParams.id)) {
          if (s.phase == CallPhase.incoming) state = s.copyWith(viaCallKit: true, showScreen: false);
        } else if (!busy) {
          await _adopt(callKitParams.id);
        }
      case CallEventActionCallAccept(:final callKitParams):
        final s = state;
        if (s != null && _same(s.call.id, callKitParams.id)) {
          if (s.phase == CallPhase.incoming) {
            state = s.copyWith(viaCallKit: true);
            await accept();
          }
        } else if (!busy) {
          if (await _adopt(callKitParams.id)) await accept();
        }
      case CallEventActionCallDecline(:final callKitParams):
        final id = callKitParams.id;
        if (_quiet.remove(id.toLowerCase())) return;
        final s = state;
        if (s != null && _same(s.call.id, id)) {
          if (s.phase == CallPhase.incoming) {
            await decline();
          } else if (s.phase != CallPhase.ended) {
            await hangup();
          }
        } else {
          unawaited(_api.post<dynamic>('/calls/$id/decline').catchError((_) => null));
        }
      case CallEventActionCallEnded(:final callKitParams):
        if (_quiet.remove(callKitParams.id.toLowerCase())) return;
        final s = state;
        if (s != null && _same(s.call.id, callKitParams.id) && s.phase != CallPhase.ended) await hangup();
      case CallEventActionCallToggleMute(:final id, :final isMuted):
        final s = state;
        if (s != null && _same(s.call.id, id) && s.micOn == isMuted) await toggleMic();
      default:
        break;
    }
  }

  /// CallKit'te görünen ama elimizde olmayan arama: sunucudan alıp gelen arama olarak kur.
  Future<bool> _adopt(String id) async {
    try {
      final c = CallInfo.fromJson(await _api.get<Map<String, dynamic>>('/calls/$id'));
      if (c.status == 'ringing' && c.callee.id == _meId && !busy) {
        _incoming(c, viaCallKit: true);
        return true;
      }
      _endKit(id);
    } catch (_) {}
    return false;
  }

  void _endKit(String id) {
    _quiet.add(id.toLowerCase());
    CallKit.end(id);
    // Olay gelmezse işaret bir süre sonra düşer
    Timer(const Duration(seconds: 5), () => _quiet.remove(id.toLowerCase()));
  }

  static bool _same(String a, String b) => a.toLowerCase() == b.toLowerCase();

  // ------------------------------------------------------------ LiveKit

  Future<void> _join(CallInfo c) async {
    var info = c;
    if (info.url == null || info.token == null) {
      info = CallInfo.fromJson(await _api.get<Map<String, dynamic>>('/calls/${c.id}'));
    }
    final url = info.url;
    final token = info.token;
    if (url == null || token == null) {
      await _finish('failed');
      return;
    }
    Diagnostics.step('start');
    await _leaveRoom();
    final room = Room(
      roomOptions: const RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        defaultCameraCaptureOptions: CameraCaptureOptions(
          cameraPosition: CameraPosition.front,
          params: VideoParametersPresets.h720_169,
        ),
      ),
    );
    _room = room;
    final l = room.createListener();
    _listener = l;
    l
      ..on<ParticipantConnectedEvent>((_) => _update((s) => s.copyWith(remoteJoined: true)))
      ..on<ParticipantDisconnectedEvent>((_) => _remoteLeft())
      ..on<TrackSubscribedEvent>((e) {
        final t = e.track;
        if (t is VideoTrack) {
          _update((s) => s.copyWith(remoteVideo: () => t, remoteCamOn: !e.publication.muted, remoteJoined: true));
        } else {
          _update((s) => s.copyWith(remoteJoined: true));
        }
      })
      ..on<TrackUnsubscribedEvent>((e) {
        if (e.track is VideoTrack) _update((s) => s.copyWith(remoteVideo: () => null));
      })
      ..on<TrackMutedEvent>((e) {
        if (e.participant is RemoteParticipant && e.publication.kind == TrackType.VIDEO) {
          _update((s) => s.copyWith(remoteCamOn: false));
        }
      })
      ..on<TrackUnmutedEvent>((e) {
        if (e.participant is RemoteParticipant && e.publication.kind == TrackType.VIDEO) {
          _update((s) => s.copyWith(remoteCamOn: true));
        }
      })
      ..on<RoomDisconnectedEvent>((e) => _roomLost(room));
    try {
      Diagnostics.step('connect');
      await room.connect(url, token);
      Diagnostics.step('connected');
    } catch (e) {
      debugPrint('LiveKit bağlantısı kurulamadı: $e');
      Diagnostics.step('connect failed: ${e.runtimeType}');
      if (_room == room) await _failAndEnd();
      return;
    }
    if (_room != room || state == null || state!.phase == CallPhase.ended) {
      await room.disconnect();
      return;
    }
    final s = state!;
    final lp = room.localParticipant;
    try {
      Diagnostics.step('microphone');
      await lp?.setMicrophoneEnabled(s.micOn);
    } catch (e) {
      debugPrint('Mikrofon açılamadı: $e');
      _update((s) => s.copyWith(micOn: false));
    }
    if (s.video && s.camOn && _foreground) {
      Diagnostics.step('camera');
      await _setCamera(true);
    }
    try {
      Diagnostics.step('speaker');
      await AudioManager.instance.setSpeakerOutputPreferred(s.speakerOn);
    } catch (_) {}
    if (_room != room) return; // izin sorulurken arama bitti
    final remoteHere = room.remoteParticipants.isNotEmpty;
    _update((s) {
      var n = s.copyWith(remoteJoined: remoteHere || s.remoteJoined);
      if (n.phase == CallPhase.connecting) n = n.copyWith(phase: CallPhase.active, since: s.since ?? DateTime.now());
      return n;
    });
    Diagnostics.step('joined');
    if (Platform.isAndroid && _foreground) {
      _syncOngoing();
    } else if (state?.viaCallKit == true && !state!.outgoing) {
      CallKit.connected(state!.call.id);
    }
  }

  /// Android: odaya bağlı aramayı ön plan hizmetiyle eşitler (giden, uygulama içinden ya da bildirimden kabul edilen).
  /// Mikrofon/kamera türündeki hizmet yalnız uygulama öndeyken başlatılabilir; arkadaysa öne gelince denenir.
  void _syncOngoing() {
    final s = state;
    if (!Platform.isAndroid || s == null || _room == null) return;
    if (s.phase != CallPhase.outgoing && s.phase != CallPhase.active) return;
    final id = s.call.id;
    if (_ongoingId != id) {
      if (_room!.connectionState != ConnectionState.connected || !_foreground) return;
      _ongoingId = id;
      _ongoingConnected = false;
      _quiet.remove(id.toLowerCase());
      CallKit.startOngoing(
        CallKit.params(
          id: id,
          callerName: s.peer.displayName,
          username: s.peer.username,
          avatar: s.peer.avatarUrl,
          video: s.video,
          conversationId: s.call.conversationId,
          tr: PlatformDispatcher.instance.locale.languageCode != 'en',
        ),
      );
      // Eklenti aramayı kaydedene kadar "bağlandı" işareti yok sayılır
      _ongoingTimer?.cancel();
      _ongoingTimer = Timer(const Duration(seconds: 1), _syncOngoing);
      return;
    }
    if (s.phase == CallPhase.active && !_ongoingConnected && _ongoingTimer?.isActive != true) {
      _ongoingConnected = true;
      CallKit.connected(id);
    }
  }

  /// Hizmet başlarken kapatılan aramada eklenti kapatmayı kaçırabilir: bildirim takılı kalmasın diye yinelenir.
  void _stopOngoing(String id) {
    _ongoingTimer?.cancel();
    if (_ongoingId != id) return;
    _ongoingId = null;
    Timer(const Duration(seconds: 2), () => _endKit(id));
  }

  void _update(CallSession Function(CallSession) f) {
    final s = state;
    if (s == null || s.phase == CallPhase.ended) return;
    state = f(s);
  }

  void _remoteLeft() {
    _update((s) => s.copyWith(remoteVideo: () => null));
    _aloneTimer?.cancel();
    // Karşı taraf kapattıysa realtime/oda silinmesi zaten bitirir; ağ koptuysa 20 sn bekle
    _aloneTimer = Timer(const Duration(seconds: 3), () async {
      final s = state;
      if (s == null || s.phase == CallPhase.ended) return;
      try {
        final c = CallInfo.fromJson(await _api.get<Map<String, dynamic>>('/calls/${s.call.id}'));
        if (c.finished) return await _finish(c.status);
      } catch (_) {}
      _aloneTimer = Timer(const Duration(seconds: 20), () {
        if (_room != null && _room!.remoteParticipants.isEmpty && state?.phase == CallPhase.active) hangup();
      });
    });
  }

  Future<void> _roomLost(Room room) async {
    if (_room != room) return; // kendimiz ayrıldık
    final s = state;
    if (s == null || s.phase == CallPhase.ended) return;
    try {
      final c = CallInfo.fromJson(await _api.get<Map<String, dynamic>>('/calls/${s.call.id}'));
      if (c.finished) return await _finish(c.status);
    } catch (_) {}
    await _failAndEnd();
  }

  Future<void> _failAndEnd() async {
    final s = state;
    if (s == null || s.phase == CallPhase.ended) return;
    unawaited(_api.post<dynamic>('/calls/${s.call.id}/end').catchError((_) => null));
    await _finish('failed');
  }

  Future<void> _leaveRoom() async {
    final room = _room;
    final l = _listener;
    _room = null;
    _listener = null;
    _aloneTimer?.cancel();
    await l?.dispose();
    if (room != null) {
      try {
        await room.disconnect();
        await room.dispose();
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------ Kontroller

  Future<void> toggleMic() async {
    final s = state;
    if (s == null) return;
    final on = !s.micOn;
    state = s.copyWith(micOn: on);
    try {
      await _room?.localParticipant?.setMicrophoneEnabled(on);
    } catch (_) {
      _update((s) => s.copyWith(micOn: !on));
    }
  }

  Future<void> toggleCamera() async {
    final s = state;
    if (s == null || !s.video) return;
    await _setCamera(!s.camOn);
  }

  Future<void> _setCamera(bool on) async {
    _update((s) => s.copyWith(camOn: on, localVideo: on ? null : () => null));
    final lp = _room?.localParticipant;
    if (lp == null) return;
    try {
      final pub = await lp.setCameraEnabled(
        on,
        cameraCaptureOptions: CameraCaptureOptions(
          cameraPosition: (state?.frontCamera ?? true) ? CameraPosition.front : CameraPosition.back,
          params: VideoParametersPresets.h720_169,
        ),
      );
      final track = on ? pub?.track : null;
      final video = track is VideoTrack ? track as VideoTrack : null;
      _update((s) => s.copyWith(localVideo: () => video));
    } catch (e) {
      debugPrint('Kamera açılamadı: $e');
      _update((s) => s.copyWith(camOn: false, localVideo: () => null));
    }
  }

  Future<void> switchCamera() async {
    final s = state;
    final track = s?.localVideo;
    if (s == null || track is! LocalVideoTrack) return;
    final front = !s.frontCamera;
    try {
      await track.setCameraPosition(front ? CameraPosition.front : CameraPosition.back);
      _update((s) => s.copyWith(frontCamera: front));
    } catch (_) {}
  }

  Future<void> toggleSpeaker() async {
    final s = state;
    if (s == null) return;
    final on = !s.speakerOn;
    state = s.copyWith(speakerOn: on);
    try {
      await AudioManager.instance.setSpeakerOutputPreferred(on);
    } catch (_) {}
  }

  /// Ekran kapandı ama arama sürüyor değilse (ör. kapanış mesajı gösterildi) durumu temizle.
  void dismiss() {
    if (state?.phase == CallPhase.ended) {
      _clearTimer?.cancel();
      state = null;
    }
  }

  // ------------------------------------------------------------ Bitiş

  void _armRingTimeout(String id) {
    _ringTimer?.cancel();
    // Sunucu 40 sn'de cevapsız sayar; olay kaçarsa yine de kapan
    _ringTimer = Timer(const Duration(seconds: 46), () async {
      final s = state;
      if (s == null || s.call.id != id) return;
      if (s.phase != CallPhase.outgoing && s.phase != CallPhase.incoming) return;
      try {
        final c = CallInfo.fromJson(await _api.get<Map<String, dynamic>>('/calls/$id'));
        if (c.finished) return await _finish(c.status);
        if (c.status == 'ongoing') return onRealtime(c);
      } catch (_) {}
      await _finish('missed');
    });
  }

  Future<void> _finish(String reason, {bool quiet = false}) async {
    final s = state;
    if (s == null || s.phase == CallPhase.ended) return;
    _ringTimer?.cancel();
    _aloneTimer?.cancel();
    state = s.copyWith(
      phase: CallPhase.ended,
      endReason: reason,
      localVideo: () => null,
      remoteVideo: () => null,
    );
    _endKit(s.call.id);
    _stopOngoing(s.call.id);
    await _leaveRoom();
    _clearTimer?.cancel();
    _clearTimer = Timer(Duration(milliseconds: quiet ? 600 : 1800), () {
      if (state?.phase == CallPhase.ended) state = null;
    });
  }

  void _teardown() {
    _ringTimer?.cancel();
    _clearTimer?.cancel();
    _aloneTimer?.cancel();
    final s = state;
    if (s != null && s.phase != CallPhase.ended) {
      _api.post<dynamic>('/calls/${s.call.id}/end').catchError((_) => null);
      CallKit.end(s.call.id);
      _stopOngoing(s.call.id);
    }
    _leaveRoom();
    try {
      state = null;
    } catch (_) {}
  }
}
