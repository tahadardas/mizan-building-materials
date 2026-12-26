// The center's own truck: its charge is no profit until the goods are sold.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/internal_freight.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/statements.dart';
import 'core_test.dart' hide main;

Future<int> buy() async {
  final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
  await sv.equipment.addTrip(
    equipmentId: tr,
    date: '2026-02-01',
    kind: 'inbound',
    trips: 4,
    tripCost: d('10'),
    currency: 'USD',
  );
  final inv = purchase(sand, m3, '10', '8', paid: '80');
  return sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'purchase',
      date: '2026-02-01',
      currency: 'USD',
      paid: d('80'),
      cashboxId: usdBox,
      freightMode: 'own',
      freightAmount: d('40'),
      freightEquipmentId: tr,
      tripIds: [
        for (final r in await db.q('SELECT id FROM equipment_trips'))
          r['id'] as int,
      ],
      items: inv.items,
    ),
  );
}

Future<int> sell(String qty, String date) => sv.trading.saveAndPost(
  InvoiceInput(
    docType: 'sale',
    date: date,
    currency: 'USD',
    paid: d(qty) * 15,
    cashboxId: usdBox,
    items: [
      ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('15')),
    ],
  ),
);

/// Net profit of a period as the partners see it.
Future<int> profit(String from, String to) async =>
    (await sv.partners.statement(from, to)).beforeLevies;

void main() {
  setUp(setupDeleting);
  tearDown(() => db.close());

  test('bought and unsold: the truck has earned nothing', () async {
    await buy();
    expect(await unrealizedFreight(db, '2026-02-28'), d('40'));
    expect(await profit('2026-02-01', '2026-02-28'), 0);
  });

  test('half sold in the month, the rest the next', () async {
    await buy();
    await sell('5', '2026-02-10');
    expect(await unrealizedFreight(db, '2026-02-28'), d('20'));
    // sold 75 of goods that cost 40; the truck's own charge nets to nothing
    expect(await profit('2026-02-01', '2026-02-28'), d('35'));
    await sell('5', '2026-03-05');
    expect(await unrealizedFreight(db, '2026-03-31'), 0);
    expect(await profit('2026-03-01', '2026-03-31'), d('35'));
    expect(await profit('2026-02-01', '2026-03-31'), d('70'));
  });

  test('a cancelled sale puts the charge back', () async {
    await buy();
    final s = await sell('5', '2026-02-10');
    await sv.trading.cancel(s, 'test');
    expect(await unrealizedFreight(db, '2030-01-01'), d('40'));
  });

  test('the balance sheet and income statement agree and balance', () async {
    await buy();
    await sell('5', '2026-02-10');
    final b = await balancesAt(sv, '2026-02-28');
    expect(b.totalAssets, b.totalClaims);
    // 80 of goods and 40 of freight bought, half left: 40 of goods
    expect(b.assets.values, contains(d('40')));
    final r = await incomeStatement(
      sv,
      RParams(from: '2026-02-01', to: '2026-02-28'),
    );
    expect(r.rows.any((row) => row.first.contains(unrealizedLabel)), isTrue);
  });

  test('closing the period stops edits and deletions inside it', () async {
    final id = await buy();
    await sv.accounting.closePeriod('2026-02-28', acknowledgeOpen: true);
    await expectLater(sv.trading.delete(id), throwsA(anything));
  });
}
