import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:livekit_client/livekit_client.dart' show VideoTrack, VideoTrackRenderer, VideoViewFit;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/api_client.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/theme.dart';
import '../state/call_controller.dart';
import '../widgets/common.dart';

const _bg = Color(0xFF14110F);
const _green = Color(0xFF2EB872);
const _red = Color(0xFFE5484D);

/// Arama ekranını açar (zaten açıksa ya da açılış yönlendirmesi sürüyorsa bekler).
Future<void> openCallScreen(GoRouter router) async {
  if (CallScreen.isOpen) return;
  CallScreen.isOpen = true; // aynı anda iki kez açılmasın
  for (var i = 0; i < 40; i++) {
    final path = router.routerDelegate.currentConfiguration.uri.path;
    if (path.isNotEmpty && path != '/splash') break;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  router.push('/call');
}

/// Mikrofon (ve görüntülü aramada kamera) izni. Önce neden gerektiğini anlatır;
/// kalıcı olarak reddedildiyse Ayarlar'a yönlendirir. Kamera reddedilirse arama kamerasız sürer.
Future<({bool ok, bool camera})> ensureCallPermissions(BuildContext context, {required bool video}) async {
  final t = L10n.of(context);
  if (!Platform.isIOS && !Platform.isAndroid) return (ok: true, camera: video);
  final perms = [Permission.microphone, if (video) Permission.camera];
  var statuses = {for (final p in perms) p: await p.status};
  bool granted(Permission p) => statuses[p]!.isGranted || statuses[p]!.isLimited;
  if (perms.every(granted)) return (ok: true, camera: video);

  final askable = perms.where((p) => !granted(p) && !statuses[p]!.isPermanentlyDenied && !statuses[p]!.isRestricted);
  if (askable.isNotEmpty) {
    if (!context.mounted) return (ok: false, camera: false);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(video ? LucideIcons.video : LucideIcons.mic),
        title: Text(t('calls.perm_title')),
        content: Text(t(video ? 'calls.perm_body_video' : 'calls.perm_body_audio')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('common.cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('calls.perm_continue'))),
        ],
      ),
    );
    if (go != true) return (ok: false, camera: false);
    final res = await askable.toList().request();
    statuses = {...statuses, ...res};
  }
  final mic = granted(Permission.microphone);
  final cam = video && granted(Permission.camera);
  if (!mic) {
    if (context.mounted) {
      final open = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(t('calls.perm_denied_title')),
          content: Text(t('calls.perm_denied_mic')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('common.cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('calls.open_settings'))),
          ],
        ),
      );
      if (open == true) await openAppSettings();
    }
    return (ok: false, camera: false);
  }
  if (video && !cam && context.mounted) toast(context, t('calls.no_camera'));
  return (ok: true, camera: cam);
}

/// Sohbetten arama başlatır; sunucu hatası (calls_not_allowed, callee_busy…) mesajıyla gösterilir.
Future<void> startCall(
  BuildContext context,
  WidgetRef ref, {
  required String conversationId,
  required UserCard peer,
  required bool video,
}) async {
  final t = L10n.of(context);
  final ctrl = ref.read(callProvider.notifier);
  if (ctrl.busy) {
    toast(context, t('calls.busy'));
    return;
  }
  final perm = await ensureCallPermissions(context, video: video);
  if (!perm.ok || !context.mounted) return;
  try {
    await ctrl.start(conversationId: conversationId, peer: peer, video: video, camera: perm.camera);
  } catch (e) {
    if (!context.mounted) return;
    final err = ApiException.from(e);
    toast(context, err.message.isNotEmpty ? err.message : errorText(context, e));
  }
}

/// Giden, gelen ve süren arama için tek tam ekran.
class CallScreen extends ConsumerStatefulWidget {
  const CallScreen({super.key});

