// Zoom re-lays the program out; nothing essential leaves the screen.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/shell.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/app/view_prefs.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';

import 'core_test.dart' hide main;
import 'support.dart';

void main() {
  setUp(setup);
  tearDown(() => viewPrefs.value = const ViewPrefs());

  testWidgets(
    'keys zoom, the choice is kept per user, buttons stay reachable',
    (t) async {
      t.view.physicalSize = const Size(1366, 768);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final c = ProviderContainer(
        overrides: [servicesProvider.overrideWithValue(sv)],
      );
      c.read(sessionProvider.notifier).set(sv.session);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: buildTheme(),
            builder: (x, ch) => Directionality(
              textDirection: TextDirection.rtl,
              child: ZoomScope(child: ch!),
            ),
            home: const Shell(),
          ),
        ),
      );
      await settleUi(t);

      Future<void> ctrl(PhysicalKeyboardKey p, LogicalKeyboardKey l) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(l, physicalKey: p);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settleUi(t);
      }

      for (var i = 0; i < 8; i++) {
        await ctrl(PhysicalKeyboardKey.equal, LogicalKeyboardKey.equal);
      }
      // a 1366×768 screen holds 150% at most; the status bar says so
      expect(find.text('150%'), findsOneWidget);
      expect(
        await sv.accounting.setting('ui_zoom:${sv.session!.userId}'),
        isNotEmpty,
      );

      final ctx = t.element(find.byType(Shell));
      showInvoiceDialog(ctx, 'sale');
      await settleUi(t);
      for (final label in ['حفظ وترحيل', 'إغلاق']) {
        final at = t.getRect(find.textContaining(label).first);
        expect(
          const Rect.fromLTWH(0, 0, 1366, 768).contains(at.center),
          isTrue,
          reason: '$label at $at',
        );
      }
      expect(t.takeException(), isNull);
      await t.tap(find.textContaining('إغلاق').first);
      await settleUi(t);

      await ctrl(PhysicalKeyboardKey.digit0, LogicalKeyboardKey.digit0);
      expect(find.text('100%'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 10));
    },
  );
}
