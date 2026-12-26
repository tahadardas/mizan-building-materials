// Aggregate accounts move what is shown and added up, never an entry.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/chart_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/reports/report_defs.dart';

import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  ChartNode? find(List<ChartNode> list, String code) {
    for (final n in list) {
      final hit = n.code == code ? n : find(n.children, code);
      if (hit != null) return hit;
    }
    return null;
  }

  test('a party under an aggregate account keeps every total', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '10', paid: '1000'));
    await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('4'), unitPrice: d('15')),
      ], contact: cust),
    );
    final entries = await db.scalarInt('SELECT COUNT(*) FROM journal_lines');
    var tree = await chartOfAccounts(sv.db, '2026-12-31');
    final assets = find(tree, '1')!.balance;
    expect(find(tree, '1200')!.balance, d('60'));

    final group = await sv.accounts.addGroup('1', 'زبائن المدينة');
    final inner = await sv.accounts.addGroup(group, 'زبائن الجملة');
    await sv.accounts.move('1200-$cust', inner);
    tree = await chartOfAccounts(sv.db, '2026-12-31');
    expect(find(tree, group)!.balance, d('60'));
    expect(find(tree, inner)!.children.single.code, '1200-$cust');
    expect(find(tree, '1200')!.balance, 0);
    expect(find(tree, '1')!.balance, assets);
    // its ledger is the moved account's movements, and the old one lost them
    final (_, moved) = await ledgerOf(
      sv.db,
      find(tree, group)!.lines,
      '2026-01-01',
      '2026-12-31',
    );
    final (_, left) = await ledgerOf(
      sv.db,
      find(tree, '1200')!.lines,
      '2026-01-01',
      '2026-12-31',
    );
    expect(moved, hasLength(1));
    expect(left, isEmpty);
    expect(await db.scalarInt('SELECT COUNT(*) FROM journal_lines'), entries);

    // the trial balance shows the parent above its child, totals unchanged
    final trial = reportDefs.followedBy(reportDefs2).firstWhere(
      (r) => r.id == 'trial',
    );
    final data = await trial.build(
      sv,
      RParams(from: '2026-01-01', to: '2026-12-31'),
    );
    final names = [for (final r in data.rows) r[1].trim()];
    expect(names.indexOf('زبائن المدينة') + 1, names.indexOf('زبائن الجملة'));
    expect(data.totals![1], contains('متوازن'));
    expect(data.totals![1], isNot(contains('غير')));
    // narrowed to one account: it and what is under it, with its own totals
    final one = await trial.build(
      sv,
      RParams(from: '2026-01-01', to: '2026-12-31', account: group),
    );
    expect(one.rows.map((r) => r[1].trim()).toList(), [
      'زبائن المدينة',
      'زبائن الجملة',
      names[names.indexOf('زبائن الجملة') + 1],
    ]);
    expect(one.totals![1], 'مجموع «زبائن المدينة»');
    expect(one.totals!.skip(2), one.rows.first.skip(2));
  });

  test('what may not be done is refused', () async {
    final group = await sv.accounts.addGroup('1', 'مجموعة');
    final inner = await sv.accounts.addGroup(group, 'فرعية');
    await expectLater(sv.accounts.move(group, inner), throwsA(anything));
    await expectLater(sv.accounts.move('2100', group), throwsA(anything));
    await expectLater(sv.accounts.remove(group), throwsA(anything));
    await expectLater(sv.accounts.remove('1200'), throwsA(anything));
    // a system account takes another name and keeps its code
    await sv.accounts.rename('1200', 'ذمم العملاء');
    final leaf = await sv.accounts.add(inner, 'سلفة خاصة');
    var tree = await chartOfAccounts(sv.db, '2026-12-31');
    expect(find(tree, inner)!.children.single.code, leaf);
    await sv.accounts.remove(leaf);
    await sv.accounts.remove(inner);
    await sv.accounts.remove(group);
    tree = await chartOfAccounts(sv.db, '2026-12-31');
    expect(find(tree, group), isNull);
  });
}