  static bool isOpen = false;

  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen> {
  bool _closing = false;
  late final CallController _ctrl = ref.read(callProvider.notifier);

  @override
  void initState() {
    super.initState();
    CallScreen.isOpen = true;
    // Arama ekranı açıkken ekran kararmasın / kilitlenmesin (özellikle görüntülü görüşmede)
    WakelockPlus.enable().catchError((_) {});
  }

  @override
  void dispose() {
    WakelockPlus.disable().catchError((_) {});
    CallScreen.isOpen = false;
    _ctrl.dismiss();
    super.dispose();
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && context.canPop()) context.pop();
    });
  }

  Future<void> _accept(CallSession s) async {
    final perm = await ensureCallPermissions(context, video: s.video);
    if (!perm.ok) {
      // İzin yoksa arama açılamaz: karşı tarafı bekletmemek için reddet
      await _ctrl.decline();
      return;
    }
    await _ctrl.accept(camera: perm.camera);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(callProvider);
    ref.listen(callProvider, (_, next) {
      if (next == null) _close();
    });
    if (s == null) {
      _close();
      return const Scaffold(backgroundColor: _bg);
    }
    return PopScope(
      canPop: s.phase == CallPhase.ended,
      child: CallView(
        session: s,
        onAccept: () => _accept(s),
        onDecline: _ctrl.decline,
        onHangup: _ctrl.hangup,
        onMic: _ctrl.toggleMic,
        onCamera: _ctrl.toggleCamera,
        onSwitch: _ctrl.switchCamera,
        onSpeaker: _ctrl.toggleSpeaker,
      ),
    );
  }
}

/// Arama ekranının çizimi (durum dışarıdan gelir; testte sahte veriyle çizilebilir).
class CallView extends StatelessWidget {
  const CallView({
    super.key,
    required this.session,
    this.onAccept,
    this.onDecline,
    this.onHangup,
    this.onMic,
    this.onCamera,
    this.onSwitch,
    this.onSpeaker,
    this.remoteVideoBuilder,
    this.localVideoBuilder,
  });

  final CallSession session;
  final VoidCallback? onAccept;
  final VoidCallback? onDecline;
  final VoidCallback? onHangup;
  final VoidCallback? onMic;
  final VoidCallback? onCamera;
  final VoidCallback? onSwitch;
  final VoidCallback? onSpeaker;

  /// Testlerde gerçek video yerine yer tutucu çizmek için.
  final WidgetBuilder? remoteVideoBuilder;
  final WidgetBuilder? localVideoBuilder;

  Widget? _remote(BuildContext context) {
    if (remoteVideoBuilder != null) return remoteVideoBuilder!(context);
    final v = session.remoteVideo;
    if (v == null || !session.remoteCamOn) return null;
    return VideoTrackRenderer(v, fit: VideoViewFit.cover);
  }

  Widget? _local(BuildContext context) {
    if (localVideoBuilder != null && session.camOn) return localVideoBuilder!(context);
    final v = session.localVideo;
    if (v == null || !session.camOn) return null;
    return _Video(track: v);
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final s = session;
    final phase = s.phase;
    final inCall = phase == CallPhase.active || phase == CallPhase.connecting;
    final remote = inCall && s.video ? _remote(context) : null;
    final local = s.video ? _local(context) : null;
    // Çalarken kendi kameran tam ekran (FaceTime gibi); görüşmede küçük pencere
    final localFull = local != null && (phase == CallPhase.outgoing || (inCall && remote == null && !s.remoteJoined));

    final status = switch (phase) {
      CallPhase.outgoing => t('calls.calling'),
      CallPhase.incoming => t(s.video ? 'calls.incoming_video' : 'calls.incoming_audio'),
      CallPhase.connecting => t('calls.connecting'),
      CallPhase.active => null,
      CallPhase.ended => t('calls.ended.${s.endReason ?? 'ended'}'),
    };

    return Scaffold(
      backgroundColor: _bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (remote != null)
            remote
          else if (localFull)
            local
          else
            _Backdrop(user: s.peer),
          if (remote != null || localFull)
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x99000000), Color(0x00000000), Color(0x00000000), Color(0xAA000000)],
                  stops: [0, .25, .65, 1],
                ),
              ),
            ),
          SafeArea(
            child: Column(
              children: [
                const SizedBox(height: 24),
                if (remote == null) ...[
                  // Karşı tarafın profil fotoğrafı: çalarken, bağlanırken ve görüntü yokken hep görünür
                  SizedBox(height: localFull ? 12 : 32),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white.withValues(alpha: 0.85), width: 3),
                      boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 24)],
                    ),
                    child: Avatar(name: s.peer.displayName, url: s.peer.avatarUrl, size: localFull ? 96 : 128),
                  ),
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      s.peer.displayName,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: font(28, weight: 700, color: Colors.white),
                    ),
                  ),
                  const SizedBox(height: 8),
                ] else
                  // Görüntülü görüşmede üstte küçük fotoğraf + ad
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Avatar(name: s.peer.displayName, url: s.peer.avatarUrl, size: 30),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          s.peer.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: font(17, weight: 700, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                if (status != null)
                  Text(status, style: font(15.5, color: Colors.white70))
                else if (s.since != null)
                  CallTimer(since: s.since!, style: font(15.5, color: Colors.white70)),
                if (phase == CallPhase.active && s.video && !s.remoteCamOn && remote == null && s.remoteJoined) ...[
                  const SizedBox(height: 6),
                  Text(t('calls.remote_camera_off', {'name': s.peer.displayName}), style: font(13.5, color: Colors.white60)),
                ],
                const Spacer(),
                if (phase == CallPhase.incoming)
                  _IncomingButtons(onAccept: onAccept, onDecline: onDecline, video: s.video)
                else if (phase != CallPhase.ended)
                  _Controls(session: s, onHangup: onHangup, onMic: onMic, onCamera: onCamera, onSwitch: onSwitch, onSpeaker: onSpeaker),
                const SizedBox(height: 28),
              ],
            ),
          ),
          if (local != null && !localFull && phase != CallPhase.ended && phase != CallPhase.incoming) _Pip(child: local),
        ],
      ),
    );
  }
}

