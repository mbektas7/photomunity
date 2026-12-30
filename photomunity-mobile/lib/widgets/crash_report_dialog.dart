import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../core/l10n.dart';
import '../core/theme.dart';
import 'common.dart';

/// Açılış yönlendirmesi bitince hata kaydını gösterir; hiçbir yere gönderilmez, yalnızca kopyalanabilir.
Future<void> showCrashReport(GoRouter router, String report) async {
  for (var i = 0; i < 40; i++) {
    final path = router.routerDelegate.currentConfiguration.uri.path;
    if (path.isNotEmpty && path != '/splash') break;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  final context = router.routerDelegate.navigatorKey.currentContext;
  if (context == null || !context.mounted) return;
  await showDialog<void>(context: context, builder: (_) => CrashReportDialog(report: report));
}

class CrashReportDialog extends StatelessWidget {
  const CrashReportDialog({super.key, required this.report});
  final String report;

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    return AlertDialog(
      title: Text(t('crash.title')),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t('crash.body')),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                child: SelectableText(report, style: TextStyle(fontSize: 11, height: 1.4, color: p.inkMuted)),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t('crash.close'))),
        FilledButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: report));
            if (context.mounted) toast(context, t('crash.copied'));
          },
          child: Text(t('crash.copy')),
        ),
      ],
    );
  }
}
