// A rental bill can be rounded or discounted, so no odd remainder stays owed.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/fixed.dart';

import 'core_test.dart';
import 'free_entry_test.dart' show bal, sound;

Future<int> rent({int? agreed, String paid = '0'}) async =>
    sv.equipment.addRental(
      equipmentId: await id('SELECT id FROM equipment LIMIT 1'),
      date: '2026-02-05',
      contactId: cust,
      hours: d('27'),
      hourRate: d('44.5'),
      currency: 'USD',
      rate: Fx.rScale,
      paid: d(paid),
      cashboxId: usdBox,
      agreed: agreed,
    );

Future<Map<String, Object?>> row(int r) async => (await db.q1(
  'SELECT total,discount,remaining FROM equipment_rentals WHERE id=?',
  [r],
))!;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('the agreed amount is what is owed and earned', () async {
    final r = await row(await rent(agreed: d('1200'), paid: '1200'));
    expect(r['total'], d('1200'));
    expect(r['discount'], d('1.5'));
    expect(r['remaining'], 0);
    expect(await bal('4300'), -d('1200'));
    expect(await bal('1200'), 0);
    await sound();
  });

  test('rounding up is a negative discount', () async {
    final r = await row(await rent(agreed: d('1202')));
    expect((r['total'], r['discount']), (d('1202'), -d('0.5')));
  });

  test('without one the bill is hours times price', () async {
    final r = await row(await rent());
    expect((r['total'], r['discount']), (d('1201.5'), 0));
  });

  test('an agreed amount of nothing or less is refused', () async {
    await expectLater(rent(agreed: 0), throwsA(isA<AppException>()));
  });
}
