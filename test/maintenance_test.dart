// The maintenance buttons put costs right and leave quantities and money alone.
import 'package:flutter_test/flutter_test.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell, sound;
import 'negative_edit_test.dart' show load, books;

void main() {
  setUp(() async {
    await setup();
    await sv.accounting.setSetting('allow_negative_stock', '1');
  });
  tearDown(() => db.close());

  Future<void> history() async {
    await sv.inventory.postOpening(sand, d('5'), d('40'), '2026-01-01');
    await sv.trading.saveAndPost(sell('8', '2026-02-01'));
    await sv.trading.saveAndPost(load('2026-02-02', '10', '9'));
    await sv.trading.saveAndPost(sell('4', '2026-02-03'));
    await sv.inventory.postCount('2026-02-04', {
      sand: (actual: d('2'), reason: 'تلف أو هدر'),
    });
  }

  test('recalculating sound books changes nothing', () async {
    await history();
    final was = await books();
    final out = await sv.maintenance.recost();
    expect(out.where((l) => l.startsWith('خلل')), isEmpty);
    expect(await books(), was);
    await sound();
  });

  test('a wrong cost of a sale is put right', () async {
    await history();
    final was = await books();
    // a movement priced wrongly, with the books following it
    final sale = await id(
      "SELECT id FROM inventory_movements WHERE type='sale' ORDER BY id DESC LIMIT 1",
    );
    await db.upd(
      'UPDATE inventory_movements SET value_base=value_base-10000 WHERE id=?',
      [sale],
    );

    await sv.maintenance.recost();

    expect(await books(), was);
    await sound();
  });

  test('full maintenance reports every check as sound', () async {
    await history();
    await db.upd('UPDATE stock_balances SET qty=qty+1 WHERE product_id=?', [
      sand,
    ]);
    final out = await sv.maintenance.full();
    expect(out.where((l) => l.startsWith('خلل')), isEmpty);
  });
}
