// The cash flow statement ties to the boxes, and both methods agree.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/reports/cash_flow.dart';
import 'package:mizan/features/reports/report_defs.dart';

import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('the statement ties to the boxes and both methods agree', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '10', paid: '600', contact: supp));
    await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('20'), unitPrice: d('15')),
      ], contact: cust, paid: '100'),
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-05',
        cashboxId: usdBox,
        amount: d('50'),
        contactId: cust,
        debtCurrency: 'USD',
        debtAmount: d('50'),
      ),
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'expense',
        date: '2026-02-06',
        cashboxId: usdBox,
        amount: d('30'),
        expenseTypeId: await id(
          'SELECT id FROM expense_types ORDER BY id LIMIT 1',
        ),
      ),
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'drawing',
        date: '2026-02-07',
        cashboxId: usdBox,
        amount: d('40'),
      ),
    );
    final f = await cashFlow(sv, '2026-02-01', '2026-02-28');
    expect(f.lines['customers'], d('150'));
    expect(f.lines['suppliers'], -d('600'));
    expect(f.financing, -d('40'));
    expect(
      f.start + f.operating + f.investing + f.financing + f.of(['fx', 'opening']),
      f.end,
    );
    expect(f.end, await cash(usdBox));
    expect(f.bridged, f.operating);

    // the capital of January is before the period, and in the one before
    final january = await cashFlow(sv, '2026-01-01', '2026-01-31');
    expect(january.financing, d('10000'));
    expect(january.end, f.start);
    final data = await cashFlowStatement(
      sv,
      RParams(from: '2026-02-01', to: '2026-02-28'),
    );
    expect(data.rows.any((r) => r[0].contains('أولاً')), isTrue);
  });
}
