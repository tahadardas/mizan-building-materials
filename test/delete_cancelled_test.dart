// A posted or cancelled document is kept with its entries. Only when the
// center allows it can one be erased, and then entry and reversal both go.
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

  test('a cancelled document is kept unless deletion was allowed', () async {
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
    final kept = await moved();
    expect(kept, greaterThan(before));
    // by default nothing posted is erased, cancelled or not
    await expectLater(sv.trading.delete(sale1), throwsA(anything));
    await expectLater(sv.treasury.delete(receipt), throwsA(anything));
    expect(await moved(), kept);
    await sv.accounting.setSetting('allow_delete_posted', '1');
    await sv.trading.delete(sale1);
    await sv.treasury.delete(receipt);
    expect(await moved(), before);
    await expectBalanced();
  });
}
