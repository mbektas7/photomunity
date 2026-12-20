import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/config.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/theme.dart';
import '../state/providers.dart';
import 'common.dart';
import 'intro.dart';

// "Canlı topluluk" ortak bileşenleri (design/components/*.md).

/// Kart: bg üzerinde surface, radius-card, gölge yok.
class SurfaceCard extends StatelessWidget {
  const SurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(Space.s3),
    this.color,
    this.radius = Radii.card,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final double radius;

  // Material: içindeki ListTile/InkWell dokunma efektleri kartın üstünde görünür.
  @override
  Widget build(BuildContext context) => Material(
    color: color ?? context.palette.surface,
    borderRadius: BorderRadius.circular(radius),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: padding, child: child),
  );
}

// ---------------------------------------------------------------- ExifChip

/// API uzun pozları `15"` biçiminde verir; ekranda "15 sn" / "15 s".
String? formatShutter(String? v, String locale) {
  if (v == null) return null;
  final m = RegExp(r'^([\d.,]+)"$').firstMatch(v);
  if (m == null) return v;
  final n = locale == 'tr' ? m.group(1)!.replaceAll('.', ',') : m.group(1)!;
  return '$n ${locale == 'tr' ? 'sn' : 's'}';
}

String? formatAperture(double? a) {
  if (a == null) return null;
  final s = a.toStringAsFixed(1);
  return 'f/${s.endsWith('.0') ? s.substring(0, s.length - 2) : s}';
}

String? formatFocal(double? mm) => mm == null ? null : '${mm.round()}mm';

/// Kart altı çipleri: diyafram, enstantane, ISO; yer kalırsa odak. Boşlar atlanır.
List<String> exifChips(Exif? e, String locale, {int max = 3}) {
  if (e == null) return const [];
  return [
    formatAperture(e.aperture),
    formatShutter(e.shutter, locale),
    if (e.iso != null) 'ISO ${e.iso}',
    formatFocal(e.focalLength),
  ].whereType<String>().take(max).toList();
}

/// Fotoğrafın çekim bilgisini gösteren küçük hap; uygulamanın imzası.
class ExifChip extends StatelessWidget {
  const ExifChip(this.text, {super.key, this.color});
  final String text;

  /// Zemin; varsayılan surface-2 (surface kart içinde). bg üzerinde surface verilir.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: ShapeDecoration(
        color: color ?? p.surface2,
        shape: const StadiumBorder(),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: font(12.5, weight: 600, color: p.inkMuted, tabular: true),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- Live / Countdown

/// Yalnızca zamanla ilgili canlı durumlar için turuncu rozet.
class LiveBadge extends StatelessWidget {
  const LiveBadge(this.text, {super.key, this.small = false});
  final String text;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      height: small ? 20 : 28,
      padding: EdgeInsets.symmetric(horizontal: small ? 7 : 11),
      decoration: ShapeDecoration(color: p.live, shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: font(small ? 11 : 13.5, weight: 700, color: p.liveInk),
          ),
        ],
      ),
    );
  }
}

/// Bir sonraki aşamaya kalan süre: gün/saat/dakika; bir günün altında saat/dakika/saniye.
class Countdown extends StatefulWidget {
  const Countdown({
    super.key,
    required this.until,
    required this.srLabel,
    this.boxColor,
  });
  final DateTime until;

  /// Kutu zemini; varsayılan surface-2.
  final Color? boxColor;

  /// Ekran okuyucu cümlesinin başı ("Oylamanın kapanmasına").
  final String srLabel;