class _Video extends StatelessWidget {
  const _Video({required this.track});
  final VideoTrack track;

  @override
  Widget build(BuildContext context) => VideoTrackRenderer(track, fit: VideoViewFit.cover);
}

/// Fotoğraf yoksa düz koyu arka plan; varsa bulanık ve karartılmış avatar.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.user});
  final UserCard user;

  static const _gradient = DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF2A2420), _bg],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final url = user.avatarUrl;
    if (url == null || url.isEmpty) return _gradient;
    return Stack(
      fit: StackFit.expand,
      children: [
        _gradient,
        ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 40, sigmaY: 40),
          child: Image.network(url, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox.shrink()),
        ),
        const ColoredBox(color: Color(0x99000000)),
      ],
    );
  }
}

/// Kendi kameran: sürüklenebilir küçük pencere, bırakınca en yakın köşeye oturur.
class _Pip extends StatefulWidget {
  const _Pip({required this.child});
  final Widget child;

  @override
  State<_Pip> createState() => _PipState();
}

class _PipState extends State<_Pip> {
  static const _w = 108.0, _h = 160.0, _m = 16.0;
  Offset? _pos;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final minY = pad.top + _m, maxY = size.height - pad.bottom - _h - 150;
    final maxX = size.width - _w - _m;
    final pos = _pos ?? Offset(maxX, minY + 40);
    return AnimatedPositioned(
      duration: _dragging ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      left: pos.dx,
      top: pos.dy,
      width: _w,
      height: _h,
      child: GestureDetector(
        onPanStart: (_) => setState(() => _dragging = true),
        onPanUpdate: (d) => setState(() {
          final p = pos + d.delta;
          _pos = Offset(p.dx.clamp(_m, maxX), p.dy.clamp(minY, maxY < minY ? minY : maxY));
        }),
        onPanEnd: (_) => setState(() {
          _dragging = false;
          final p = _pos ?? pos;
          _pos = Offset(
            p.dx + _w / 2 < size.width / 2 ? _m : maxX,
            p.dy + _h / 2 < size.height / 2 ? minY : (maxY < minY ? minY : maxY),
          );
        }),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: DecoratedBox(
            decoration: const BoxDecoration(color: Colors.black),
            position: DecorationPosition.background,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.label, this.onTap, this.active = false, this.color, this.size = 60});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = color ?? (active ? Colors.white : Colors.white.withValues(alpha: .16));
    final fg = color != null ? Colors.white : (active ? _bg : Colors.white);
    return Semantics(
      button: true,
      label: label,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: bg,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox(width: size, height: size, child: Icon(icon, color: fg, size: size * .42)),
            ),
          ),
          const SizedBox(height: 6),
          ExcludeSemantics(
            child: SizedBox(
              width: size + 24,
              child: Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: font(12, color: Colors.white70),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _IncomingButtons extends StatelessWidget {
  const _IncomingButtons({this.onAccept, this.onDecline, required this.video});
  final VoidCallback? onAccept;
  final VoidCallback? onDecline;
  final bool video;

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _RoundButton(icon: LucideIcons.phoneOff, label: t('calls.decline'), color: _red, size: 72, onTap: onDecline),
        _RoundButton(
          icon: video ? LucideIcons.video : LucideIcons.phone,
          label: t('calls.accept'),
          color: _green,
          size: 72,
          onTap: onAccept,
        ),
      ],
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.session, this.onHangup, this.onMic, this.onCamera, this.onSwitch, this.onSpeaker});
  final CallSession session;
  final VoidCallback? onHangup;
  final VoidCallback? onMic;
  final VoidCallback? onCamera;
  final VoidCallback? onSwitch;
  final VoidCallback? onSpeaker;

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final s = session;
    return Column(
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 14,
          runSpacing: 14,
          children: [
            _RoundButton(
              icon: s.micOn ? LucideIcons.mic : LucideIcons.micOff,
              label: t(s.micOn ? 'calls.mute' : 'calls.unmute'),
              active: !s.micOn,
              onTap: onMic,
            ),
            if (s.video)
              _RoundButton(
                icon: s.camOn ? LucideIcons.video : LucideIcons.videoOff,
                label: t(s.camOn ? 'calls.camera_off' : 'calls.camera_on'),
                active: !s.camOn,
                onTap: onCamera,
              ),
            if (s.video && s.camOn)
              _RoundButton(icon: LucideIcons.switchCamera, label: t('calls.switch_camera'), onTap: onSwitch),
            _RoundButton(
              icon: LucideIcons.volume2,
              label: t('calls.speaker'),
              active: s.speakerOn,
              onTap: onSpeaker,
            ),
          ],
        ),
        const SizedBox(height: 22),
        _RoundButton(
          icon: LucideIcons.phoneOff,
          label: t(s.phase == CallPhase.outgoing ? 'calls.cancel' : 'calls.end'),
          color: _red,
          size: 68,
          onTap: onHangup,
        ),
      ],
    );
  }
}

