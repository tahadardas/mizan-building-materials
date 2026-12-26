// Editing, deleting and counting must not rewrite what the stock was on a
// past day, nor what something cost.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/inventory_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';

import 'core_test.dart';
import 'negative_edit_test.dart' show load, save, edit;

InvoiceInput out(String date, String qty, {String? notes}) => InvoiceInput(
  docType: 'sale',
  date: date,
  currency: 'USD',
  rate: r1,
  contactId: cust,
  notes: notes,
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('500')),
  ],
);

Future<int> cogs() => id(
  "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='5100'",
);

Future<int> count(String date, String actual) =>
    sv.inventory.postCount(date, {sand: (actual: d(actual), reason: 'جرد')});

void main() {
  setUp(setupDeleting);
  tearDown(() => db.close());

  test('an old sale cannot be grown from a later purchase', () async {
    await save(load('2026-02-01', '5', '100'));
    final s = await save(out('2026-02-02', '5'));
    await save(load('2026-02-10', '10', '300'));
    await expectLater(
      () => edit(s, out('2026-02-02', '12')),
      throwsA(isA<AppException>()),
    );
    expect(await stock(sand), d('10'));
  });

  test('editing only the notes of a sale keeps its cost', () async {
    await save(load('2026-02-01', '10', '100'));
    final s = await save(out('2026-02-02', '5'));
    await save(load('2026-02-02', '10', '300'));
    expect(await cogs(), d('500'));
    await edit(s, out('2026-02-02', '5', notes: 'ملاحظة'));
    expect(await cogs(), d('500'));
  });

  test('a count surplus of unknown cost is not booked at zero', () async {
    await expectLater(
      () => count('2026-02-01', '10'),
      throwsA(isA<NeedEstimatedCost>()),
    );
    await sv.inventory.postCount(
      '2026-02-01',
      {sand: (actual: d('10'), reason: 'جرد')},
      costs: {sand: d('7')},
    );
    expect((await sv.inventory.balance(sand)).value, d('70'));
  });

  test('counting away a shortage keeps the cost the sale carried', () async {
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: '2026-02-01',
        currency: 'USD',
        rate: r1,
        contactId: cust,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('5'),
            unitPrice: d('500'),
            estUnitCost: d('100'),
          ),
        ],
      ),
    );
    await count('2026-02-02', '0');
    expect(await cogs(), d('500'));
  });

  test('a count is not removed under a later one', () async {
    await save(load('2026-02-01', '10', '5'));
    final first = await count('2026-02-02', '8');
    await count('2026-02-03', '7');
    await expectLater(
      () => sv.inventory.deleteCount(first),
      throwsA(isA<AppException>()),
    );
  });

  test('a cancelled sale does not hold its purchase', () async {
    final p = await save(load('2026-02-01', '10', '5'));
    final s = await save(out('2026-02-02', '5'));
    await sv.trading.cancel(s, 'x');
    await sv.trading.cancel(p, 'x');
    expect(await stock(sand), 0);
  });

  test('a rounded unit cost does not refuse a sale', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '200000', '0.0002', paid: '0', contact: supp),
    );
    await db.upd('UPDATE stock_balances SET value_base=? WHERE product_id=?', [
      d('30'),
      sand,
    ]);
    await sv.inventory.move(
      productId: sand,
      date: '2026-12-24',
      type: 'sale',
      qtyBase: -d('199999'),
      sourceType: 'test',
      sourceId: 1,
    );
    expect((await sv.inventory.balance(sand)).value, greaterThanOrEqualTo(0));
  });
}
