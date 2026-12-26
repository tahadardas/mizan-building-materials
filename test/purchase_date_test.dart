// A purchase entered under the wrong day is moved to the right one, although
// stock of the same material moved in between.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell, sound;

InvoiceInput load(String date, {String price = '8'}) => InvoiceInput(
  docType: 'purchase',
  date: date,
  currency: 'USD',
  rate: r1,
  contactId: supp,
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d('10'), unitPrice: d(price)),
  ],
);

void main() {
  for (final (name, newDate) in [
    ('earlier than a sale recorded before it', '2026-02-04'),
    ('earlier than every other movement of the day', '2026-02-02'),
  ]) {
    test('a purchase moves to a date $name', () async {
      await setup();
      await sv.trading.saveAndPost(purchase(sand, m3, '10', '5', contact: supp));
      await sv.trading.saveAndPost(sell('3', '2026-02-05'));
      final wrong = await sv.trading.saveAndPost(load('2026-02-05'));

      final moved = await sv.trading.correctPosted(
        wrong,
        load(newDate),
        'تعديل',
      );

      final row = await db.q1('SELECT date,status FROM invoices WHERE id=?', [
        moved,
      ]);
      expect(row!['date'], newDate);
      expect(row['status'], 'posted');
      expect(await stock(sand), d('17'));
      await sound();
    });
  }

  // the only thing dated after the new day is the invoice being edited
  test('a lone purchase moves to an earlier date', () async {
    await setup();
    final wrong = await sv.trading.saveAndPost(load('2026-02-22'));
    await sv.trading.correctPosted(wrong, load('2026-02-16'), 'تعديل');
    expect(await stock(sand), d('10'));
    await sound();
  });

  test('a cancelled invoice does not hold the date of the next one', () async {
    await setup();
    final gone = await sv.trading.saveAndPost(load('2026-02-22'));
    await sv.trading.cancel(gone, 'خطأ', reverseDate: '2026-02-22');
    await sv.trading.saveAndPost(load('2026-02-16'));
    expect(await stock(sand), d('10'));
    await sound();
  });

  test('a lone purchase carried by our truck moves too', () async {
    await setup();
    final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
    await sv.equipment.addTrip(
      equipmentId: tr,
      // the trip is on its real day; only the invoice was typed late
      date: '2026-02-16',
      kind: 'inbound',
      trips: 2,
      tripCost: d('10'),
      currency: 'USD',
    );
    final trips = [
      for (final r in await db.q('SELECT id FROM equipment_trips'))
        r['id'] as int,
    ];
    InvoiceInput carried(String date) => InvoiceInput(
      docType: 'purchase',
      date: date,
      currency: 'USD',
      contactId: supp,
      freightMode: 'own',
      freightAmount: d('20'),
      freightEquipmentId: tr,
      tripIds: trips,
      items: load(date).items,
    );
    final wrong = await sv.trading.saveAndPost(carried('2026-02-22'));
    await sv.trading.correctPosted(wrong, carried('2026-02-16'), 'تعديل');
    expect((await sv.inventory.balance(sand)).value, d('100'));
    await sound();
  });
}
