// The chart's accounts are the real ones: documents post to them.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/chart_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'core_test.dart' hide main;

const to = '2026-12-31';

VoucherInput voucher(
  String type,
  int amount, {
  int? expenseType,
  String? account,
  int direction = 1,
}) => VoucherInput(
  type: type,
  date: '2026-03-01',
  cashboxId: usdBox,
  amount: amount,
  expenseTypeId: expenseType,
  accountCode: account,
  direction: direction,
);

Future<ChartNode> node(String code) async {
  ChartNode? find(List<ChartNode> list) {
    for (final n in list) {
      if (n.code == code) return n;
      final below = find(n.children);
      if (below != null) return below;
    }
    return null;
  }

  return find(await chartOfAccounts(db, to))!;
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('every expense type is an account of the chart', () async {
    final missing = await db.q('SELECT id FROM expense_types');
    for (final t in missing) {
      final codes = await db.q(
        "SELECT svalue FROM app_settings WHERE skey='levy_types'",
      );
      expect('${codes.first['svalue']}', contains('"${t['id']}":'));
    }
  });

  test('an account added in the chart is what the voucher posts to', () async {
    final code = await sv.accounts.add('5400', 'إيجار المحل');
    expect(code, startsWith('5400'));
    final type = (await sv.accounts.typesOf(code)).single;
    await sv.treasury.create(voucher('expense', d('50'), expenseType: type));
    expect((await node(code)).balance, d('50'));
    // the parent carries its sub-accounts, and so does every report
    expect((await node('5400')).balance, d('50'));
    final s = await sv.partners.statement('2026-01-01', to);
    expect(s.netProfit, -d('50'));
    final ledger = await reportDefs
        .followedBy(reportDefs2)
        .firstWhere((r) => r.id == 'expenses')
        .build(sv, RParams(from: '2026-01-01', to: to));
    expect(ledger.rows.length, 1);

    await sv.accounts.rename(code, 'إيجار المستودع');
    expect(
      (await db.q1('SELECT name FROM expense_types WHERE id=?', [
        type,
      ]))!['name'],
      'إيجار المستودع',
    );
    await expectLater(sv.accounts.remove(code), throwsA(anything));
  });

  test('an unused account can be removed and its code reused', () async {
    final code = await sv.accounts.add('5', 'قرطاسية');
    await sv.accounts.remove(code);
    expect(await sv.accounts.add('5400', 'ضيافة المكتب'), code);
    expect((await node(code)).name, 'ضيافة المكتب');
  });

  test('cash received and paid on a general account', () async {
    final loan = await sv.accounts.add('2', 'قرض من صديق');
    await sv.treasury.create(voucher('adjustment', d('300'), account: loan));
    await sv.treasury.create(
      voucher('adjustment', d('100'), account: loan, direction: -1),
    );
    expect((await node(loan)).balance, -d('200'));
    final s = await sv.partners.statement('2026-01-01', to);
    expect(s.netProfit, 0);
    final roots = await chartOfAccounts(db, to);
    expect(
      roots.fold<int>(0, (a, r) => a + r.balance),
      0,
      reason: 'debits equal credits',
    );
    expect(await sv.integrity.run().then((x) => x.every((c) => c.ok)), isTrue);
  });

  test('the accounts the documents keep are closed to hand entries', () async {
    await expectLater(sv.accounts.add('1200', 'x'), throwsA(anything));
    // only the name is the user's: the program posts by code
    await sv.accounts.rename('4100', 'إيراد المبيعات');
    await expectLater(sv.accounts.remove('4100'), throwsA(anything));
    for (final code in ['1200', '1100', '5400']) {
      await expectLater(
        sv.treasury.create(voucher('adjustment', d('1'), account: code)),
        throwsA(anything),
      );
    }
  });
}
