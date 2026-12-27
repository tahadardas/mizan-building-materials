// Closing a debt with no money moving.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/settlement.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;

/// The customer owes 150 for goods; the same party is then owed 80.
Future<int> debts() async {
  await db.upd('UPDATE contacts SET is_supplier=1 WHERE id=?', [cust]);
  await sv.trading.saveAndPost(purchase(sand, m3, '10', '8', contact: cust));
  await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: '2026-02-02',
      currency: 'USD',
      contactId: cust,
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
        ),
      ],
    ),
  );
  return cust;
}

Future<int> settle(Settle kind, String amount) => sv.settlement.create(
  kind: kind,
  date: '2026-02-10',
  contactId: cust,
  currency: 'USD',
  amount: d(amount),
);

Future<(int, int)> owed() async => (
  await sv.settlement.owed('1200', cust, 'USD'),
  await sv.settlement.owed('2100', cust, 'USD'),
);

void main() {
  setUp(setupDeleting);
  tearDown(() => db.close());

  test('a set-off lowers both debts and touches no cashbox', () async {
    await debts();
    final before = await cash(usdBox);
    await settle(Settle.offset, '80');
    expect(await owed(), (d('70'), 0));
    expect(await cash(usdBox), before);
    await expectBalanced();
  });

  test('forgiving and writing off are expenses of their own', () async {
    await debts();
    await settle(Settle.allowance, '20');
    await settle(Settle.badDebt, '30');
    expect(await owed(), (d('100'), d('80')));
    final s = await sv.partners.statement('2026-02-01', '2026-02-28');
    expect(s.beforeLevies, d('70') - d('50'));
    await expectBalanced();
  });

  test('a supplier discount is earned', () async {
    await debts();
    await settle(Settle.supplierDiscount, '10');
    expect((await owed()).$2, d('70'));
    await expectBalanced();
  });

  test('never more than what is owed', () async {
    await debts();
    await expectLater(settle(Settle.offset, '81'), throwsA(anything));
    await expectLater(settle(Settle.allowance, '151'), throwsA(anything));
    expect(await owed(), (d('150'), d('80')));
  });

  test('editing keeps the number, deleting restores the debt', () async {
    await debts();
    final id = await settle(Settle.allowance, '20');
    final next = await sv.settlement.replace(
      id,
      () => sv.treasury.cancel(
        id,
        'تعديل',
        reverseDate: '2026-02-10',
        checkCash: false,
      ),
      () => settle(Settle.allowance, '5'), reason: 'تصحيح');
    expect((await owed()).$1, d('145'));
    await sv.treasury.delete(next);
    expect((await owed()).$1, d('150'));
    await expectBalanced();
  });
}
