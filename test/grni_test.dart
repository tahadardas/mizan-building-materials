import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart'
    show AppException;
import 'package:mizan/core/accounting/equipment_service.dart';
import 'package:mizan/core/accounting/invoice_calc.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/fixed.dart';
import 'core_test.dart' hide main;
import 'negative_stock_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  Future<int> trailer() => id("SELECT id FROM equipment WHERE name='التريلا'");
  Future<int> trip(String qty, {String date = '2026-02-01'}) async =>
      sv.equipment.addTrip(
        equipmentId: await trailer(),
        date: date,
        kind: 'inbound',
        productId: sand,
        qtyActual: d(qty),
        estUnitCost: d('5'),
      );
  Future<int> billTrips(
    List<int> tids,
    String qty,
    String price, {
    String date = '2026-02-10',
  }) async => sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'purchase',
      date: date,
      currency: 'USD',
      contactId: supp,
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d(qty),
          unitPrice: d(price),
        ),
      ],
      freightEquipmentId: await trailer(),
      tripIds: tids,
    ),
  );

  test(
    'A01/A02 B01: receive @5, sell 5, invoice @8 → stock 40, COGS 40, AP 80, GRNI 0',
    () async {
      final t = await trip('10');
      expect(await bal('2150'), -d('50'));
      expect(await sv_(sand), d('50'));
      await sell(sand, m3, '5', '20', date: '2026-02-05');
      expect(await bal('5100'), d('25'));
      await billTrips([t], '10', '8');
      expect(await stock(sand), d('5'));
      expect(await sv_(sand), d('40'));
      expect(await bal('5100'), d('40'));
      expect(await bal('2150'), 0);
      expect(await sv.accounting.partyBalance('2100', supp, 'USD'), -d('80'));
      final gr = await db.q1('SELECT * FROM goods_receipts');
      expect(gr!['status'], 'invoiced');
      expect(gr['actual_cost'], d('80'));
      await integrity();
    },
  );

  test('expected stock on screen equals the stock after posting', () async {
    final t = await trip('12');
    final before = await stock(sand);
    final cover = await sv.goods.alreadyReceived({t: null});
    final expected = expectedStock(
      docType: 'purchase',
      current: before,
      lineQtyBase: [d('20')],
      alreadyReceived: cover[sand] ?? 0,
    );
    final inv = await billTrips([t], '20', '8');
    expect(await stock(sand), expected);
    expect(expected, before + d('8'));
    // correcting it: the old billing is available to the new version again
    expect(await sv.goods.alreadyReceived({t: null}, correcting: inv), {
      sand: d('12'),
    });
  });

  test('A03: partial billing keeps the rest unbilled', () async {
    final t = await trip('10');
    await billTrips([t], '4', '8');
    var gr = (await db.q1('SELECT * FROM goods_receipts'))!;
    expect(gr['status'], 'partial');
    expect(gr['qty_invoiced'], d('4'));
    expect(await bal('2150'), -d('30'));
    expect(await sv_(sand), d('50') + d('12')); // 6 left @5 + 4 @8
    expect(await stock(sand), d('10'));
    await billTrips([t], '6', '6', date: '2026-02-11');
    gr = (await db.q1('SELECT * FROM goods_receipts'))!;
    expect(gr['status'], 'invoiced');
    expect(await bal('2150'), 0);
    expect(await sv_(sand), d('32') + d('36'));
    await integrity();
  });

  test('a cancelled sale whose goods covered a negative sale passes the '
      'invoiced price on to it', () async {
    final t = await trip('10');
    final first = await sell(sand, m3, '10', '20', date: '2026-02-05');
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await sell(sand, m3, '4', '20', date: '2026-02-06');
    await sv.trading.cancel(first, 'خطأ', reverseDate: '2026-02-06');
    expect(await stock(sand), d('6'));
    expect(await sv_(sand), d('30'));
    await billTrips([t], '10', '8');
    expect(await bal('2150'), 0);
    expect(await sv_(sand), d('48'));
    expect(await bal('5100'), d('32'));
    await integrity();
  });

  test('A04: several trips on one invoice', () async {
    final a = await trip('6'), b = await trip('4');
    await billTrips([a, b], '10', '8');
    expect(await bal('2150'), 0);
    expect(await sv_(sand), d('80'));
    expect(await stock(sand), d('10'));
    await integrity();
  });

  test('A05: invoice does not double-count the received quantity', () async {
    final t = await trip('10');
    await billTrips([t], '10', '5');
    expect(await stock(sand), d('10'));
    final n = await sv.db.scalarInt(
      "SELECT COUNT(*) FROM inventory_movements WHERE type='purchase'",
    );
    expect(n, 1);
  });

  test('A06: trip receipt covers a negative layer', () async {
    await buy(sand, m3, '10', '5');
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await sell(sand, m3, '20', '9', date: '2026-02-02');
    expect(await stock(sand), -d('10'));
    await trip('10', date: '2026-02-03');
    expect(await stock(sand), 0);
    expect(await sv.negative.openQty(sand), 0);
    expect(await sv_(sand), 0);
    await integrity();
  });

  test('A07 B03: two items of one product settle one negative layer', () async {
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await buy(sand, m3, '5', '5');
    await sell(sand, m3, '15', '9', date: '2026-02-02');
    expect(await stock(sand), -d('10'));
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-03',
        currency: 'USD',
        contactId: supp,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('4'),
            unitPrice: d('6'),
          ),
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('6'),
            unitPrice: d('7'),
          ),
        ],
      ),
    );
    expect(await stock(sand), 0);
    expect(await sv.negative.openQty(sand), 0);
    expect(await sv_(sand), 0);
    expect(
      await sv.db.scalarInt('SELECT COUNT(*) FROM negative_stock_settlements'),
      2,
    );
    await integrity();
  });

  test(
    'cancel invoice restores the receipt; cancel unbilled trip reverses GRNI',
    () async {
      final t = await trip('10');
      final i = await billTrips([t], '10', '8');
      await sv.trading.cancel(i, 'test');
      final gr = (await db.q1('SELECT * FROM goods_receipts'))!;
      expect(gr['status'], 'unbilled');
      expect(await bal('2150'), -d('50'));
      expect(await sv_(sand), d('50'));
      await sv.equipment.cancelTrip(t, 'test');
      expect(await bal('2150'), 0);
      expect(await stock(sand), 0);
      await integrity();
    },
  );

  // ---- V1.3.1 C01: trips that covered negative sales ----
  for (final c in [
    ('8', 80), // higher
    ('3', 30), // lower
    ('5', 50), // same
  ]) {
    test('A01-A03 C01: trip covering negative sale billed @${c.$1}', () async {
      await sv.accounting.setSetting('allow_negative_stock', '1');
      await buy(sand, m3, '1', '5');
      // sell 11 (1 in stock + 10 negative @5), trip 10 @5 provisional
      await sell(sand, m3, '11', '20', date: '2026-02-02');
      final t = await trip('10', date: '2026-02-03');
      expect(await stock(sand), 0);
      expect(await sv_(sand), 0);
      final cogs0 = await bal('5100');
      await billTrips([t], '10', c.$1, date: '2026-02-10');
      expect(await stock(sand), 0);
      expect(await sv_(sand), 0, reason: 'stock value must stay zero');
      expect(await bal('5100'), cogs0 + d('${c.$2}') - d('50'));
      expect(await bal('2150'), 0);
      expect(
        await sv.accounting.partyBalance('2100', supp, 'USD'),
        -d('${c.$2}'),
      );
      await integrity();
    });
  }

  test('A05/A06 C01: covered + positive, billed on two invoices', () async {
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await buy(sand, m3, '1', '5');
    await sell(sand, m3, '5', '20', date: '2026-02-02'); // 4 negative @5
    final t = await trip('10', date: '2026-02-03'); // 4 covered + 6 stock
    expect(await stock(sand), d('6'));
    final cogs0 = await bal('5100'); // 25
    await billTrips([t], '6', '8', date: '2026-02-10'); // 4 covered + 2 pos
    // covered 4 units: +12 COGS; 2 positive units stay in stock at 8
    expect(await bal('5100'), cogs0 + d('12'));
    expect(await bal('2150'), -d('20')); // 4 units @5 still unbilled
    await billTrips([t], '4', '6', date: '2026-02-11'); // positive only
    expect(await bal('2150'), 0);
    expect(await stock(sand), d('6'));
    final adj = await sv.db.scalarInt(
      "SELECT COALESCE(SUM(amount),0) FROM cost_adjustments WHERE source_type='invoice'",
    );
    expect(adj, d('12'));
    final dup = await sv.db.scalarInt(
      "SELECT COUNT(*) FROM cost_adjustments WHERE source_type='invoice' GROUP BY invoice_item_id,source_id HAVING COUNT(*)>1",
    );
    expect(dup, 0);
    await integrity();
  });

  // ---- V1.3.1 C02: actual below provisional ----
  for (final sold in ['0', '4', '10']) {
    test(
      'C02: provisional 80, invoice 50, sold $sold before billing',
      () async {
        final t = await sv.equipment.addTrip(
          equipmentId: await trailer(),
          date: '2026-02-01',
          kind: 'inbound',
          productId: sand,
          qtyActual: d('10'),
          estUnitCost: d('8'),
        );
        expect(await bal('2150'), -d('80'));
        if (sold != '0') await sell(sand, m3, sold, '20', date: '2026-02-05');
        await billTrips([t], '10', '5', date: '2026-02-10'); // 50 actual
        final left = 10 - int.parse(sold);
        expect(await stock(sand), d('$left'));
        expect(await sv_(sand), d('${left * 5}'));
        expect(await bal('2150'), 0);
        expect(await bal('5100'), d('${int.parse(sold) * 5}'));
        expect(await sv.accounting.partyBalance('2100', supp, 'USD'), -d('50'));
        await integrity();
      },
    );
  }

  // ---- V1.3.1 C03: partial billing in the selection workflow ----
  test(
    'C03 A08/A09: 30m trip billed 20 then 10; freight once; list updates',
    () async {
      final eq = await trailer();
      final t = await sv.equipment.addTrip(
        equipmentId: eq,
        date: '2026-02-01',
        kind: 'inbound',
        productId: sand,
        qtyActual: d('30'),
        tripCost: d('90'),
        currency: 'USD',
        estUnitCost: d('5'),
      );
      var l = await sv.equipment.selectableTrips(eq, 'USD', '2026-02-10');
      expect(l.length, 1);
      expect(l[0]['qty_remaining'], d('30'));
      expect(l[0]['freight_rem'], d('90'));
      await billTrips([t], '20', '5', date: '2026-02-10');
      l = await sv.equipment.selectableTrips(eq, 'USD', '2026-02-11');
      expect(l.length, 1, reason: 'partially invoiced trip stays selectable');
      expect(l[0]['qty_remaining'], d('10'));
      expect(l[0]['freight_rem'], d('30'));
      expect(l[0]['gstatus'], 'partial');
      await billTrips([t], '10', '5', date: '2026-02-11');
      expect(await stock(sand), d('30'));
      expect(await bal('2150'), 0);
      l = await sv.equipment.selectableTrips(eq, 'USD', '2026-02-12');
      expect(l, isEmpty);
      expect(
        EquipmentService.freightFor(d('100'), d('3'), 0, d('1')) +
            EquipmentService.freightFor(d('100'), d('3'), d('1'), d('1')) +
            EquipmentService.freightFor(d('100'), d('3'), d('2'), d('1')),
        d('100'),
      );
      await integrity();
    },
  );

  // ---- V1.3.1 C04: historical re-costing with returns / interleaved buys ----
  Future<void> ret(
    int inv,
    String q,
    String price, {
    String date = '2026-02-06',
  }) async {
    final item =
        (await db.q1('SELECT id FROM invoice_items WHERE invoice_id=?', [
              inv,
            ]))!['id']
            as int;
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: date,
        currency: 'USD',
        cashboxId: usdBox,
        paid: Fx.mulDiv(d(q), d(price), 10000),
        originalInvoiceId: inv,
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
  }

  test(
    'B02 C04: receive 10@5, sell 10, return 5, bill 80 → stock 5 value 40 net COGS 40',
    () async {
      final t = await trip('10', date: '2026-02-01');
      final si = await sell(sand, m3, '10', '20', date: '2026-02-05');
      await ret(si, '5', '20');
      expect(await stock(sand), d('5'));
      expect(await sv_(sand), d('25'));
      await billTrips([t], '10', '8', date: '2026-02-10');
      expect(await stock(sand), d('5'));
      expect(await sv_(sand), d('40'));
      expect(await bal('5100'), d('40'));
      expect(await bal('2150'), 0);
      await integrity();
    },
  );

  test(
    'B03 C04: interleaved purchase/sales then bill first receipt @8',
    () async {
      final t = await trip('10', date: '2026-02-01'); // prov 5
      await sell(sand, m3, '4', '20', date: '2026-02-02'); // @5 =20
      await buy(sand, m3, '10', '9', date: '2026-02-03');
      await sell(sand, m3, '6', '20', date: '2026-02-04');
      final cogsBefore = await bal('5100');
      final valBefore = await sv_(sand);
      await billTrips([t], '10', '8', date: '2026-02-10'); // +30 total
      // total cost of ownership must be conserved: stock + COGS == purchases
      final purchases = d('80') + d('90');
      expect((await sv_(sand)) + (await bal('5100')), purchases);
      expect(
        await bal('5100') - cogsBefore + (await sv_(sand) - valBefore),
        d('30'),
      );
      expect(await stock(sand), d('10'));
      // second billing of nothing left: no duplicate adjustment
      final n = await db.scalarInt('SELECT COUNT(*) FROM cost_adjustments');
      expect(n, greaterThan(0));
      await integrity();
    },
  );

  test('B04 C04: waste between receipt and billing goes to 5600', () async {
    final t = await trip('10', date: '2026-02-01');
    await sv.inventory.postCount('2026-02-03', {
      sand: (actual: d('8'), reason: 'تلف أو هدر'),
    });
    final w = await bal('5600');
    expect(w, d('10'));
    await billTrips([t], '10', '8', date: '2026-02-10');
    expect(await bal('5600'), d('16'));
    expect((await sv_(sand)) + (await bal('5600')), d('80'));
    await integrity();
  });

  // ---- V1.3.1 C05: safe / refused cancellation ----
  test('B07 C05: safe cancel uses the given reversal date everywhere', () async {
    final t = await trip('10', date: '2026-02-01');
    final i = await billTrips([t], '10', '8', date: '2026-02-10');
    await sv.trading.cancel(i, 'test', reverseDate: '2026-02-20');
    final bad = await sv.db.scalarInt(
      "SELECT COUNT(*) FROM inventory_movements WHERE source_type='invoice' AND source_id=? AND type IN ('reversal','cost_adjustment') AND date<>'2026-02-10' AND date<>'2026-02-20'",
      [i],
    );
    expect(bad, 0);
    final adjDates = await sv.db.q(
      "SELECT DISTINCT date FROM cost_adjustments WHERE source_type='invoice' AND source_id=?",
      [i],
    );
    expect(
      adjDates.every(
        (r) => r['date'] == '2026-02-10' || r['date'] == '2026-02-20',
      ),
      isTrue,
    );
    expect(await bal('2150'), -d('50'));
    expect(await sv_(sand), d('50'));
    await integrity();
  });

  test(
    'B08 C05: cancel refused when later sales were priced on the re-costed stock',
    () async {
      final t = await trip('10', date: '2026-02-01');
      final i = await billTrips([t], '10', '8', date: '2026-02-10');
      await sell(sand, m3, '2', '20', date: '2026-02-12');
      await expectLater(
        () => sv.trading.cancel(i, 'x', reverseDate: '2026-02-20'),
        throwsA(isA<AppException>()),
      );
      expect(await bal('2150'), 0, reason: 'nothing changed');
    },
  );

  test('B08 C05: sale cancel refused after a later cost adjustment', () async {
    final t = await trip('10', date: '2026-02-01');
    final s1 = await sell(sand, m3, '5', '20', date: '2026-02-05');
    await billTrips([t], '10', '8', date: '2026-02-10');
    await expectLater(
      () => sv.trading.cancel(s1, 'x', reverseDate: '2026-02-20'),
      throwsA(isA<AppException>()),
    );
  });

  test('B09 C05: a value-only movement is never reversed twice', () async {
    final t = await trip('10', date: '2026-02-01');
    final i = await billTrips([t], '10', '8', date: '2026-02-10');
    await sv.db.transaction(() async {
      await sv.inventory.reverseSource('invoice', i, '2026-02-11');
    });
    await expectLater(
      () => sv.db.transaction(
        () => sv.inventory.reverseSource('invoice', i, '2026-02-12'),
      ),
      throwsA(isA<AppException>()),
    );
  });

  test(
    'E04 C09: legacy zero-cost trip is billed through the safe receipt path',
    () async {
      final eq = await trailer();
      final tid = await db.ins(
        "INSERT INTO equipment_trips(equipment_id,date,kind,product_id,qty_actual,stock_state,currency_code) VALUES(?,'2026-02-01','inbound',?,?,'received','USD')",
        [eq, sand, d('10')],
      );
      await db.ins(
        "INSERT INTO inventory_movements(product_id,date,type,qty_base,unit_cost_base,value_base,source_type,source_id,ts) VALUES(?,'2026-02-01','purchase',?,0,0,'trip',?,'x')",
        [sand, d('10'), tid],
      );
      await db.upd(
        'INSERT INTO stock_balances(product_id,qty,value_base) VALUES(?,?,0) ON CONFLICT(product_id) DO UPDATE SET qty=excluded.qty,value_base=0',
        [sand, d('10')],
      );
      await sv.accounting.setSetting('allow_negative_stock', '1');
      await sell(sand, m3, '4', '20', date: '2026-02-05'); // legacy cost 0
      expect(await bal('5100'), 0);
      await billTrips([tid], '10', '8', date: '2026-02-10');
      // 80 actual: 4 sold units carry 32, 6 in stock carry 48; qty never doubled
      expect(await stock(sand), d('6'));
      expect(await sv_(sand), d('48'));
      expect(await bal('5100'), d('32'));
      expect(
        await db.scalarInt(
          "SELECT COUNT(*) FROM inventory_movements WHERE type='reversal'",
        ),
        0,
      );
      await integrity();
    },
  );

  test(
    'C04: a sale cancelled before billing receives no cost difference',
    () async {
      final t = await trip('10', date: '2026-02-01');
      final i = await sell(sand, m3, '4', '20', date: '2026-02-02');
      await sv.trading.cancel(i, 'x', reverseDate: '2026-02-03');
      await billTrips([t], '10', '8', date: '2026-02-10');
      expect(await bal('5100'), 0);
      expect(await sv_(sand), d('80'));
      final net = await db.scalarInt(
        'SELECT COALESCE(SUM(amount),0) FROM cost_adjustments',
      );
      expect(net, 0);
      await integrity();
    },
  );

  test('C04: a count surplus follows the re-costed average', () async {
    final t = await trip('10', date: '2026-02-01');
    await sv.inventory.postCount('2026-02-03', {
      sand: (actual: d('12'), reason: 'جرد'),
    });
    await billTrips([t], '10', '8', date: '2026-02-10');
    expect(await stock(sand), d('12'));
    expect(await sv_(sand), d('96'));
    expect(await bal('5600'), -d('16'));
    await integrity();
  });

  Future<void> allowNeg() =>
      sv.accounting.setSetting('allow_negative_stock', '1');

  test(
    'D01: mixed positive/negative sale is re-costed on its covered part',
    () async {
      await allowNeg();
      final t = await trip('10');
      await sell(sand, m3, '15', '20', date: '2026-02-05');
      expect(await bal('5100'), d('75'));
      expect(await sv_(sand), -d('25'));
      await billTrips([t], '10', '8');
      expect(await stock(sand), -d('5'));
      expect(await sv_(sand), -d('25'));
      expect(await bal('5100'), d('105'));
      expect(await bal('2150'), 0);
      await integrity();
      await buy(sand, m3, '5', '9', date: '2026-02-12');
      expect(await stock(sand), 0);
      expect(await sv_(sand), 0);
      expect(await bal('5100'), d('125'));
      await integrity();
    },
  );

  test(
    'D02: returned units get their share of the billing difference',
    () async {
      await allowNeg();
      // last reliable cost 5, then sell 10 with no stock at all
      await buy(sand, m3, '1', '5', date: '2026-02-01');
      await sell(sand, m3, '1', '20', date: '2026-02-01');
      final i = await sell(sand, m3, '10', '20', date: '2026-02-02');
      final t = await trip('10', date: '2026-02-03');
      await ret(i, '5', '20', date: '2026-02-04');
      await billTrips([t], '10', '8');
      expect(await stock(sand), d('5'));
      expect(await sv_(sand), d('40'));
      expect(await bal('5100'), d('45')); // 5 (first sale) + 40
      expect(await bal('2150'), 0);
      await integrity();
    },
  );

  test(
    'D02b: returned goods resold before billing are re-costed too',
    () async {
      await allowNeg();
      await buy(sand, m3, '1', '5', date: '2026-02-01');
      await sell(sand, m3, '1', '20', date: '2026-02-01');
      final i = await sell(sand, m3, '10', '20', date: '2026-02-02');
      final t = await trip('10', date: '2026-02-03');
      await ret(i, '5', '20', date: '2026-02-04');
      await sell(sand, m3, '5', '20', date: '2026-02-05');
      await billTrips([t], '10', '8');
      expect(await stock(sand), 0);
      expect(await sv_(sand), 0);
      expect(await bal('5100'), d('85'));
      await integrity();
    },
  );

  test('repeated partial billing re-costs incrementally', () async {
    final t = await trip('10', date: '2026-02-01');
    await sell(sand, m3, '4', '20', date: '2026-02-02');
    await billTrips([t], '5', '8', date: '2026-02-03');
    await sell(sand, m3, '2', '20', date: '2026-02-04');
    await billTrips([t], '5', '6', date: '2026-02-05');
    expect(await stock(sand), d('4'));
    expect(await sv_(sand), d('28'));
    expect(await bal('5100'), d('42'));
    expect(await bal('2150'), 0);
    await integrity();
  });

  test('D03: the billed quantity of each trip is the user allocation', () async {
    final a = await trip('30'), b = await trip('30');
    InvoiceInput input(List<TripAllocation> t, {String key = 'k1'}) =>
        InvoiceInput(
          docType: 'purchase',
          date: '2026-02-10',
          currency: 'USD',
          contactId: supp,
          requestKey: key,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('30'),
              unitPrice: d('8'),
            ),
          ],
          trips: t,
        );
    await expectLater(
      () => sv.trading.saveAndPost(
        input([TripAllocation(a, d('20')), TripAllocation(b, d('20'))]),
      ),
      throwsA(isA<AppException>()),
    );
    await expectLater(
      () => sv.trading.saveAndPost(input([TripAllocation(a, d('31'))])),
      throwsA(isA<AppException>()),
    );
    // draft keeps the allocation, posting the draft uses it
    final alloc = [TripAllocation(a, d('10')), TripAllocation(b, d('20'))];
    final draft = await sv.trading.saveDraft(input(alloc));
    final saved = await db.q(
      'SELECT trip_id,qty FROM trip_allocations WHERE invoice_id=? ORDER BY trip_id',
      [draft],
    );
    expect(saved.map((r) => r['qty']).toList(), [d('10'), d('20')]);
    await sv.trading.updateDraft(draft, input(alloc), post: true);
    final gr = await db.q(
      'SELECT qty_received - qty_invoiced rem FROM goods_receipts ORDER BY trip_id',
    );
    expect(gr.map((r) => r['rem']).toList(), [d('20'), d('10')]);
    expect(await stock(sand), d('60'));
    await integrity();
  });

  // sell 15 against a trip of 10 (estimate 5): 10 real units + 5 negative
  Future<(int, int)> mixed() async {
    await allowNeg();
    await buy(gravel, m3, '1', '5', date: '2026-02-01');
    await buy(sand, m3, '1', '5', date: '2026-01-31');
    await sell(sand, m3, '1', '20', date: '2026-01-31'); // last cost 5
    final t = await trip('10');
    final i = await sell(sand, m3, '15', '20', date: '2026-02-02');
    return (t, i);
  }

  test(
    'E01: returning the negative part is never re-priced by the bill',
    () async {
      final (t, i) = await mixed();
      await ret(i, '5', '20', date: '2026-02-03');
      await billTrips([t], '10', '8');
      expect(await stock(sand), 0);
      expect(await sv_(sand), 0);
      expect(await bal('5100'), d('85')); // 5 first sale + 80
      expect(await bal('2150'), 0);
      expect(await sv.negative.openQty(sand), 0);
      await integrity();
    },
  );

  test('E01: mixed return, then repeated returns after re-pricing', () async {
    final (t, i) = await mixed();
    await ret(i, '8', '20', date: '2026-02-03'); // 5 negative + 3 real
    await billTrips([t], '10', '8');
    expect(await stock(sand), d('3'));
    expect(await sv_(sand), d('24'));
    expect(await bal('5100'), d('61')); // 5 + 7 @8
    await ret(i, '4', '20', date: '2026-02-11');
    final r = await id('SELECT MAX(id) FROM invoices');
    expect(await stock(sand), d('7'));
    expect(await sv_(sand), d('56'));
    expect(await bal('5100'), d('29')); // 5 + 3 @8
    await sv.trading.cancel(r, 'x', reverseDate: '2026-02-12');
    expect(await sv_(sand), d('24'));
    expect(await bal('5100'), d('61'));
    await integrity();
  });

  test(
    'E02: an earlier billing cannot be cancelled under a later one',
    () async {
      final t = await trip('10');
      final a = await billTrips([t], '4', '8', date: '2026-02-03');
      final b = await billTrips([t], '6', '5', date: '2026-02-04'); // zero diff
      await expectLater(
        () => sv.trading.cancel(a, 'x', reverseDate: '2026-02-05'),
        throwsA(
          isA<AppException>().having(
            (e) => '$e',
            'message',
            contains('2026-2'),
          ),
        ),
      );
      expect(await bal('2150'), 0);
      await sv.trading.cancel(b, 'x', reverseDate: '2026-02-05');
      await sv.trading.cancel(a, 'x', reverseDate: '2026-02-05');
      expect(await bal('2150'), -d('50'));
      expect(await sv_(sand), d('50'));
      await integrity();
    },
  );

  test(
    'E05: sales over an unbilled receipt are not reported as final',
    () async {
      final t = await trip('10', date: '2026-02-01');
      await sell(sand, m3, '4', '20', date: '2026-02-02');
      Future<Object?> status() async => (await sv.profit.byProduct(
        from: '2026-02-01',
        to: '2026-02-28',
      )).single['status'];
      expect(await status(), contains('استلام غير مفوتر'));
      await billTrips([t], '10', '8');
      expect(await status(), 'مؤكدة');
    },
  );

  test('the return preview equals what posting records', () async {
    await buy(sand, m3, '10', '5');
    await sell(sand, m3, '3', '10', date: '2026-02-02');
    final inv = await id('SELECT MAX(id) FROM invoices');
    final item = await id('SELECT MAX(id) FROM invoice_items');
    for (final q in ['1', '2']) {
      final p = await sv.trading.returnPreview(item, d(q), 2);
      await ret(inv, q, '10', date: '2026-02-03');
      final r = (await db.q1(
        'SELECT line_total, alloc_discount FROM invoice_items ORDER BY id DESC',
      ))!;
      expect((p.lt, p.disc), (r['line_total'], r['alloc_discount']));
    }
  });
}
