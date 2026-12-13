import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/widgets/common.dart' show fmtMoney;
import 'package:mizan/features/contacts/accounts_screen.dart';
import 'core_test.dart' hide main;

void main() {
  testWidgets('a later cancellation leaves the earlier period as it was', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await setup();
      await sv.accounting.setSetting('allow_negative_stock', '1');
      await sv.trading.saveAndPost(purchase(sand, m3, '50', '4', paid: '200'));
      final sale = await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: '2026-02-10',
          currency: 'USD',
          contactId: cust,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('10'),
              unitPrice: d('50'),
            ),
          ],
        ),
      );
      await sv.treasury.create(
        VoucherInput(
          type: 'receipt',
          date: '2026-02-20',
          cashboxId: await id(
            "SELECT id FROM cashboxes WHERE currency_code='USD'",
          ),
          amount: d('100'),
          contactId: cust,
          debtCurrency: 'USD',
          debtAmount: d('100'),
        ),
      );
      await sv.trading.cancel(sale, 'خطأ', reverseDate: '2026-03-05');
    });
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    c.read(statementTargetProvider.notifier).set(cust);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildTheme(),
          builder: (x, ch) =>
              Directionality(textDirection: TextDirection.rtl, child: ch!),
          home: const Scaffold(body: StatementView()),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> upTo(String date) async {
      await tester.enterText(find.widgetWithText(TextField, 'إلى'), date);
      await settle();
    }

    await settle();
    await upTo('2026-02-28');
    expect(find.textContaining(fmtMoney(d('400'), 'USD')), findsWidgets);
    expect(find.textContaining('عكس'), findsNothing);
    // once both sides of a cancellation are in the period they add to nothing:
    // neither is listed, and the balance is that of the receipt alone
    await upTo('2026-03-31');
    expect(find.textContaining('عكس'), findsNothing);
    expect(find.textContaining('فاتورة مبيعات'), findsNothing);
    expect(
      find.textContaining('${fmtMoney(d('100'), 'USD')} USD (له علينا)'),
      findsOneWidget,
    );
    // the history is still there for whoever asks for it
    await tester.tap(find.text('خيارات الكشف'));
    await settle();
    await tester.tap(find.text('إظهار الحركات الملغاة'));
    await settle();
    await tester.tap(find.text('تم'));
    await settle();
    expect(find.textContaining('عكس'), findsWidgets);
    expect(find.textContaining(fmtMoney(d('100'), 'USD')), findsWidgets);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
