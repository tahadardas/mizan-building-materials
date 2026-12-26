// What the invoice window must not carry over: an exchange rate of another day,
// or the balance of another customer.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/widgets/common.dart';
import 'package:mizan/core/widgets/fields.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';

import 'core_test.dart' hide main;
import 'support.dart';

void main() {
  testWidgets('date and customer changes drop what no longer holds', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(setup);
    late int draft, other;
    await t.runAsync(() async {
      await sv.currency.setRate('SYP', 100000, '2026-01-01');
      await sv.trading.saveAndPost(purchase(sand, m3, '10', '1', paid: '10'));
      // the first customer already owes 30
      await sv.trading.saveAndPost(
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('2'),
            unitPrice: d('15'),
          ),
        ], contact: cust),
      );
      other = await db.ins(
        "INSERT INTO contacts(code,name,is_customer) VALUES('C-9','زبون آخر',1)",
      );
      draft = await sv.trading.saveDraft(
        InvoiceInput(
          docType: 'sale',
          date: today(),
          currency: 'USD',
          rate: r1,
          contactId: cust,
          items: [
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
    String shown() => t
        .widgetList<Text>(find.byType(Text))
        .map((w) => (w.data ?? '').replaceAll(RegExp('[\u2066-\u2069]'), ''))
        .join('\n');
    expect(shown(), contains('الحالي 30.00 لنا'));

    final customer = t.widget<Picker>(
      find.byWidgetPredicate(
        (w) => w is Picker && w.label.startsWith('الزبون'),
      ),
    );
    customer.onChanged(customer.options.firstWhere((o) => o.id == other));
    await t.pump();
    expect(shown(), isNot(contains('30.00 لنا')), reason: 'stale balance');
    await settleUi(t);
    expect(shown(), contains('كزبون: الحالي لا يوجد رصيد'));

    final currency = t.widget<DD>(
      find.byWidgetPredicate((w) => w is DD && w.label == 'العملة'),
    );
    currency.onChanged('SYP');
    await settleUi(t);
    if (find.text('تأكيد').evaluate().isNotEmpty) {
      await t.tap(find.text('تأكيد').last);
    }
    await settleUi(t);
    TextField rate() => t.widget<TextField>(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.labelText ?? '').startsWith('سعر الصرف'),
      ),
    );
    expect(rate().controller!.text, isNotEmpty);
    // no rate was ever recorded this early: the newer one is not assumed
    final date = t.widget<DateF>(find.byType(DateF).first);
    date.ctl.text = '2020-01-01';
    date.onChanged!();
    await settleUi(t);
    expect(rate().controller!.text, isEmpty);
    expect(rate().decoration!.errorText, 'أدخل سعر هذا التاريخ');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });
}
