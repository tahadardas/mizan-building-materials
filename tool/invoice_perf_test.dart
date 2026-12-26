// flutter test tool/invoice_perf_test.dart : the cost of one keystroke in a
// 51-line invoice (debug build, test engine: compare runs, not the machine).
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/widgets/common.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';

import '../test/core_test.dart' hide main;
import '../test/support.dart';

void main() {
  testWidgets('keystroke in a 51-line invoice', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(setup);
    late int draft;
    await t.runAsync(() async {
      await sv.trading.saveAndPost(
        purchase(sand, m3, '1000', '1', paid: '1000'),
      );
      draft = await sv.trading.saveDraft(
        InvoiceInput(
          docType: 'sale',
          date: today(),
          currency: 'USD',
          rate: r1,
          contactId: cust,
          items: [
            for (var i = 0; i < 51; i++)
              ItemInput(
                productId: sand,
                unitId: m3,
                qty: d('1'),
                unitPrice: d('10'),
              ),
          ],
        ),
      );
    });
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildTheme(),
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showInvoiceDialog(ctx, 'sale', editId: draft),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await settleUi(t, limit: 3000);
    final qty = find.widgetWithText(TextField, 'الكمية').first;
    await t.tap(qty);
    await t.pump();
    Future<void> measure(String what, Future<void> Function(int i) act) async {
      final times = <int>[];
      for (var i = 0; i < 30; i++) {
        final watch = Stopwatch()..start();
        await act(i);
        times.add(watch.elapsedMicroseconds);
      }
      times.sort();
      debugPrint(
        '$what ms: median ${times[15] / 1000}, worst ${times.last / 1000}',
      );
    }

    await measure('keystroke', (i) async {
      await t.enterText(qty, '${i + 2}');
      await t.pump();
    });
    final dialog = t.element(find.byType(InvoiceDialog));
    await measure('rebuild dialog', (i) async {
      dialog.markNeedsBuild();
      await t.pump();
    });
    await measure('one field only', (i) async {
      t.widget<TextField>(qty).controller!.text = '${i + 3}';
      await t.pump();
    });
    debugPrint('text fields built: ${find.byType(TextField).evaluate().length}');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });
}
