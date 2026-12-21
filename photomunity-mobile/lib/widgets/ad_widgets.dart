import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';

/// Akış içi reklam (300×250). Pro kullanıcıya, izin yoksa ya da reklam yüklenemezse hiç yer kaplamaz.
/// Bilinçli olarak yalnızca akışta ve rehberde kullanılır; fotoğraf detayı, mesajlar, AR ve oylama reklamsızdır.
class InlineAd extends ConsumerStatefulWidget {
  const InlineAd({super.key});

  @override
  ConsumerState<InlineAd> createState() => _InlineAdState();
}

class _InlineAdState extends ConsumerState<InlineAd> {
  // 1.0 reklamsız; AdMob SDK'sı bağlı değil (bkz. AdsService).
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class ProBadge extends StatelessWidget {
  const ProBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: p.accent,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        'PRO',
        style: font(10, weight: 700, spacing: 0.6, color: p.accentInk),
      ),
    );
  }
}
