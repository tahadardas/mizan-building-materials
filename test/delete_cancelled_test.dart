// A cancelled document can still be deleted: its entry and the reversing one
// both go, so nothing is left in the trial balance's movement.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';

import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  Future<int> moved() => db.scalarInt(
    'SELECT COALESCE(SUM(debit_base),0) FROM journal_lines',
  );

  test('deleting a cancelled invoice and voucher removes the reversal', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '100', '10', paid: '1000', contact: supp),
    );
    final before = await moved();
    final sale1 = await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('5'), unitPrice: d('900')),
      ], contact: cust),
    );
    await sv.trading.cancel(sale1, 'خطأ بالسعر');
    final receipt = await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-05',
        cashboxId: usdBox,
        amount: d('50'),
        contactId: cust,
        debtCurrency: 'USD',
        debtAmount: d('50'),
      ),
    );
    await sv.treasury.cancel(receipt, 'خطأ');
    expect(await moved(), greaterThan(before));
    await sv.trading.delete(sale1);
    await sv.treasury.delete(receipt);
    expect(await moved(), before);
    await expectBalanced();
  });
}
