// Reports show what happened, and the audit center finds what does not add up.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/aging.dart';
import 'package:mizan/core/accounting/audit_center.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/reports/report_defs.dart';

import 'core_test.dart';

InvoiceInput sale(String date, {String? paid}) => InvoiceInput(
  docType: 'sale',
  date: date,
  currency: 'USD',
  rate: r1,
  contactId: cust,
  paid: d(paid ?? '0'),
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('500')),
  ],
);

Future<String> month(String id, String from, String to) async {
  final def = [...reportDefs, ...reportDefs2].firstWhere((r) => r.id == id);
  final res = await def.build(sv, RParams(from: from, to: to));
  return res.rows.map((r) => r.join(' ')).join('\n');
}

Future<void> stockUp() => sv.trading.saveAndPost(
  purchase(sand, m3, '100', '100', paid: '0', contact: supp),
);

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('a cancelled draft is no sale', () async {
    await stockUp();
    final draft = await sv.trading.saveDraft(sale('2026-02-02'));
    await sv.trading.cancel(draft, 'x');
    expect(await month('sales_monthly', '2026-02-01', '2026-02-28'), isEmpty);
  });

  test('both months show a sale cancelled in the next one', () async {
    await stockUp();
    final s = await sv.trading.saveAndPost(sale('2026-02-02'));
    await sv.trading.cancel(s, 'x', reverseDate: '2026-03-10');
    final two = await month('sales_monthly', '2026-02-01', '2026-03-31');
    expect(two, contains('2026-02'));
    expect(two, contains('2026-03'));
  });

  test('a cancelled invoice does not make an older debt look younger', () async {
    await stockUp();
    await sv.trading.saveAndPost(sale('2026-02-02'));
    final s = await sv.trading.saveAndPost(sale('2026-03-20'));
    await sv.trading.cancel(s, 'x');
    Future<dynamic> aging(String day) async => agingFor(
      db,
      await sv.accounting.accountId('1200'),
      cust,
      'USD',
      day,
    );
    // before the cancellation both were owed; after it only the older one,
    // still as old as it is
    expect((await aging('2026-03-31')).total, d('1000'));
    final now = DateTime.now().toIso8601String().substring(0, 10);
    final a = await aging(now);
    expect(a.total, d('500'));
    expect(a.d30, 0);
  });

  test('the audit center is quiet on sound books', () async {
    await stockUp();
    await sv.trading.saveAndPost(sale('2026-02-02'));
    final checks = await sv.audit.run('2026-01-01', '2026-12-31');
    expect(
      [
        for (final c in checks)
          if (c.status == AuditStatus.error ||
              c.status == AuditStatus.critical)
            '${c.title}: ${c.items.map((i) => i.what).join(', ')}',
      ],
      isEmpty,
    );
  });

  test('the audit center names a stock value that left the ledger', () async {
    await stockUp();
    await db.upd('UPDATE inventory_movements SET value_base=value_base-1');
    final checks = await sv.audit.run('2026-01-01', '2026-12-31');
    final bad = checks.firstWhere((c) => c.title.contains('1100'));
    expect(bad.status, AuditStatus.critical);
    expect(bad.items.single.difference, 1);
  });

  test('what is left on each invoice, the oldest paid first', () async {
    await stockUp();
    await sv.trading.saveAndPost(sale('2026-02-02'));
    await sv.trading.saveAndPost(sale('2026-02-03', paid: '0'));
    await db.q('SELECT 1');
    final items = await openItems(
      db,
      await sv.accounting.accountId('1200'),
      cust,
      'USD',
      '2026-12-31',
    );
    expect([for (final i in items) i.left], [d('500'), d('500')]);
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-05',
        cashboxId: usdBox,
        contactId: cust,
        amount: d('700'),
        rate: r1,
      ),
    );
    final after = await month('open_customers', '2026-01-01', '2026-12-31');
    expect(after.split('\n'), hasLength(1));
    expect(after, contains('300'));
  });
}
