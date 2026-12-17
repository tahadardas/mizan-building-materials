// Findings of the newcomer walkthrough of "create a sales invoice".
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show settle, close;

Finder field(String start) => find.byWidgetPredicate(
  (w) => w is TextField && (w.decoration?.labelText ?? '').startsWith(start),
);

void main() {
  testWidgets('the invoice window leads a newcomer through', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      await setup();
      await sv.accounting.setSetting('allow_negative_stock', '1');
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
                onPressed: () => showInvoiceDialog(ctx, 'sale'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await settle(t);
    // فاتورة is feminine
    expect(find.textContaining('فاتورة مبيعات جديدة'), findsOneWidget);

    // an unknown customer says how to go on
    await t.enterText(field('الزبون'), 'غير موجود');
    await settle(t);
    expect(find.textContaining('امسحه للبيع النقدي'), findsOneWidget);
    await t.enterText(field('الزبون'), '');
    await settle(t);

    // after the product comes the quantity, not the price
    await t.tap(field('المادة'));
    await t.enterText(field('المادة'), 'الرمل');
    await settle(t);
    await t.testTextInput.receiveAction(TextInputAction.next);
    await settle(t);
    final focused = FocusManager.instance.primaryFocus!.context!
        .findAncestorWidgetOfExactType<TextField>();
    expect(focused?.decoration?.labelText, 'الكمية');

    // a cash sale takes the whole amount in one press
    await t.enterText(field('الكمية'), '3');
    await t.enterText(field('السعر'), '15');
    await settle(t);
    await t.tap(find.text('كامل المبلغ'));
    await settle(t);
    expect(t.widget<TextField>(field('المقبوض')).controller!.text, '45');
    await close(t);
  });
}
