// The focused pack of 1.4.8. Every expected figure is worked out by hand.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/product_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';

import 'core_test.dart' hide main;

Future<int?> priceOf(int product, int unit, String cur, String kind) async =>
    (await db.q1(
          'SELECT price FROM product_prices WHERE product_id=? AND unit_id=? AND currency_code=? AND kind=?',
          [product, unit, cur, kind],
        ))?['price']
        as int?;

/// The card saving a change of name only: what it loaded earlier is not sent.
Future<void> renameCard(int id, String name, List<PriceChange> prices) async {
  final p = (await db.q1('SELECT * FROM products WHERE id=?', [id]))!;
  final units = await db.q(
    'SELECT * FROM product_units WHERE product_id=? AND active=1',
    [id],
  );
  await sv.products.save(
    id: id,
    code: p['code'] as String,
    name: name,
    baseUnitId: p['base_unit_id'] as int,
    units: [
      for (final u in units)
        PUnit(
          u['unit_id'] as int,
          u['factor'] as int,
          u['can_buy'] == 1,
          u['can_sell'] == 1,
          confirmed: u['factor_confirmed'] == 1,
        ),
    ],
    prices: prices,
  );
}

PriceChange change(int? was, int? price, {String kind = 'wholesale'}) =>
    (product: gravel, unit: m3, cur: 'SYP', kind: kind, was: was, price: price);

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('01 prices are never lost between the card and the price table', () async {
    await sv.products.savePrices([change(null, d('140000'))]);
    // the card is opened here; then the table raises the price
    await sv.products.savePrices([change(d('140000'), d('150000'))]);
    await renameCard(gravel, 'مخلوطة', const []);
    expect(await priceOf(gravel, m3, 'SYP', 'wholesale'), d('150000'));
    // a stale edit of the same price is refused, not silently written
    await expectLater(
      renameCard(gravel, 'مخلوطة', [change(d('140000'), d('145000'))]),
      throwsA(isA<PriceConflict>()),
    );
    expect(await priceOf(gravel, m3, 'SYP', 'wholesale'), d('150000'));
    // and the refused save changed nothing else either
    await expectLater(
      renameCard(gravel, 'اسم لا يُحفظ', [change(d('1'), d('2'))]),
      throwsA(isA<PriceConflict>()),
    );
    expect(await db.scalarInt("SELECT COUNT(*) FROM products WHERE name='اسم لا يُحفظ'"), 0);
    // zero is a price, empty is none, negative is refused
    await sv.products.savePrices([change(null, 0, kind: 'retail')]);
    expect(await priceOf(gravel, m3, 'SYP', 'retail'), 0);
    await sv.products.savePrices([change(0, null, kind: 'retail')]);
    expect(await priceOf(gravel, m3, 'SYP', 'retail'), isNull);
    expect(await priceOf(gravel, m3, 'SYP', 'wholesale'), d('150000'));
    await expectLater(
      sv.products.savePrices([change(null, -1, kind: 'retail')]),
      throwsA(anything),
    );
    final log = await db.q(
      "SELECT old_data,new_data FROM audit_logs WHERE entity='product_price' ORDER BY id",
    );
    expect('${log[1]['old_data']}', contains('${d('140000')}'));
    expect('${log[1]['new_data']}', contains('${d('150000')}'));
  });

  test('02 where each price came from survives saving and correcting', () async {
    await sv.trading.saveAndPost(purchase(gravel, m3, '100', '5', contact: supp));
    ItemInput line(String? source, String price) => ItemInput(
      productId: gravel,
      unitId: m3,
      qty: d('1'),
      unitPrice: d(price),
      priceSource: source,
    );
    Future<List<Object?>> sources(int id) async => [
      for (final r in await db.q(
        'SELECT price_source FROM invoice_items WHERE invoice_id=? ORDER BY id',
        [id],
      ))
        r['price_source'],
    ];
    final items = [line('wholesale', '9'), line('manual', '8'), line(null, '7')];
    final id = await sv.trading.saveAndPost(sale(items, contact: cust));
    expect(await sources(id), ['wholesale', 'manual', null]);
    final again = await sv.trading.correctPosted(
      id,
      sale(items, contact: cust),
      'ملاحظة',
    );
    expect(await sources(again), ['wholesale', 'manual', null]);
  });

  test('03 below cost is judged after the discount', () {
    // cost 118,240 a metre; 120,000 less 5% is 114,000
    final cost = d('118240'), price = d('120000');
    final total = d('3000000'), discount = d('150000');
    expect(netPriceBelow(price, total, 0, cost), isFalse);
    expect(netPriceBelow(price, total, discount, cost), isTrue);
  });

  test('04 a cancellation today leaves the past as it was', () async {
    await sv.trading.saveAndPost(purchase(gravel, m3, '10', '5', contact: supp));
    final id = await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: gravel, unitId: m3, qty: d('2'), unitPrice: d('9')),
      ], contact: cust),
    );
    Future<int> debt(String until) => db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.contact_id=? AND e.date<=?',
      [cust, until],
    );
    final day = (await db.q1('SELECT date FROM invoices WHERE id=?', [id]))!['date'] as String;
    await sv.trading.cancel(id, 'خطأ');
    final today = DateTime.now().toIso8601String().substring(0, 10);
    expect(await debt(day), d('18'));
    expect(await debt(today), 0);
    await expectLater(sv.trading.cancel(id, 'مرة ثانية'), throwsA(anything));
    await expectLater(sv.trading.delete(id), throwsA(anything));
  });
}