  @override
  State<Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<Countdown> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = L10n.of(context);
    var d = widget.until.difference(DateTime.now());
    if (d.isNegative) d = Duration.zero;
    final underDay = d.inDays == 0;
    final boxes = underDay
        ? [
            (d.inHours, t('ui.hours')),
            (d.inMinutes % 60, t('ui.minutes')),
            (d.inSeconds % 60, t('ui.seconds')),
          ]
        : [
            (d.inDays, t('ui.days')),
            (d.inHours % 24, t('ui.hours')),
            (d.inMinutes % 60, t('ui.minutes')),
          ];
    return Semantics(
      label: t('ui.countdown_sr', {
        'label': widget.srLabel,
        'days': d.inDays,
        'hours': d.inHours % 24,
        'minutes': d.inMinutes % 60,
      }),
      excludeSemantics: true,
      child: Row(
        children: [
          for (final (i, b) in boxes.indexed) ...[
            if (i > 0) const SizedBox(width: Space.s2),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  color: widget.boxColor ?? p.surface2,
                  borderRadius: BorderRadius.circular(Radii.box),
                ),
                child: Column(
                  children: [
                    Text(
                      b.$1.toString().padLeft(2, '0'),
                      style: AppText.numeral(p.ink),
                    ),
                    const SizedBox(height: 4),
                    Text(b.$2, style: AppText.caption(p.inkMuted)),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// "3 gün" / "5 sa" gibi kısa kalan süre (hikâye rozeti), ve "3 gün kaldı".
(String short, String left)? shortRemaining(L10n t, DateTime at) {
  final d = at.difference(DateTime.now());
  if (d.isNegative) return null;
  if (d.inDays > 0) {
    return (
      t('ui.days_short', {'count': d.inDays}),
      t('ui.days_left', {'count': d.inDays}),
    );
  }
  if (d.inHours > 0) {
    return (
      t('ui.hours_short', {'count': d.inHours}),
      t('ui.hours_left', {'count': d.inHours}),
    );
  }
  final m = d.inMinutes < 1 ? 1 : d.inMinutes;
  return (
    t('ui.minutes_short', {'count': m}),
    t('ui.minutes_left', {'count': m}),
  );
}

/// Yarışmanın sıradaki anı: katılımda son gönderim, oylamada oylama bitişi.
DateTime? contestNextMoment(ContestCard c) => switch (c.status) {
  'open' || 'draft' => c.submissionDeadline,
  'judging' => c.votingEnd,
  'closed' => c.resultsAt,
  _ => null,
};

// ---------------------------------------------------------------- StoryRing

enum RingState { live, accent, idle }

/// Akışın üstündeki yuvarlak topluluk / yarışma kısayolu. Görsel daire içinde kırpılır.
class StoryRing extends StatelessWidget {
  const StoryRing({
    super.key,
    required this.label,
    required this.state,
    required this.onTap,
    this.image,
    this.badge,
    this.semanticLabel,
    this.size = 64,
  });
  final String label;
  final RingState state;
  final VoidCallback onTap;
  final String? image;
  final String? badge;
  final String? semanticLabel;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ring = switch (state) {
      RingState.live => p.live,
      RingState.accent => p.accent,
      RingState.idle => p.ringIdle,
    };
    final initials = label
        .trim()
        .split(RegExp(r'\s+'))
        .take(2)
        .map((w) => w.isEmpty ? '' : w[0].toUpperCase())
        .join();
    return Semantics(
      button: true,
      label: semanticLabel ?? label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.box),
        child: SizedBox(
          width: size + 8,
          child: Column(
            children: [
              SizedBox(
                width: size,
                height: size + (badge != null ? 6 : 0),
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.topCenter,
                  children: [
                    Container(
                      width: size,
                      height: size,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: ring,
                        shape: BoxShape.circle,
                      ),
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: p.bg, width: 2),
                          color: p.surface2,
                        ),
                        clipBehavior: Clip.antiAlias,
                        alignment: Alignment.center,
                        // Yuvarlak küçük resim halkayı tam doldurur (marka kuralı: yalnızca bunlar kırpılabilir)
                        child: image != null
                            ? SizedBox.expand(child: NetPhoto(url: image!))
                            : Text(
                                initials,
                                style: font(
                                  size * 0.26,
                                  weight: 700,
                                  color: p.inkMuted,
                                ),
                              ),
                      ),
                    ),
                    if (badge != null)
                      Positioned(
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: p.live,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: p.bg, width: 2),
                          ),
                          child: Text(
                            badge!,
                            style: font(11, weight: 700, color: p.liveInk),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: font(12.5, weight: 500, height: 1.15, color: p.ink),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- Buttons

/// Yuvarlak ikincil düğme (Paylaş, Diğer): surface-2 zemin ya da fotoğraf üstünde buzlu cam.
class RoundIconButton extends StatelessWidget {
  const RoundIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 44,
    this.scrim = false,
    this.color,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final double size;
  final bool scrim;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final button = Material(
      color: scrim ? p.scrim : (color ?? p.surface2),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, size: size * 0.44, color: p.ink),
        ),
      ),
    );
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: scrim
          ? ClipOval(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                child: button,
              ),
            )
          : button,
    );
  }
}

/// Paylaş: bağlantıyı panoya kopyalar (uygulamanın mevcut paylaşım davranışı).
class ShareButton extends StatelessWidget {
  const ShareButton({
    super.key,
    required this.path,
    this.title,
    this.size = 38,
    this.scrim = false,
  });
  final String path;
  final String? title;
  final double size;
  final bool scrim;

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    return RoundIconButton(
      icon: LucideIcons.share2,
      label: t('ui.share'),
      size: size,
      scrim: scrim,
      onPressed: () async {
        await Clipboard.setData(
          ClipboardData(text: '${AppConfig.webUrl}/${t.locale.languageCode}$path'),
        );
        if (context.mounted) toast(context, t('ui.link_copied'));
      },
    );
  }
}

/// Ekranın altındaki ana çağrı (Button large): 56 px, radius-box, accent.
class LargeButton extends StatelessWidget {
  const LargeButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      height: 56,
      width: double.infinity,
      child: FilledButton(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.box),
          ),
          textStyle: font(17, weight: 700),
        ),
        onPressed: busy ? null : onPressed,
        child: busy
            ? SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: p.accentInk,
                ),
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 22),
                    const SizedBox(width: 10),
                  ],
                  Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
                ],
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------- Like

