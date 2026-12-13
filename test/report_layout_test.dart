// Reports laid out as ledgers: previous balance, debit/credit sides and a
// total line for every currency.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/widgets/common.dart' show fmtMoney;
import 'package:mizan/features/reports/report_defs.dart';
import 'core_test.dart' hide main;

Future<RData> run(String id, {String from = '2026-02-02', String q = ''}) =>
    [...reportDefs, ...reportDefs2]
        .firstWhere((r) => r.id == id)
        .build(sv, RParams(from: from, to: '2026-12-31', q: q));

void main() {
  setUp(() async {
    await setup();
    await sv.trading.saveAndPost(
      purchase(sand, m3, '50', '8', contact: supp), // 2026-02-01
    );
    await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
        ),
      ], contact: cust), // 2026-02-02
    );
  });
  tearDown(() => db.close());

  test('balances stand on their debit or credit side', () async {
    final c = await run('customers_bal');
    expect(c.headers, ['الزبون', 'العملة', 'مدين', 'دائن']);
    expect(c.rows.single[2], fmtMoney(d('150'), 'USD'));
    expect(c.rows.single[3], '');
    expect(c.subtotals.single.first, 'المجموع');
    final s = await run('suppliers_bal');
    expect(s.rows.single[2], '');
    expect(s.rows.single[3], fmtMoney(d('400'), 'USD'));
  });

  test('an item movement opens with what was there before', () async {
    final r = await run('product_moves', q: 'الرمل');
    expect(r.headers.sublist(5), ['وارد', 'صادر', 'الرصيد']);
    expect(r.rows.first[3], 'رصيد سابق');
    expect(r.rows.first.last, '50');
    expect(r.rows[1][6], '10');
    expect(r.rows[1].last, '40');
    expect(r.rows.last[3], 'المجموع');
    expect(r.strong, containsAll([0, r.rows.length - 1]));
  });

  test('the cash book opens each box and totals each currency', () async {
    final r = await run('cash_moves', from: '2026-02-01');
    expect(r.lead, isNotEmpty);
    expect(r.lead.first[3], 'رصيد سابق');
    expect(r.subtotals.map((x) => x.first), everyElement('المجموع'));
  });

  test('profit and loss totals each side', () async {
    final r = await run('pnl', from: '2026-01-01');
    expect(r.subtotals.map((x) => x.first), [
      'مجموع الإيرادات',
      'مجموع المصاريف',
    ]);
  });
}
