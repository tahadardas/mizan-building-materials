import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/accounting/inventory_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/fixed.dart';
import 'core_test.dart' hide main;

Future<int> buy(
  int p,
  int unit,
  String q,
  String price, {
  String date = '2026-02-01',
  String freight = '0',
}) => sv.trading.saveAndPost(
  InvoiceInput(
    docType: 'purchase',
    date: date,
    currency: 'USD',
    cashboxId: usdBox,
    paid: Fx.mulDiv(d(q), d(price), 10000),
    items: [
      ItemInput(productId: p, unitId: unit, qty: d(q), unitPrice: d(price)),
    ],
  ),
);

Future<int> sell(
  int p,
  int unit,
  String q,
  String price, {
  String date = '2026-02-02',
  List<ItemInput>? extra,
}) => sv.trading.saveAndPost(
  InvoiceInput(
    docType: 'sale',
    date: date,
    currency: 'USD',
    cashboxId: usdBox,
    paid:
        Fx.mulDiv(d(q), d(price), 10000) +
        (extra ?? []).fold<int>(
          0,
          (a, e) => a + Fx.mulDiv(e.qty, e.unitPrice, 10000),
        ),
    items: [
      ItemInput(productId: p, unitId: unit, qty: d(q), unitPrice: d(price)),
      ...?extra,
    ],
  ),
);

Future<int> bal(String code) async =>
    (await db.q1(
          'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
          [code],
        ))!['b']
        as int;

Future<int> sv_(int p) async =>
    (await db.q1(
          'SELECT COALESCE(value_base,0) v FROM stock_balances WHERE product_id=?',
          [p],
        ))?['v']
        as int? ??
    0;

/// N23/N24: stock value == ledger 1100, cache == movements, no zero-qty residue.
Future<void> integrity() async {
  expect(await sv.inventory.verifyBalances(), isEmpty);
  final total =
      (await db.q1(
            'SELECT COALESCE(SUM(value_base),0) v FROM stock_balances',
          ))!['v']
          as int;
  expect(total, await bal('1100'), reason: 'stock value == account 1100');
  for (final r in await db.q(
    'SELECT product_id,qty,value_base FROM stock_balances',
  )) {
    if (r['qty'] == 0)
      expect(r['value_base'], 0, reason: 'zero qty => zero value');
    if ((r['qty'] as int) > 0)
      expect(r['value_base'] as int, greaterThanOrEqualTo(0));
  }
  await expectBalanced();
  final bad = (await sv.integrity.run())
      .where((x) => !x.ok)
      .map((x) => '${x.title}: ${x.details}')
      .toList();
  expect(bad, isEmpty);
}

