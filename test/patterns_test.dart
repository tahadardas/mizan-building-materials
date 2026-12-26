// Invoice patterns and the screen that manages them.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/templates.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'package:mizan/features/settings/templates_tab.dart';
import 'core_test.dart' hide main;
import 'fast_entry_test.dart' show open, field, pick, chord;
import 'ui_audit_test.dart' show settle, close;

void main() {
  testWidgets('a cash pattern fills the invoice and pays it all', (t) async {
    await open(t, (c) async {
      await Templates.invoices(sv.accounting).save('نقدي', {
        'type': 'sale',
        'currency': 'USD',
        'box': usdBox,
        'contact': cust,
        'cash': true,
        'transport': 'none',
        'desc': 'بيع الرصيف',
      });
      return showInvoiceDialog(c, 'sale');
    });
    await t.tap(find.widgetWithText(ActionChip, 'نقدي'));
    await settle(t);
    await pick(t, field('المادة'), 'الرمل');
    await t.enterText(field('الكمية'), '2');
    await t.enterText(field('السعر'), '15');
    await settle(t);
    await chord(t);
    final row = await t.runAsync(
      () => db.q1(
        "SELECT paid,total,contact_id,notes FROM invoices WHERE doc_type='sale' AND status='posted'",
      ),
    );
    expect(row!['paid'], d('30'));
    expect(row['total'], d('30'));
    expect(row['contact_id'], cust);
    expect(row['notes'], 'بيع الرصيف');
    await close(t);
  });

  testWidgets('a pattern is added, renamed and deleted on its screen', (
    t,
  ) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(setup);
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
          home: const Scaffold(body: TemplatesTab()),
        ),
      ),
    );
    await settle(t);
    await t.tap(find.text('نمط فاتورة'));
    await settle(t);
    await t.enterText(field('اسم النمط'), 'جملة');
    await t.tap(find.text('حفظ النمط'));
    await settle(t);
    expect(find.text('جملة'), findsOneWidget);

    await t.tap(find.byTooltip('تعديل'));
    await settle(t);
    await t.enterText(field('اسم النمط'), 'جملة كبيرة');
    await t.tap(find.text('حفظ النمط'));
    await settle(t);
    expect(find.text('جملة كبيرة'), findsOneWidget);
    expect(find.text('جملة'), findsNothing);

    await t.tap(find.byTooltip('حذف'));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'حذف'));
    await settle(t);
    expect(find.text('لا أنماط بعد'), findsNWidgets(2));
    await close(t);
  });
}
