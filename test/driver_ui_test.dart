// The driver's fields on a purchase invoice brought by the center's truck.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'core_test.dart' hide main;
import 'fast_entry_test.dart' show field, chord;
import 'ui_audit_test.dart' show settle, close;

void main() {
  testWidgets('a new driver is added by name and owed his trips', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    late int invoice;
    await t.runAsync(() async {
      await setup();
      final truck = await db.ins(
        "INSERT INTO equipment(code,name,driver) VALUES('T1','تريلا 1','')",
      );
      invoice = await sv.trading.saveDraft(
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
          freightMode: 'own',
          freightEquipmentId: truck,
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
                    showInvoiceDialog(ctx, 'purchase', editId: invoice),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await settle(t);
    await t.ensureVisible(find.text('سائق جديد'));
    await t.tap(find.text('سائق جديد'));
    await settle(t);
    await t.enterText(field('اسم السائق'), 'أبو أحمد');
    await t.tap(find.text('إضافة'));
    await settle(t);
    await t.enterText(field('المنطقة'), 'عدرا الصناعية');
    await t.enterText(field('عدد النقلات'), '4');
    await t.enterText(field('أجرة النقلة'), '10');
    await settle(t);
    expect(find.textContaining('للسائق: 40'), findsOneWidget);
    await chord(t);
    await settle(t);
    // no trip was recorded for this load: said, and saved on request
    expect(find.textContaining('دون أي نقلة'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'احفظ'));
    await settle(t);
    final owed = await t.runAsync(
      () => id(
        "SELECT COALESCE(SUM(l.credit_orig),0) FROM journal_lines l JOIN employees e ON e.id=l.employee_id WHERE e.name='أبو أحمد'",
      ),
    );
    expect(owed, d('40'));
    await close(t);
  });
}
