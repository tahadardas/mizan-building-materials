// A document keeps the unit factor it was written with, and a unit taken off
// the card stays off.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/fixed.dart';

import 'core_test.dart';

void main() {
  setUp(setup);
  tearDown(() => db.close());

  InvoiceInput tons(String qty, {String? notes}) => InvoiceInput(
    docType: 'sale',
    date: '2026-02-02',
    currency: 'USD',
    rate: r1,
    contactId: cust,
    notes: notes,
    items: [
      ItemInput(productId: cement, unitId: ton, qty: d(qty), unitPrice: d('200')),
    ],
  );

  Future<int> sell() async {
    await db.upd('UPDATE product_units SET can_sell=1 WHERE product_id=?', [
      cement,
    ]);
    await sv.trading.saveAndPost(purchase(cement, ton, '10', '100', contact: supp));
    return sv.trading.saveAndPost(tons('1'));
  }

  Future<void> factorOf(String f, {int active = 1}) => db.upd(
    'UPDATE product_units SET factor=?, active=? WHERE product_id=? AND unit_id=?',
    [Fx.parse(f, Fx.fScale), active, cement, ton],
  );

  test('editing a sale after the factor changed keeps its quantity', () async {
    final s = await sell();
    final before = await stock(cement);
    await factorOf('25'); // 25 bags to the ton now, 20 when sold
    await sv.trading.correctPosted(s, tons('1', notes: 'x'), 'تعديل');
    expect(await stock(cement), before);
  });

  test('a document with a retired unit can still be corrected', () async {
    final s = await sell();
    await factorOf('20', active: 0);
    await sv.trading.correctPosted(s, tons('0.5'), 'تعديل');
    expect(await stock(cement), d('190'));
  });
}