/// Beğeni hapı: beğenilmişse accent-tint zemin ve accent dolgulu kalp.
class LikePill extends ConsumerWidget {
  const LikePill({super.key, required this.photo, this.wide = false});
  final PhotoCard photo;

  /// Detaydaki geniş düğme ("Beğendin, 248").
  final bool wide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final t = L10n.of(context);
    final s = likeOf(ref, photo);
    final fg = s.liked ? p.accentText : p.ink;
    final label = wide && s.liked
        ? t('photo.liked_count', {'count': s.count})
        : '${s.count}';
    return Semantics(
      button: true,
      toggled: s.liked,
      label: s.liked
          ? t('photo.unlike_count', {'count': s.count})
          : t('photo.like_count', {'count': s.count}),
      excludeSemantics: true,
      child: Material(
        color: s.liked ? p.accentTint : p.surface2,
        shape: wide
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(Radii.box),
              )
            : const StadiumBorder(),
        child: InkWell(
          customBorder: wide
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Radii.box),
                )
              : const StadiumBorder(),
          onTap: () =>
              ref.read(likeOverridesProvider.notifier).toggle(photo.id, s),
          child: SizedBox(
            height: wide ? 52 : 38,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 14),
              child: Row(
                mainAxisSize: wide ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    transitionBuilder: (c, a) => ScaleTransition(
                      scale: Tween(begin: 0.7, end: 1.0).animate(a),
                      child: c,
                    ),
                    child: Icon(
                      s.liked ? Icons.favorite : LucideIcons.heart,
                      key: ValueKey(s.liked),
                      color: s.liked ? p.accent : p.ink,
                      size: wide ? 21 : 19,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    label,
                    style: font(
                      wide ? 16 : 14.5,
                      weight: wide ? 700 : 600,
                      color: fg,
                      tabular: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- PhotoCard

/// Akış kartı: yazar, kırpılmamış kare, beğeni, paylaş ve en fazla üç ExifChip.
/// Çekim bilgisi ve yer adı API'den gelirse gösterilir, boşsa çizilmez. Takip durumu akışta yok.
class PhotoCardView extends StatelessWidget {
  const PhotoCardView({
    super.key,
    required this.photo,
    this.trailing,
  });
  final PhotoCard photo;

  /// Başlık satırının sağı (ör. yalnızca takip edilmeyen yazarda Takip et).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = L10n.of(context);
    final locale = t.locale.languageCode;
    final img = photo.feed;
    final when = photo.publishedAt == null
        ? null
        : relativeTime(photo.publishedAt!, locale);
    final meta = [photo.place, when].whereType<String>().join(', ');
    final chips = exifChips(photo.exif, locale);
    return SurfaceCard(
      padding: const EdgeInsets.all(Space.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 4, 12),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(Radii.box),
                    onTap: () => context.push('/u/${photo.user.username}'),
                    child: Row(
                      children: [
                        Avatar(
                          name: photo.user.displayName,
                          url: photo.user.avatarUrl,
                          size: 38,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                photo.user.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppText.bodyStrong(p.ink),
                              ),
                              if (meta.isNotEmpty)
                                Text(
                                  meta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppText.caption(p.inkMuted),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          if (img != null)
            GestureDetector(
              onTap: () => context.push('/p/${photo.id}'),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(Radii.photo),
                child: AspectRatio(
                  aspectRatio: img.ratio,
                  child: NetPhoto(url: img.url, semanticLabel: photo.title),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 2),
            child: Row(
              children: [
                LikePill(photo: photo),
                if (!photo.commentsOff) ...[
                  const SizedBox(width: Space.s2),
                  CommentPill(photo: photo),
                ],
                const SizedBox(width: Space.s2),
                ShareButton(path: '/p/${photo.id}', title: photo.title),
                const Spacer(),
                // Yorum düğmesiyle dar ekranda taşmasın diye en fazla 2 çip
                for (final (i, c) in chips.take(photo.commentsOff ? 3 : 2).indexed) ...[
                  if (i > 0) const SizedBox(width: 6),
                  ExifChip(c),
                ],
              ],
            ),
          ),
          if (photo.lastComment case final c? when !photo.commentsOff)
            InkWell(
              borderRadius: BorderRadius.circular(Radii.box),
              onTap: () => context.push('/p/${photo.id}/comments'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: '${c.username} ', style: font(14, weight: 700, color: p.ink)),
                          TextSpan(text: c.body, style: font(14, color: p.ink)),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (photo.commentCount > 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          L10n.of(context)('comments.view_all', {'count': photo.commentCount}),
                          style: font(13.5, color: p.inkMuted),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Akış kartında yorum düğmesi: sayıyı gösterir, yorumlar ekranını açar.
class CommentPill extends StatelessWidget {
  const CommentPill({super.key, required this.photo});
  final PhotoCard photo;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = L10n.of(context);
    return Semantics(
      button: true,
      label: t('comments.count_label', {'count': photo.commentCount}),
      excludeSemantics: true,
      child: Material(
        color: p.surface2,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => context.push('/p/${photo.id}/comments'),
          child: SizedBox(
            height: 38,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.messageCircle, size: 19, color: p.ink),
                  const SizedBox(width: 7),
                  Text('${photo.commentCount}', style: font(14, weight: 600, color: p.ink, tabular: true)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "2 sa önce", "dün" gibi göreli zaman.
String relativeTime(DateTime at, String locale) {
  final d = DateTime.now().difference(at.toLocal());
  final tr = locale == 'tr';
  if (d.inMinutes < 1) return tr ? 'şimdi' : 'just now';
  if (d.inHours < 1) return tr ? '${d.inMinutes} dk önce' : '${d.inMinutes}m ago';
  if (d.inDays < 1) return tr ? '${d.inHours} sa önce' : '${d.inHours}h ago';
  if (d.inDays == 1) return tr ? 'dün' : 'yesterday';
  if (d.inDays < 7) return tr ? '${d.inDays} gün önce' : '${d.inDays}d ago';
  if (d.inDays < 30) {
    final w = d.inDays ~/ 7;
    return tr ? '$w hafta önce' : '${w}w ago';
  }
  final m = d.inDays ~/ 30;
  if (m < 12) return tr ? '$m ay önce' : '${m}mo ago';
  final y = d.inDays ~/ 365;
  return tr ? '$y yıl önce' : '${y}y ago';
}

// ---------------------------------------------------------------- BottomNav

/// Yüzen alt menü: Akış, Keşfet, (Yükle), Yarışmalar, Profil. Etiket yok; Semantics etiketli.
class FloatingBottomNav extends StatelessWidget {
  const FloatingBottomNav({
    super.key,
    required this.current,
    required this.onSelect,
  });

  /// Etkin hedef: 0 akış, 1 harita, 2 araçlar (ortadaki logo), 3 topluluk, 4 profil.
  final int current;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = L10n.of(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    Widget item(int i, IconData icon, String label) {
      final active = current == i;
      return Expanded(
        child: Semantics(
          button: true,
          selected: active,
          label: label,
          excludeSemantics: true,
          child: InkResponse(
            onTap: () => onSelect(i),
            radius: 28,
            child: SizedBox(
              height: 66,
              child: Icon(
                icon,
                size: 26,
                color: active ? p.ink : p.inkSubtle,
                weight: active ? IconStroke.active : IconStroke.normal,
              ),
            ),
          ),
        ),
      );
    }

    final hubActive = current == 2;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 0, 12, bottom > 0 ? bottom : 12),
      child: SizedBox(
        height: 66 + 26,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.bottomCenter,
          children: [
            Container(
              height: 66,
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(Radii.card),
                boxShadow: p.shadowFloat,
              ),
              child: Row(
                children: [
                  item(0, LucideIcons.house, t('nav.feed')),
                  item(1, LucideIcons.map, t('nav.map')),
                  const Expanded(child: SizedBox()),
                  item(3, LucideIcons.globe, t('nav.community')),
                  item(4, LucideIcons.userRound, t('nav.profile')),
                ],
              ),
            ),
            // Ortada logo: araçlar merkezi (planlayıcı, AR, rehber…)
            Positioned(
              top: 0,
              child: Semantics(
                button: true,
                selected: hubActive,
                label: t('nav.tools'),
                excludeSemantics: true,
                child: GestureDetector(
                  onTap: () => onSelect(2),
                  child: Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: hubActive ? p.accent : p.ink,
                      shape: BoxShape.circle,
                      border: Border.all(color: p.bg, width: 4),
                      boxShadow: hubActive ? p.shadowAccent : p.shadowFloat,
                    ),
                    alignment: Alignment.center,
                    child: Image.asset(
                      'assets/brand/mark.png',
                      width: 30,
                      height: 30,
                      color: hubActive ? p.accentInk : p.bg,
                      filterQuality: FilterQuality.high,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- Follow

/// Takip et (accent) / Takip ediliyor (surface-2). Durum profil sağlayıcısından gelir.
class FollowButton extends ConsumerStatefulWidget {
  const FollowButton({super.key, required this.username, this.height = 44});
  final String username;
  final double height;

  @override
  ConsumerState<FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends ConsumerState<FollowButton> {
  bool _busy = false;

  Future<void> _toggle(bool following) async {
    setState(() => _busy = true);
    final api = ref.read(apiProvider);
    try {
      following
          ? await api.delete<dynamic>('/users/${widget.username}/follow')
          : await api.post<dynamic>('/users/${widget.username}/follow');
      ref.invalidate(profileProvider(widget.username));
      ref.invalidate(photoPagesProvider);
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    final prof = ref.watch(profileProvider(widget.username)).asData?.value;
    if (prof == null || prof.isMe) return const SizedBox.shrink();
    final following = prof.isFollowing;
    final style = FilledButton.styleFrom(
      minimumSize: Size(0, widget.height),
      padding: const EdgeInsets.symmetric(horizontal: 18),
      backgroundColor: following ? p.surface2 : p.accent,
      foregroundColor: following ? p.ink : p.accentInk,
      textStyle: font(15, weight: 600),
    );
    return FilledButton(
      style: style,
      onPressed: _busy ? null : () => _toggle(following),
      child: Text(following ? t('profile.following_button') : t('profile.follow')),
    );
  }
}

// ---------------------------------------------------------------- Masonry

/// İki sütunlu fotoğraf duvarı: her kare kendi oranında (kırpma yok), radius-photo.
class SliverPhotoColumns extends StatelessWidget {
  const SliverPhotoColumns({super.key, required this.photos, this.gap = Space.s3});
  final List<PhotoCard> photos;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cols = [<PhotoCard>[], <PhotoCard>[]];
    final h = [0.0, 0.0];
    for (final ph in photos) {
      final r = (ph.feed ?? ph.thumb)?.ratio ?? 1.5;
      final c = h[0] <= h[1] ? 0 : 1;
      cols[c].add(ph);
      h[c] += 1 / r;
    }
    Widget tile(PhotoCard ph) {
      final img = ph.feed ?? ph.thumb;
      return Padding(
        padding: EdgeInsets.only(bottom: gap),
        child: Semantics(
          button: true,
          label: ph.title ?? ph.user.displayName,
          excludeSemantics: true,
          child: GestureDetector(
            onTap: () => context.push('/p/${ph.id}'),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.photo),
              child: AspectRatio(
                aspectRatio: img?.ratio ?? 1.5,
                child: img == null ? ColoredBox(color: p.surface2) : NetPhoto(url: img.url),
              ),
            ),
          ),
        ),
      );
    }

    return SliverToBoxAdapter(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Column(children: [for (final ph in cols[0]) tile(ph)])),
          SizedBox(width: gap),
          Expanded(child: Column(children: [for (final ph in cols[1]) tile(ph)])),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- Modüller

/// Bir modüle kısayol kutusu (Keşfet → Araçlar). Öne çıkan kutu accent dolgulu.
class ToolTile extends StatelessWidget {
  const ToolTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.featured = false,
    this.width = 112,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool featured;
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final fg = featured ? p.accentInk : p.ink;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: featured ? p.accent : p.surface,
        borderRadius: BorderRadius.circular(Radii.card),
        child: InkWell(
          borderRadius: BorderRadius.circular(Radii.card),
          onTap: onTap,
          child: SizedBox(
            width: width,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: featured ? p.accentInk.withValues(alpha: 0.18) : p.surface2,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon, size: 21, color: fg),
                  ),
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: font(14.5, weight: 700, height: 1.2, color: fg),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Uygulamanın tüm bölümleri; Profil sekmesindeki menü.
class ModuleMenu extends ConsumerWidget {
  const ModuleMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final t = L10n.of(context);
    final unreadMsg = ref.watch(messageUnreadProvider).asData?.value;
    final unreadNotif = ref.watch(unreadCountProvider).asData?.value ?? 0;
    final me = ref.watch(authProvider).asData?.value;
    final msgCount = unreadMsg == null ? 0 : unreadMsg.inbox + unreadMsg.requests;
    final items = <(IconData, String, String, int)>[
      (LucideIcons.messageCircle, t('messages.title'), '/messages', msgCount),
      (LucideIcons.bell, t('notifications.title'), '/notifications', unreadNotif),
      (LucideIcons.users, t('nav.communities'), '/communities?s=0', 0),
      (LucideIcons.moon, t('planner.title'), '/planner', 0),
      (LucideIcons.scan, t('planner.open_ar'), arRoute(me?.latitude, me?.longitude), 0),
      (LucideIcons.map, t('map.title'), '/map', 0),
      (LucideIcons.bookOpen, t('guide.title'), '/guide', 0),
      (LucideIcons.calculator, t('tools.title'), '/tools', 0),
      if (AppConfig.proEnabled) (LucideIcons.sparkles, 'Photomunity Pro', '/pro', 0),
      (LucideIcons.settings, t('settings.heading'), '/settings', 0),
    ];
    return SurfaceCard(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        children: [
          for (final (i, (icon, label, route, badge)) in items.indexed) ...[
            if (i > 0) Divider(color: p.line, indent: 66, height: 1),
            Semantics(
              button: true,
              label: badge > 0 ? '$label, $badge' : label,
              excludeSemantics: true,
              child: InkWell(
                onTap: () => route.startsWith('/communities') ? context.go(route) : context.push(route),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: 11),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(color: p.surface2, borderRadius: BorderRadius.circular(11)),
                        child: Icon(icon, size: 19, color: p.ink),
                      ),
                      const SizedBox(width: 14),
                      Expanded(child: Text(label, style: font(16, weight: 600, color: p.ink))),
                      if (badge > 0)
                        Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: ShapeDecoration(color: p.accent, shape: const StadiumBorder()),
                          child: Text('$badge', style: font(12, weight: 700, color: p.accentInk, tabular: true)),
                        ),
                      Icon(LucideIcons.chevronRight, size: 20, color: p.inkSubtle),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// AR gökyüzü rotası: kullanıcının konumu varsa onunla, yoksa varsayılan konumla.
String arRoute(double? lat, double? lng) => lat != null && lng != null
    ? '/planner/ar?lat=$lat&lng=$lng&date=${DateTime.now().millisecondsSinceEpoch}'
    : '/planner/ar';

// ---------------------------------------------------------------- Web rotaları

/// [routeFor]'un "web:" önekli rotasını photomunity.com/{dil}/… adresinde harici tarayıcıda açar.
/// Önek yoksa false döner (çağıran uygulama içi rotaya gider).
bool openWebRoute(String route, String languageCode) {
  if (!route.startsWith(webRoutePrefix)) return false;
  launchUrl(
    Uri.parse('${AppConfig.webUrl}/$languageCode${route.substring(webRoutePrefix.length)}'),
    mode: LaunchMode.externalApplication,
  );
  return true;
}

/// Bildirim rotasını açar: web rotası tarayıcıda, diğerleri uygulama içinde.
void openNotificationRoute(BuildContext context, String route) {
  if (!openWebRoute(route, L10n.of(context).locale.languageCode)) context.push(route);
}

// ---------------------------------------------------------------- Yasal bağlantılar

/// Kullanım koşulları ve gizlilik politikası (web sayfaları, uygulama içi tarayıcıda).
/// Mağazalar abonelik ve kayıt ekranlarında bu bağlantıları zorunlu tutar.
/// [support]: ayarlarda "Yardım ve destek" (photomunity.com/{dil}/support) bağlantısı da gösterilir.
class LegalLinks extends StatelessWidget {
  const LegalLinks({super.key, this.alignment = WrapAlignment.start, this.support = false});
  final WrapAlignment alignment;
  final bool support;

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    void open(String path) => launchUrl(
      Uri.parse('${AppConfig.webUrl}/${t.locale.languageCode}$path'),
      mode: LaunchMode.inAppBrowserView,
    );
    Widget link(String key, String path) => TextButton(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: const Size(44, 44),
      ),
      onPressed: () => open(path),
      child: Text(t(key), style: font(13, weight: 600, color: p.accentText)),
    );
    return Wrap(
      alignment: alignment,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (support) ...[
          link('legal.support', '/support'),
          Text('·', style: font(13, color: p.inkMuted)),
        ],
        link('legal.terms', '/terms'),
        Text('·', style: font(13, color: p.inkMuted)),
        link('legal.privacy', '/privacy'),
      ],
    );
  }
}

// ---------------------------------------------------------------- Revizyon 7 ortak parçalar

/// Tasarımlardaki üst çubuk: beyaz yuvarlak geri düğmesi, başlık ve isteğe bağlı alt satır.
/// [intro] verilirse sağda modülün "Nasıl çalışır" düğmesi (widgets/intro.dart) yer alır.
PreferredSizeWidget pageBar(BuildContext context, String title, {String? sub, Widget? subWidget, List<Widget>? actions, String? intro}) {
  final p = context.palette;
  final t = L10n.of(context);
  return AppBar(
    backgroundColor: p.bg,
    surfaceTintColor: Colors.transparent,
    toolbarHeight: 64,
    leadingWidth: 66,
    titleSpacing: 0,
    automaticallyImplyLeading: false,
    leading: Padding(
      padding: const EdgeInsets.only(left: 16),
      child: Center(
        child: RoundIconButton(
          icon: LucideIcons.chevronLeft,
          label: t('ui.back'),
          size: 40,
          color: p.surface,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
    ),
    title: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: font(21, weight: 700, color: p.ink)),
        if (subWidget != null)
          subWidget
        else if (sub != null)
          Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: font(13, color: p.inkMuted)),
      ],
    ),
    actions: [
      if (intro != null) IntroGate(module: intro, trailing: const SizedBox(width: 8), child: IntroButton(module: intro)),
      ...?actions,
      const SizedBox(width: 10),
    ],
  );
}

/// Seçim hapı: seçiliyse koyu dolgu (ink), değilse surface.
class PillChip extends StatelessWidget {
  const PillChip({super.key, required this.label, required this.selected, required this.onTap, this.color});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Seçili olmayan zemin (surface kart içinde surface2 verilir).
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? p.ink : (color ?? p.surface),
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Text(
              label,
              style: font(13.5, weight: selected ? 700 : 600, color: selected ? p.bg : p.ink),
            ),
          ),
        ),
      ),
    );
  }
}

/// Başlık + açıklama + anahtar satırı (ayar kartlarında).
class ToggleRow extends StatelessWidget {
  const ToggleRow({super.key, required this.title, this.sub, required this.value, required this.onChanged});
  final String title;
  final String? sub;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: font(15, weight: 700, color: p.ink)),
                  if (sub != null) Text(sub!, style: font(12.5, color: p.inkMuted)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}

/// Yuvarlak köşeli beyaz kart (tasarımlardaki 22 px'lik bölüm).
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.child, this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 14), this.margin = const EdgeInsets.fromLTRB(12, 0, 12, 10)});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) => Padding(
    padding: margin,
    child: SurfaceCard(padding: padding, radius: 22, child: child),
  );
}

/// Kırpmadan gösterilen kare: zemin üstünde kendi oranında (BoxFit.contain).
class ContainPhoto extends StatelessWidget {
  const ContainPhoto({super.key, required this.url, this.background, this.semanticLabel});
  final String? url;
  final Color? background;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: background ?? context.palette.surface2,
    child: url == null ? const SizedBox.expand() : NetPhoto(url: url!, fit: BoxFit.contain, semanticLabel: semanticLabel),
  );
}

/// Üst üste binen küçük avatarlar.
class AvatarStack extends StatelessWidget {
  const AvatarStack({super.key, required this.users, this.size = 30, this.max = 5});
  final List<UserCard> users;
  final double size;
  final int max;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final shown = users.take(max).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: size + 4,
      width: (size + 4) + (shown.length - 1) * (size - 6),
      child: Stack(
        children: [
          for (final (i, u) in shown.indexed)
            Positioned(
              left: i * (size - 6),
              child: Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(color: p.surface, shape: BoxShape.circle),
                child: Avatar(name: u.displayName, url: u.avatarUrl, size: size),
              ),
            ),
        ],
      ),
    );
  }
}
