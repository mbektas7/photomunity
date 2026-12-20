// Yeni şikâyet bildirimi (yalnız yöneticilere) web yönetim panelini açar; şikâyet metinleri iki dilde tanımlı.
import 'package:flutter_test/flutter_test.dart';
import 'package:photomunity/core/l10n.dart';
import 'package:photomunity/core/models.dart';
import 'package:flutter/widgets.dart';

void main() {
  test('report_new tarayıcıda yönetim paneline gider', () {
    final route = routeFor({'type': 'report_new', 'report_id': 'r1', 'target_type': 'photo'});
    expect(route, '$webRoutePrefix/admin/reports');
    expect(routeFor({'event_id': 'e1'}, type: 'event_new'), '/events/e1');
  });

  test('yeni şikâyet metinleri TR/EN', () {
    for (final code in ['tr', 'en']) {
      final t = L10n(Locale(code));
      for (final k in ['report.button_community', 'report.button_group', 'report.button_critique', 'report.button_event',
          'legal.support', 'settings.push.report_new']) {
        expect(t(k), isNot(k), reason: '$code $k');
      }
    }
  });
}
