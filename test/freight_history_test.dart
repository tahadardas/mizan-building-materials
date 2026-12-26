// A trip's goods enter stock once, and the own truck's cost is not revenue.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/reports/report_defs.dart';

import 'core_test.dart';
import 'free_entry_test.dart' show bal, sound;

Future<int> trailer() => id("SELECT id FROM equipment WHERE name='التريلا'");

Future<int> trip(String qty) async => sv.equipment.addTrip(
  equipmentId: await trailer(),
  date: '2026-02-01',
  kind: 'inbound',
  productId: sand,
  qtyActual: d(qty),
  estUnitCost: d('5'),
);

Future<InvoiceInput> bill(
  String qty, {
  List<TripAllocation> trips = const [],
  String date = '2026-02-10',
}) async => InvoiceInput(
  docType: 'purchase',
  date: date,
  currency: 'USD',
  contactId: supp,
  freightEquipmentId: await trailer(),
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('8')),
  ],
  trips: trips,
);

Future<InvoiceInput> ownFreight(String date, {String amount = '0'}) async {
  await db.upd(
    "INSERT OR IGNORE INTO employees(code,name,currency_code) VALUES('D1','سائق','USD')",
    const [],
  );
  return InvoiceInput(
    docType: 'purchase',
    date: date,
    currency: 'USD',
    contactId: supp,
    freightMode: 'own',
    freightAmount: d(amount),
    freightEquipmentId: await trailer(),
    driverId: await id("SELECT id FROM employees WHERE code='D1'"),
    driverTrips: 2,
    driverRate: d('3'),
    items: [
      ItemInput(productId: sand, unitId: m3, qty: d('10'), unitPrice: d('8')),
    ],
  );
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('a trip billed in two parts stays linked to what is left', () async {
    final t = await trip('20');
    final a = await sv.trading.saveAndPost(
      await bill('10', trips: [TripAllocation(t, d('10'))]),
    );
    final b = await sv.trading.saveAndPost(
      await bill('10', trips: [TripAllocation(t, d('10'))]),
    );
    expect(await sv.trading.tripsOf(a), {t});
    await sv.trading.cancel(b, 'x');
    expect(
      await id('SELECT purchase_invoice_id FROM equipment_trips WHERE id=?', [t]),
      a,
    );
    expect(await sv.trading.tripsOf(a), {t});
    expect(await stock(sand), d('20'));
    await sound();
  });

  test('a received trip the purchase does not take is pointed out', () async {
    final t = await trip('10');
    expect(await sv.trading.unselectedTrips(await bill('10')), [t]);
    expect(
      await sv.trading.unselectedTrips(
        await bill('10', trips: [TripAllocation(t, d('10'))]),
      ),
      isEmpty,
    );
  });

  test('own transport with no trip, or other than the trips, is warned', () async {
    // two trips paid for, none recorded
    expect(await sv.trading.tripWarnings(await ownFreight('2026-02-10')), [
      contains('دون أي نقلة'),
    ]);
    // two paid for, one recorded
    final t = await trip('10');
    final i = await ownFreight('2026-02-10');
    final one = InvoiceInput(
      docType: 'purchase',
      date: i.date,
      currency: i.currency,
      contactId: i.contactId,
      freightMode: 'own',
      freightEquipmentId: i.freightEquipmentId,
      driverId: i.driverId,
      driverTrips: 2,
      driverRate: i.driverRate,
      items: i.items,
      trips: [TripAllocation(t, d('10'))],
    );
    expect(await sv.trading.tripWarnings(one), [contains('2')]);
    expect(await sv.trading.tripWarnings(await bill('10')), isEmpty);
  });

  test('from the cut-over date own transport is cost, not revenue', () async {
    await sv.trading.saveAndPost(await ownFreight('2026-02-01', amount: '20'));
    await sv.accounting.setSetting('own_freight_cost_from', '2026-03-01');
    await sv.accounting.setSetting('own_trip_cost', '${d('15')}');
    await sv.trading.saveAndPost(await ownFreight('2026-03-05'));
    expect(await bal('4900'), -d('20'));
    expect(await bal('5390'), -d('30')); // 2 trips at 15
    expect(await bal('1100'), d('210'));
    await sound();
  });

  test('the truck carries its driver in its profit', () async {
    await sv.trading.saveAndPost(await ownFreight('2026-02-01', amount: '20'));
    final def = [...reportDefs, ...reportDefs2].firstWhere(
      (r) => r.id == 'equip_profit',
    );
    final res = await def.build(sv, RParams(from: '2026-02-01', to: '2026-02-28'));
    final row = res.rows.single.join(' ');
    expect(row, contains('20'));
    expect(row, contains('6'));
    expect(row, contains('14'));
  });
}