void main() {
  setUp(setup);
  tearDown(() => db.close());
  Future<void> allowNeg() =>
      sv.accounting.setSetting('allow_negative_stock', '1');

  test('N01 blocked when setting off', () async {
    await buy(sand, m3, '10', '5');
    await expectLater(
      () => sell(sand, m3, '15', '9'),
      throwsA(isA<AppException>()),
    );
    await integrity();
  });

  test('N02/N03 allowed when on; layer is recorded', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9');
    expect(await stock(sand), d('-5'));
    expect(await sv_(sand), -d('25'));
    final l = (await db.q('SELECT * FROM negative_stock_layers'))..length;
    expect(l.length, 1);
    expect(l.first['remaining_negative_qty'], d('5'));
    expect(l.first['remaining_provisional_cost'], d('25'));
    expect(await bal('5100'), d('75'));
    await integrity();
  });

  test('N02b: user without stock.sell_negative cannot oversell', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    final admin = sv.session;
    sv.session = await sv.auth.loadSession(
      await sv.auth.createUser(
        'sel',
        'بائع',
        'Str0ng-pass!2',
        await id("SELECT id FROM roles WHERE name='البائع'"),
        by: admin,
      ),
    );
    await expectLater(
      () => sell(sand, m3, '15', '9'),
      throwsA(isA<Exception>()),
    );
    sv.session = admin;
  });

  test('N04 no prior cost needs an authorized estimate', () async {
    await allowNeg();
    await expectLater(
      () => sell(gravel, m3, '2', '9'),
      throwsA(isA<NeedEstimatedCost>()),
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: '2026-02-02',
        currency: 'USD',
        cashboxId: usdBox,
        paid: d('18'),
        items: [
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('2'),
            unitPrice: d('9'),
            estUnitCost: d('3'),
          ),
        ],
      ),
    );
    expect(await sv_(gravel), -d('6'));
    expect(
      (await db.q1('SELECT cost_source s FROM negative_stock_layers'))!['s'],
      'estimated',
    );
    await integrity();
  });

  test('N05 later purchase at the same cost', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9');
    await buy(sand, m3, '5', '5', date: '2026-02-03');
    expect(await stock(sand), 0);
    expect(await sv_(sand), 0);
    expect(await bal('5100'), d('75'));
    await integrity();
  });

  test('N06 later purchase at a higher cost (spec example)', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9');
    await buy(sand, m3, '5', '8', date: '2026-02-03');
    expect(await stock(sand), 0);
    expect(await sv_(sand), 0);
    expect(await bal('5100'), d('90')); // 50 + 25 + 15
    expect(
      (await db.q1("SELECT status s FROM negative_stock_layers"))!['s'],
      'settled',
    );
    await integrity();
  });

  test('N07 later purchase at a lower cost', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9');
    await buy(sand, m3, '5', '3', date: '2026-02-03');
    expect(await bal('5100'), d('65'));
    expect(await sv_(sand), 0);
    await integrity();
  });

  test('N08 partial purchase covers part of the negative', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9');
    await buy(sand, m3, '2', '8', date: '2026-02-03');
    expect(await stock(sand), -d('3'));
    expect(await sv_(sand), -d('15'));
    expect(await bal('5100'), d('81')); // 75 + 6
    final l = await db.q1('SELECT * FROM negative_stock_layers');
    expect(l!['remaining_negative_qty'], d('3'));
    expect(l['remaining_provisional_cost'], d('15'));
    expect(l['status'], 'partial');
    await integrity();
  });

  test('N09 one purchase covers several negative sales (FIFO)', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9'); // -5
    await sell(sand, m3, '3', '9', date: '2026-02-03'); // -8
    await buy(sand, m3, '10', '8', date: '2026-02-04');
    expect(await stock(sand), d('2'));
    expect(await sv_(sand), d('16'));
    expect(await bal('5100'), d('50') + d('40') + d('24'));
    await integrity();
  });

  test('N10 purchase larger than the negative', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9');
    await buy(sand, m3, '10', '8', date: '2026-02-03');
    expect(await stock(sand), d('5'));
    expect(await sv_(sand), d('40'));
    expect(await sv.inventory.avgCost(sand), d('8'));
    await integrity();
  });

  test('N11/N12 two products and two lines of one product', () async {
    await buy(sand, m3, '10', '5');
    await buy(gravel, m3, '4', '10');
    await allowNeg();
    await sell(
      sand,
      m3,
      '12',
      '9',
      extra: [
        ItemInput(productId: sand, unitId: m3, qty: d('3'), unitPrice: d('9')),
        ItemInput(
          productId: gravel,
          unitId: m3,
          qty: d('6'),
          unitPrice: d('20'),
        ),
      ],
    );
    expect(await stock(sand), -d('5'));
    expect(await stock(gravel), -d('2'));
    expect(await db.scalarInt('SELECT COUNT(*) FROM negative_stock_layers'), 3);
    await buy(sand, m3, '5', '6', date: '2026-02-03');
    await buy(gravel, m3, '2', '12', date: '2026-02-03');
    expect(await stock(sand), 0);
    expect(await sv_(sand), 0);
    expect(await sv_(gravel), 0);
    expect(
      await bal('5100'),
      d('50') + d('25') + d('5') + d('40') + d('20') + d('4'),
    );
    await integrity();
  });

  test('N13 sale return before settlement cancels the open layer', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    final inv = await sell(sand, m3, '15', '9');
    final item =
        (await db.q1('SELECT id FROM invoice_items WHERE invoice_id=?', [
              inv,
            ]))!['id']
            as int;
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-03',
        currency: 'USD',
        cashboxId: usdBox,
        paid: d('135'),
        originalInvoiceId: inv,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('15'),
            unitPrice: d('9'),
            originalItemId: item,
          ),
        ],
      ),
    );
    expect(await stock(sand), d('10'));
    expect(await sv_(sand), d('50'));
    expect(
      (await db.q1('SELECT status s FROM negative_stock_layers'))!['s'],
      'cancelled',
    );
    expect(await bal('5100'), 0);
    await integrity();
  });

  test('N14/N15 sale return after settlement uses the corrected cost', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    final inv = await sell(sand, m3, '15', '9');
    await buy(
      sand,
      m3,
      '5',
      '8',
      date: '2026-02-03',
    ); // actual total cost of the sale = 90
    final item =
        (await db.q1('SELECT id FROM invoice_items WHERE invoice_id=?', [
              inv,
            ]))!['id']
            as int;
    expect(
      (await db.q1(
        'SELECT cost_value+(SELECT COALESCE(SUM(amount),0) FROM cost_adjustments WHERE invoice_item_id=?) c FROM invoice_items WHERE id=?',
        [item, item],
      ))!['c'],
      d('90'),
    ); // original 75 kept + separate 15 adjustment
    expect(
      (await db.q1('SELECT cost_value c FROM invoice_items WHERE id=?', [
        item,
      ]))!['c'],
      d('75'),
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-04',
        currency: 'USD',
        cashboxId: usdBox,
        paid: d('45'),
        originalInvoiceId: inv,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('5'),
            unitPrice: d('9'),
            originalItemId: item,
          ),
        ],
      ),
    );
    expect(await stock(sand), d('5'));
    expect(await sv_(sand), d('30')); // 5/15 of 90
    await integrity();
  });

  test('N16 ton of cement settles a negative in bags', () async {
    await buy(cement, bag, '20', '5');
    await allowNeg();
    await sell(cement, bag, '30', '8');
    expect(await stock(cement), -d('10'));
    await buy(cement, ton, '1', '120', date: '2026-02-03'); // 20 bags at 6
    expect(await stock(cement), d('10'));
    expect(await sv_(cement), d('60'));
    await integrity();
  });

  test(
    'N19/N20 purchase that settled a negative cannot be cancelled',
    () async {
      await buy(sand, m3, '10', '5');
      await allowNeg();
      await sell(sand, m3, '15', '9');
      final p2 = await buy(sand, m3, '5', '8', date: '2026-02-03');
      await expectLater(
        () => sv.trading.cancel(p2, 'x'),
        throwsA(isA<AppException>()),
      );
      await integrity();
    },
  );

  test('N19b: untouched negative sale can be cancelled', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    final s = await sell(sand, m3, '15', '9');
    await sv.trading.cancel(s, 'x');
    expect(await stock(sand), d('10'));
    expect(await sv_(sand), d('50'));
    await integrity();
  });

  test('N22 failure rolls everything back', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    // gravel has no cost -> NeedEstimatedCost after the sand line was already processed
    await expectLater(
      () => sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: '2026-02-02',
          currency: 'USD',
          cashboxId: usdBox,
          paid: d('999'),
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('15'),
              unitPrice: d('9'),
            ),
            ItemInput(
              productId: gravel,
              unitId: m3,
              qty: d('2'),
              unitPrice: d('9'),
            ),
          ],
        ),
      ),
      throwsA(isA<AppException>()),
    );
    expect(await stock(sand), d('10'));
    expect(await db.scalarInt('SELECT COUNT(*) FROM negative_stock_layers'), 0);
    await integrity();
  });

  test(
    'N25 product profit uses the corrected cost, discounts and returns',
    () async {
      await buy(sand, m3, '10', '5');
      await allowNeg();
      final inv = await sell(sand, m3, '15', '9');
      var r = (await sv.profit.byProduct(
        from: '2026-01-01',
        to: '2026-12-31',
        productId: sand,
      )).first;
      expect(r['rev'], d('135'));
      expect(r['cost'], d('75'));
      expect(r['provisional'], true);
      await buy(sand, m3, '5', '8', date: '2026-02-03');
      r = (await sv.profit.byProduct(
        from: '2026-01-01',
        to: '2026-12-31',
        productId: sand,
      )).first;
      expect(r['cost'], d('90'));
      expect(r['profit'], d('45'));
      expect(r['provisional'], false);
      final item =
          (await db.q1('SELECT id FROM invoice_items WHERE invoice_id=?', [
                inv,
              ]))!['id']
              as int;
      await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale_return',
          date: '2026-02-04',
          currency: 'USD',
          cashboxId: usdBox,
          paid: d('45'),
          originalInvoiceId: inv,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('5'),
              unitPrice: d('9'),
              originalItemId: item,
            ),
          ],
        ),
      );
      r = (await sv.profit.byProduct(
        from: '2026-01-01',
        to: '2026-12-31',
        productId: sand,
      )).first;
      expect(r['rev'], d('90'));
      expect(r['cost'], d('60'));
      expect(r['profit'], d('30'));
    },
  );

  Future<int> ret(int inv0, int item, String q, String price, String date) =>
      sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale_return',
          date: date,
          currency: 'USD',
          cashboxId: usdBox,
          paid: Fx.mulDiv(d(q), d(price), 10000),
          originalInvoiceId: inv0,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d(q),
              unitPrice: d(price),
              originalItemId: item,
            ),
          ],
        ),
      );

  test(
    'A08 B04: return of customer 1 covers customer 2 negative layer',
    () async {
      await buy(sand, m3, '10', '5');
      await allowNeg();
      final i1 = await sell(sand, m3, '10', '9', date: '2026-02-02');
      await sell(sand, m3, '5', '9', date: '2026-02-03');
      expect(await stock(sand), -d('5'));
      final item = await id('SELECT id FROM invoice_items WHERE invoice_id=?', [
        i1,
      ]);
      await ret(i1, item, '5', '9', '2026-02-04');
      expect(await stock(sand), 0);
      expect(await sv.negative.openQty(sand), 0);
      expect(await sv_(sand), 0);
      await integrity();
    },
  );

  test('A10 B04: cancelling a return restores the layer', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '10', '9', date: '2026-02-02');
    final i2 = await sell(sand, m3, '5', '9', date: '2026-02-03');
    final item = await id('SELECT id FROM invoice_items WHERE invoice_id=?', [
      i2,
    ]);
    final r = await ret(i2, item, '3', '9', '2026-02-04');
    expect(await sv.negative.openQty(sand), d('2'));
    await sv.trading.cancel(r, 'test');
    expect(await sv.negative.openQty(sand), d('5'));
    expect(await stock(sand), -d('5'));
    await integrity();
  });

  test('A11 B05: count gain covers a negative layer', () async {
    await buy(sand, m3, '10', '5');
    await allowNeg();
    await sell(sand, m3, '15', '9', date: '2026-02-02');
    await sv.inventory.postCount('2026-02-03', {
      sand: (actual: 0, reason: 'جرد'),
    });
    expect(await stock(sand), 0);
    expect(await sv.negative.openQty(sand), 0);
    await integrity();
  });

  test(
    'C03/C04 B08: later settlement does not change the closed month; analytic profit does',
    () async {
      await buy(sand, m3, '10', '5', date: '2026-12-01');
      await allowNeg();
      await sell(sand, m3, '15', '9', date: '2026-12-10');
      await buy(sand, m3, '5', '9', date: '2027-01-05'); // prov 25 -> actual 45
      Future<DRow> r(String f, String t, bool adj) async =>
          (await sv.profit.byProduct(
            from: f,
            to: t,
            productId: sand,
            adjusted: adj,
          )).first;
      final dec = await r('2026-12-01', '2026-12-31', false);
      expect(dec['rev'], d('135'));
      expect(dec['cost'], d('75'));
      final jan = await r('2027-01-01', '2027-01-31', false);
      expect(jan['cost'], d('20'));
      expect(jan['rev'], 0);
      final decAdj = await r('2026-12-01', '2027-03-31', true);
      expect(decAdj['cost'], d('95'));
      await integrity();
    },
  );

  test(
    'B09: period close with open negative stock needs explicit acknowledgement',
    () async {
      await buy(sand, m3, '10', '5', date: '2026-01-05');
      await allowNeg();
      await sell(sand, m3, '15', '9', date: '2026-01-10');
      await expectLater(
        () => sv.accounting.closePeriod('2026-01-31'),
        throwsA(isA<OpenBalancesException>()),
      );
      await sv.accounting.closePeriod('2026-01-31', acknowledgeOpen: true);
      expect(await sv.accounting.setting('closed_through'), '2026-01-31');
      final a = await db.q1(
        "SELECT new_data FROM audit_logs WHERE act='close_period'",
      );
      expect('${a!['new_data']}', contains('"acknowledged_open":true'));
      // later cost settlement is allowed in the open period and leaves the closed one untouched
      await buy(sand, m3, '5', '9', date: '2026-02-05');
      expect(await sv.negative.openQty(sand), 0);
      await integrity();
    },
  );

  test(
    'A12: opposite settlements netting zero are still all recorded',
    () async {
      Future<int> sellEst(String est, String date) => sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: date,
          currency: 'USD',
          cashboxId: usdBox,
          paid: d('40'),
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('2'),
              unitPrice: d('20'),
              estUnitCost: d(est),
            ),
          ],
        ),
      );
      await allowNeg();
      await sellEst('6', '2026-02-01');
      await sellEst('10', '2026-02-02');
      await buy(sand, m3, '4', '8', date: '2026-02-03');
      final adj = await db.q('SELECT amount FROM cost_adjustments ORDER BY id');
      expect(adj.map((r) => r['amount']).toList(), [d('4'), -d('4')]);
      expect(await bal('5100'), d('32'));
      expect(await stock(sand), 0);
      await integrity();
    },
  );

  test(
    'E01: a mixed return is split, then a dearer purchase and the rest back',
    () async {
      await buy(sand, m3, '10', '5');
      await allowNeg();
      final inv = await sell(sand, m3, '15', '9'); // 5 of them never existed
      final item = await id('SELECT id FROM invoice_items WHERE invoice_id=?', [
        inv,
      ]);
      // 8 back: 5 cancel the open layer, 3 are real goods at their cost
      await ret(inv, item, '8', '9', '2026-02-03');
      expect(await sv.negative.openQty(sand), 0);
      expect(await stock(sand), d('3'));
      expect(await sv_(sand), d('15'));
      await buy(sand, m3, '5', '8', date: '2026-02-04');
      await integrity();
      await ret(inv, item, '7', '9', '2026-02-05');
      expect(await stock(sand), d('15'));
      expect(await sv_(sand), d('90')); // 10 at 5 and 5 at 8, nothing sold
      expect(await bal('5100'), 0);
      await integrity();
    },
  );
}
