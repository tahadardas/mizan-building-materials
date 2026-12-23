// What the center is owed in the market and what it owes, customers and
// suppliers apart.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/receivables.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell;

void main() {
  test('totals split by side, an advance counting against us', () async {
    await setup();
    await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '5', paid: '0', contact: supp),
    );
    await sv.trading.saveAndPost(sell('2', '2026-02-02'));
    var all = await duesOf(db);
    expect(all.customers.single.ours, greaterThan(0));
    expect(all.suppliers.single.theirs, d('50'));
    expect(all.ours['USD'], all.customers.single.ours);
    expect(all.theirs['USD'], d('50'));

    // paying the supplier more than the debt: they now owe us the rest
    await sv.treasury.create(
      VoucherInput(
        type: 'payment',
        date: '2026-02-03',
        cashboxId: usdBox,
        amount: d('70'),
        rate: r1,
        contactId: supp,
        debtCurrency: 'USD',
        debtAmount: d('70'),
        prepayment: true,
      ),
    );
    all = await duesOf(db);
    expect(all.suppliers.single.ours, d('20'));
    expect(all.theirs['USD'], isNull);
  });
}
