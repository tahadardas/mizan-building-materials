import 'package:flutter_test/flutter_test.dart';
import 'core_test.dart' hide main;

Future<int> truck() async => sv.depreciation.setUp(
  equipmentId: await id("SELECT id FROM equipment WHERE name='التريلا'"),
  cost: d('1300'),
  salvage: d('100'),
  months: 12,
  start: '2026-01-10',
);

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test(
    'one share per ended month, never twice, and profit carries it',
    () async {
      await truck();
      expect((await sv.depreciation.run('2026-03-31')).written, 3);
      expect((await sv.depreciation.run('2026-03-31')).written, 0);
      final s = await sv.partners.statement('2026-01-01', '2026-03-31');
      expect(s.beforeLevies, -d('300'));
      await expectBalanced();
    },
  );

  test('the whole life writes off cost less scrap', () async {
    await truck();
    expect((await sv.depreciation.run('2028-01-01')).written, 12);
    expect((await sv.depreciation.assets()).single['done'], d('1200'));
  });

  test('a closed month is recorded in the first open one', () async {
    await truck();
    await sv.accounting.closePeriod('2026-01-31', acknowledgeOpen: true);
    final r = await sv.depreciation.run('2026-02-28');
    expect((r.written, r.late), (2, 1));
    final closed = await sv.partners.statement('2026-01-01', '2026-01-31');
    expect(closed.beforeLevies, 0);
    final open = await sv.partners.statement('2026-02-01', '2026-02-28');
    expect(open.beforeLevies, -d('200'));
    expect((await sv.depreciation.run('2026-02-28')).written, 0);
    await expectBalanced();
  });

  test('a schedule begun in a closed month can still be cancelled', () async {
    final a = await truck();
    await sv.accounting.closePeriod('2026-01-31', acknowledgeOpen: true);
    await sv.depreciation.run('2026-02-28');
    await sv.depreciation.cancel(a, reason: 'خطأ إدخال');
    await expectBalanced();
  });

  test('cancelling takes it back and allows a new schedule', () async {
    final a = await truck();
    await sv.depreciation.run('2026-03-31');
    await sv.depreciation.cancel(a, reason: 'خطأ إدخال');
    final s = await sv.partners.statement('2026-01-01', '2026-03-31');
    expect(s.beforeLevies, 0);
    await truck();
    await expectBalanced();
  });
}
