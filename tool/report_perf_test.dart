// Times the trial balance and the chart over a large journal.
//   flutter test tool/report_perf_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/chart_service.dart';
import 'package:mizan/features/reports/report_defs.dart';

import '../test/core_test.dart' hide main;

void main() {
  test('400 customers, 20,000 entries', () async {
    await setup();
    final sales = await id("SELECT id FROM accounts WHERE code='4100'");
    final debtors = await id("SELECT id FROM accounts WHERE code='1200'");
    await db.transaction(() async {
      final people = [
        for (var i = 0; i < 400; i++)
          await db.ins(
            "INSERT INTO contacts(code,name,is_customer) VALUES('P$i','زبون $i',1)",
          ),
      ];
      for (var i = 0; i < 20000; i++) {
        final e = await db.ins(
          "INSERT INTO journal_entries(entry_no,date,source_type,source_id,ts) VALUES(?,?,'perf',?,'x')",
          [1000 + i, '2026-0${1 + i % 9}-15', i],
        );
        await db.ins(
          "INSERT INTO journal_lines(entry_id,account_id,debit_base,currency_code,contact_id) VALUES(?,?,100,'USD',?)",
          [e, debtors, people[i % 400]],
        );
        await db.ins(
          "INSERT INTO journal_lines(entry_id,account_id,credit_base,currency_code) VALUES(?,?,100,'USD')",
          [e, sales],
        );
      }
    });
    final trial = reportDefs.followedBy(reportDefs2).firstWhere(
      (r) => r.id == 'trial',
    );
    Future<void> time(String what, Future<Object?> Function() run) async {
      final w = Stopwatch()..start();
      for (var i = 0; i < 3; i++) {
        await run();
      }
      // ignore: avoid_print
      print('PERF $what ${w.elapsedMilliseconds ~/ 3} ms');
    }

    await time(
      'trial',
      () => trial.build(sv, RParams(from: '2026-03-01', to: '2026-12-31')),
    );
    final ledger = reportDefs.followedBy(reportDefs2).firstWhere(
      (r) => r.id == 'ledger',
    );
    await time(
      'ledger',
      () => ledger.build(sv, RParams(from: '2026-03-01', to: '2026-12-31')),
    );
    await time('chart', () => chartOfAccounts(sv.db, '2026-12-31'));
    for (final (what, sql) in const [
      ('balance at issue', 'SELECT SUM(l.debit_orig) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE l.contact_id=1 AND a.code=\'1200\''),
      ('entry of a document', 'SELECT * FROM journal_entries WHERE source_type=\'invoice\' AND source_id=1'),
      ('one price', 'SELECT price FROM product_prices WHERE product_id=1 AND unit_id=1 AND currency_code=\'USD\' AND kind=\'retail\''),
    ]) {
      final plan = await db.q('EXPLAIN QUERY PLAN $sql');
      // ignore: avoid_print
      print('PLAN $what: ${plan.map((r) => r['detail']).join(' | ')}');
    }
    await db.close();
  });
}
