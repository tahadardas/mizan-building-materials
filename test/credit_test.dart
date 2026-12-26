import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/credit.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;

Future<int> onCredit(String qty, {String date = '2026-02-02'}) =>
    sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: date,
        currency: 'USD',
        contactId: cust,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d(qty),
            unitPrice: d('15'),
          ),
        ],
      ),
    );

void main() {
  setUp(() async {
    await setup();
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '5', contact: supp));
  });
  tearDown(() => db.close());

  test('a sale over the ceiling is refused and nothing is kept', () async {
    await db.upd('UPDATE contacts SET credit_limit=? WHERE id=?', [
      d('200'),
      cust,
    ]);
    await onCredit('10'); // 150
    final before = await stock(sand);
    await expectLater(onCredit('10'), throwsA(anything));
    expect(await stock(sand), before);
    await onCredit('3'); // 195
    await expectBalanced();
  });

  test('only what is older than the term is late', () async {
    await db.upd('UPDATE contacts SET credit_days=30 WHERE id=?', [cust]);
    await onCredit('10', date: '2026-02-02');
    await onCredit('2', date: '2026-03-20');
    final doc = await sv.accounting.overdue('2026-03-25');
    expect(doc.rows.single.last, '150.00');
    expect((await sv.accounting.overdue('2026-02-20')).rows, isEmpty);
  });

  test('the confirmation states what is owed', () async {
    await onCredit('10');
    final doc = await sv.accounting.balanceConfirmation(cust, '2026-12-31');
    expect(doc.rows.single, ['USD', '150.00', 'لنا بذمتكم']);
  });
}
