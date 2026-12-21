// Digging priced by the cubic metre: length x width x height x number of pits.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/excavation.dart';
import 'core_test.dart' hide main;

void main() {
  test('volume is exact, to four decimals', () {
    expect(excavationVolume(d('2'), d('1.5'), d('3'), d('4')), d('36'));
    expect(excavationVolume(d('1.25'), d('0.8'), d('2.5'), d('1')), d('2.5'));
    // 0.33 x 0.33 x 0.33 = 0.035937 -> rounded, never truncated
    expect(
      excavationVolume(d('0.33'), d('0.33'), d('0.33'), d('1')),
      d('0.0359'),
    );
    expect(excavationVolume(d('0'), d('1'), d('1'), d('1')), 0);
  });

  test('the basis is written into the notes and read back', () {
    final n = excavationNote(d('2'), d('1.5'), d('3'), d('4'), 'قرب البوابة');
    expect(n, contains('36'));
    expect(n, contains('قرب البوابة'));
    final back = parseExcavationNote(n)!;
    expect(back.length, d('2'));
    expect(back.width, d('1.5'));
    expect(back.height, d('3'));
    expect(back.count, d('4'));
    expect(back.rest, 'قرب البوابة');
    expect(parseExcavationNote('ملاحظة عادية'), isNull);
  });

  test('a rental priced by volume totals volume x price', () async {
    await setup();
    final eq = await id("SELECT MIN(id) FROM equipment");
    final vol = excavationVolume(d('2'), d('1.5'), d('3'), d('4'));
    final rid = await sv.equipment.addRental(
      equipmentId: eq,
      date: '2026-03-01',
      contactId: cust,
      hours: vol,
      hourRate: d('3'),
      currency: 'USD',
      rate: r1,
      notes: excavationNote(d('2'), d('1.5'), d('3'), d('4'), ''),
    );
    final row = (await db.q1('SELECT * FROM equipment_rentals WHERE id=?', [
      rid,
    ]))!;
    expect(row['total'], d('108'));
    await db.close();
  });
}
