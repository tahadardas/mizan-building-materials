// Large pound figures and roundings must not change what the reports say.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/partner_service.dart';
import 'package:mizan/core/accounting/profit_service.dart';
import 'package:mizan/core/accounting/stock_outlook.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/fixed.dart';

import 'core_test.dart';

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('the net margin of billions does not wrap around', () {
    final s = PartnerStatement()
      ..revenue.add(('4100', d('2000000000')))
      ..expenses.add(('5300', d('700000000')));
    expect(s.netMargin, 650000); // 65%
  });

  test('a stock average holds for values past 92 billion', () {
    final rows = withAverage([
      {'qty': d('1000000'), 'value': d('100000000000')},
    ]);
    expect(rows.single['avg'], d('100000'));
  });

  test('product profit adds up to the ledger to the last unit', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '1000', '5', contact: supp),
    );
    for (var i = 0; i < 40; i++) {
      await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: '2026-02-05',
          currency: 'SYP',
          rate: Fx.parse('0.000066', Fx.rScale),
          contactId: cust,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('1'),
              unitPrice: d('77777'),
            ),
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('1'),
              unitPrice: d('77777'),
            ),
          ],
        ),
      );
    }
    final rows = await ProfitService(
      db,
    ).byProduct(from: '2026-01-01', to: '2026-12-31');
    final ledger = await id(
      "SELECT SUM(l.credit_base-l.debit_base) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='4100'",
    );
    expect(rows.fold<int>(0, (a, r) => a + (r['rev'] as int)), ledger);
  });
}
