// A box that was already short does not stop an edit that leaves it as it was.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'core_test.dart' hide main;

import 'negative_edit_test.dart' show load;

InvoiceInput bill(String qty, {String paid = '0'}) => InvoiceInput(
  docType: 'purchase',
  date: '2026-02-02',
  currency: 'USD',
  rate: r1,
  contactId: supp,
  cashboxId: usdBox,
  paid: d(paid),
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('8')),
  ],
);

void main() {
  late int bought;
  setUp(() async {
    await setup();
    bought = await sv.trading.saveAndPost(load('2026-02-02', '10', '8'));
    // spent from an empty box while there were no limits
    await sv.treasury.create(
      VoucherInput(
        type: 'drawing',
        date: '2026-02-03',
        cashboxId: usdBox,
        amount: d('15000'),
        rate: r1,
      ),
    );
    await sv.accounting.setSetting('strict_limits', '1');
  });
  tearDown(() => db.close());

  test('a purchase that pays nothing can still be edited', () async {
    await sv.trading.correctPosted(
      bought,
      bill('12'),
      'تعديل',
    );
    expect(await stock(sand), d('12'));
    await expectBalanced();
  });

  test('an edit that keeps the same payment is allowed', () async {
    await sv.accounting.setSetting('strict_limits', '0');
    final paid = await sv.trading.saveAndPost(bill('1', paid: '8'));
    await sv.accounting.setSetting('strict_limits', '1');
    await sv.trading.correctPosted(paid, bill('2', paid: '8'), 'تعديل');
    expect(await cash(usdBox), d('-5008'));
    await expectBalanced();
  });

  test('taking more out of the short box is still refused', () async {
    final paid = bill('10', paid: '20');
    await expectLater(
      sv.trading.correctPosted(bought, paid, 'دفع'),
      throwsA(predicate((e) => '$e'.contains('السياسات'))),
    );
    expect(await cash(usdBox), d('-5000'));
  });
}
