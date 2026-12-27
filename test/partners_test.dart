// Partners: shares of the profit, levies split equally, drawings per partner.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/chart_service.dart';
import 'package:mizan/core/accounting/partner_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'core_test.dart' hide main;

const from = '2026-01-01', to = '2026-12-31';

Future<int> expense(String type, int amount) async => sv.treasury.create(
  VoucherInput(
    type: 'expense',
    date: '2026-03-01',
    cashboxId: usdBox,
    amount: amount,
    expenseTypeId: await id("SELECT id FROM expense_types WHERE name='$type'"),
  ),
);

/// Sells 10 bought at 8 for 12 each (profit 40), pays 6 tax, 3 fine.
Future<(String, String)> trade() async {
  await sv.trading.saveAndPost(purchase(sand, m3, '10', '8', paid: '80'));
  await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: '2026-02-02',
      currency: 'USD',
      cashboxId: usdBox,
      paid: d('120'),
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('12'),
        ),
      ],
    ),
  );
  await expense('ضريبة أو رسم', d('6'));
  await expense('مخالفة بلدية أو غرامة', d('3'));
  final a = await sv.partners.save(
    Partner(code: '', name: 'أحمد', share: d('70')),
  );
  final b = await sv.partners.save(
    Partner(code: '', name: 'باسل', share: d('30')),
  );
  return (a, b);
}

void main() {
  test('rounding never loses or invents a unit', () {
    expect(allocate(100, [1, 1, 1], 1), [34, 33, 33]);
    expect(allocate(-100, [1, 1, 1], 1), [-34, -33, -33]);
    expect(allocate(1000000, [333333, 333333, 333334], 100), [
      333300,
      333300,
      333400,
    ]);
    expect(allocate(50, [], 1), isEmpty);
  });

  test(
    'profit by share, taxes and fines equally, drawings per partner',
    () async {
      await setup();
      final (a, b) = await trade();
      await sv.treasury.create(
        VoucherInput(
          type: 'drawing',
          date: '2026-03-02',
          cashboxId: usdBox,
          amount: d('5'),
          partnerCode: a,
        ),
      );
      final s = await sv.partners.statement(from, to);
      expect(s.sales, d('120'));
      expect(s.cogs, d('80'));
      expect(s.taxes, d('6'));
      expect(s.fines, d('3'));
      expect(s.beforeLevies, d('40'));
      expect(s.netProfit, d('31'));
      expect(s.netMargin, (d('31') * fullShare) ~/ d('120'));
      final one = s.partners.first, two = s.partners.last;
      expect(one.profit, d('28'));
      expect(two.profit, d('12'));
      expect(one.levy, d('4.5'));
      expect(two.levy, d('4.5'));
      expect(one.net + two.net, s.netProfit);
      expect(one.drawn, d('5'));
      expect(one.balance, -d('5'));
      expect(two.drawn, 0);
      expect(b, isNot(a));

      await sv.partners.setEqualLevies(false);
      final byShare = await sv.partners.statement(from, to);
      expect(byShare.partners.first.levy, d('6.3'));
      expect(byShare.partners.last.levy, d('2.7'));

      final report = await reportDefs2
          .firstWhere((r) => r.id == 'partners')
          .build(sv, RParams(from: from, to: to));
      expect(report.headers.any((h) => h.contains('أحمد')), isTrue);
      expect(
        await sv.integrity.run().then((x) => x.every((c) => c.ok)),
        isTrue,
      );
      await db.close();
    },
  );

  test(
    'a cancelled drawing and a corrected one leave the partner right',
    () async {
      await setup();
      final (a, b) = await trade();
      final draw = await sv.treasury.create(
        VoucherInput(
          type: 'drawing',
          date: '2026-03-02',
          cashboxId: usdBox,
          amount: d('5'),
          partnerCode: a,
        ),
      );
      await sv.treasury.replace(
        draw,
        VoucherInput(
          type: 'drawing',
          date: '2026-03-02',
          cashboxId: usdBox,
          amount: d('7'),
          partnerCode: b,
        ), reason: 'تصحيح');
      final now = DateTime.now().toIso8601String().substring(0, 10);
      final s = await sv.partners.statement(from, now);
      expect(s.partners.first.drawn, 0);
      expect(s.partners.first.balance, 0);
      expect(s.partners.last.drawn, d('7'));
      expect(s.partners.last.balance, -d('7'));
      await db.close();
    },
  );

  test('shares may not pass 100%', () async {
    await setup();
    await sv.partners.save(Partner(code: '', name: 'أحمد', share: d('60')));
    await expectLater(
      sv.partners.save(Partner(code: '', name: 'باسل', share: d('50'))),
      throwsA(anything),
    );
    await db.close();
  });

  test('the chart totals match the journal', () async {
    await setup();
    await trade();
    final roots = await chartOfAccounts(db, to);
    final debit = roots.fold<int>(0, (a, r) => a + r.debit);
    final credit = roots.fold<int>(0, (a, r) => a + r.credit);
    expect(debit, credit);
    expect(debit, greaterThan(0));
    final expenses = roots.last;
    final (opening, lines) = await ledgerOf(db, expenses.lines, from, to);
    expect(opening, 0);
    expect(lines.last.balance, expenses.balance);
    await db.close();
  });
}