/// Görüşme süresi (mm:ss, bir saati geçerse s:mm:ss).
class CallTimer extends StatefulWidget {
  const CallTimer({super.key, required this.since, this.style});
  final DateTime since;
  final TextStyle? style;

  @override
  State<CallTimer> createState() => _CallTimerState();
}

class _CallTimerState extends State<CallTimer> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var d = DateTime.now().difference(widget.since);
    if (d.isNegative) d = Duration.zero;
    String two(int n) => n.toString().padLeft(2, '0');
    final h = d.inHours, m = d.inMinutes % 60, sec = d.inSeconds % 60;
    return Text(h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}', style: widget.style);
  }
}

// ---------------------------------------------------------------- Sohbetteki arama kaydı

/// "Görüntülü arama · 3 dk", "Cevapsız sesli arama", "Görüntülü arama · Reddedildi".
String callSummaryText(L10n t, CallSummary c) {
  final kind = t(c.video ? 'calls.history.video' : 'calls.history.audio');
  switch (c.status) {
    case 'missed':
      return t(c.video ? 'calls.history.missed_video' : 'calls.history.missed_audio');
    case 'declined':
      return '$kind · ${t('calls.history.declined')}';
    case 'cancelled':
      return '$kind · ${t('calls.history.cancelled')}';
    default:
      final sec = c.durationSec;
      if (sec == null) return kind;
      final dur = sec < 60
          ? t('calls.history.seconds', {'n': sec})
          : t('calls.history.minutes', {'n': (sec / 60).round()});
      return '$kind · $dur';
  }
}

/// Sohbette ortalanmış arama satırı; dokununca aynı türde geri arar.
class CallHistoryLine extends StatelessWidget {
  const CallHistoryLine({super.key, required this.summary, required this.mine, this.onCallBack});
  final CallSummary summary;

  /// Aramayı ben başlattım.
  final bool mine;
  final VoidCallback? onCallBack;

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    final missed = summary.status == 'missed' && !mine;
    final icon = missed
        ? LucideIcons.phoneMissed
        : summary.video
        ? LucideIcons.video
        : (mine ? LucideIcons.phoneOutgoing : LucideIcons.phoneIncoming);
    final color = missed ? p.danger : p.inkMuted;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 24),
      child: Center(
        child: Material(
          color: p.surface2,
          borderRadius: BorderRadius.circular(Radii.pill),
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.pill),
            onTap: onCallBack,
            child: Semantics(
              button: onCallBack != null,
              hint: onCallBack == null ? null : t('calls.history.call_back'),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        callSummaryText(t, summary),
                        style: font(13, weight: 600, height: 1.3, color: missed ? p.danger : p.ink),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
