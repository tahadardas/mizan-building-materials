// The button that saves an invoice and writes it to the truck's trips.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show settle, close;

void main() {
  testWidgets('one press saves the purchase and logs the trailer load', (
    t,
  ) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    late int draft;
    await t.runAsync(() async {
      await setup();
      draft = await sv.trading.saveDraft(
        InvoiceInput(
          docType: 'purchase',
          date: '2026-02-01',
          currency: 'USD',
          rate: r1,
          contactId: supp,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('3'),
              unitPrice: d('5'),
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
          builder: (x, ch) =>
              Directionality(textDirection: TextDirection.rtl, child: ch!),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () =>
                    showInvoiceDialog(ctx, 'purchase', editId: draft),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await settle(t);
    await t.ensureVisible(find.text('حفظ ورحّل للنقلات'));
    await t.tap(find.text('حفظ ورحّل للنقلات'));
    await settle(t);
    final log = await t.runAsync(
      () => db.q(
        "SELECT t.qty_actual q, e.name n FROM equipment_trips t JOIN equipment e ON e.id=t.equipment_id",
      ),
    );
    expect(log, hasLength(1));
    expect((log!.single['q'], log.single['n']), (d('3'), 'التريلا'));
    await close(t);
  });
}
