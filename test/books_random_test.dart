// Long random runs of ordinary work (both currencies, negative selling,
// returns, cancellations, corrections, vouchers, stock counts). After every
// step the books must agree with themselves and with the documents, and a
// refused step must have left nothing behind.
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/audit_center.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/widgets/common.dart';
import 'package:mizan/features/dashboard/monthly_chart.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/statements.dart';
import 'core_test.dart' hide main;

const sypRate = 1000000; // 0.0001 USD

Future<String> snapshot() async => [
  for (final sql in [
    "SELECT COUNT(*)||'/'||COALESCE(SUM(debit_base),0)||'/'||COALESCE(SUM(credit_orig),0) FROM journal_lines",
    "SELECT COUNT(*)||'/'||COALESCE(SUM(qty_base),0)||'/'||COALESCE(SUM(value_base),0) FROM inventory_movements",
    "SELECT COUNT(*)||'/'||COALESCE(SUM(qty),0)||'/'||COALESCE(SUM(value_base),0) FROM stock_balances",
    "SELECT COUNT(*)||'/'||COALESCE(SUM(remaining_negative_qty),0)||'/'||COALESCE(SUM(remaining_provisional_cost),0) FROM negative_stock_layers",
    "SELECT COUNT(*)||'/'||COALESCE(SUM(amount),0) FROM cost_adjustments",
    "SELECT COALESCE(group_concat(id||status||total||remaining),'') FROM invoices",
    "SELECT COALESCE(group_concat(id||status||amount),'') FROM vouchers",
  ])
    '${(await db.q1(sql))!.values.first}',
].join(' | ');

Future<List<String>> problems() async {
  final out = <String>[];
  for (final c in await sv.integrity.run()) {
    if (!c.ok) out.add('${c.title}: ${c.details.join('; ')}');
  }
  for (final c in await sv.audit.run('0001-01-01', '9999-12-31')) {
    if (c.status == AuditStatus.error || c.status == AuditStatus.critical) {
      out.add('${c.title}: ${c.items.map((i) => i.what).join('; ')}');
    }
  }
  final b = await balancesAt(sv, '2099-12-31');
  if (b.totalAssets != b.totalClaims) {
    out.add(
      'balance sheet: assets ${b.totalAssets} != claims ${b.totalClaims}',
    );
  }
  // what each party owes, from the documents and from the journal
  Future<void> party(
    String account,
    String doc,
    String voucher,
    int sign,
  ) async {
    for (final cur in ['USD', 'SYP']) {
      final docs = await db.scalarInt(
        "SELECT COALESCE(SUM(CASE WHEN doc_type=? THEN remaining ELSE -remaining END),0) FROM invoices WHERE status='posted' AND currency_code=? AND doc_type IN (?,?)",
        [doc, cur, doc, '${doc}_return'],
      );
      final paid = await db.scalarInt(
        "SELECT COALESCE(SUM(debt_amount),0) FROM vouchers WHERE status='posted' AND voucher_type=? AND debt_currency=?",
        [voucher, cur],
      );
      final book = await db.scalarInt(
        'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND l.currency_code=?',
        [account, cur],
      );
      if (book != sign * (docs - paid)) {
        out.add(
          '$account $cur: journal $book != documents ${sign * (docs - paid)}',
        );
      }
    }
  }

  await party('1200', 'sale', 'receipt', 1);
  await party('2100', 'purchase', 'payment', -1);
  // the profitability report and the ledger tell one cost of goods sold
  final report = (await sv.profit.byProduct(
    from: '2000-01-01',
    to: '2099-12-31',
  )).fold<int>(0, (a, r) => a + (r['cost'] as int));
  final book = await db.scalarInt(
    "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='5100'",
  );
  if (report != book)
    out.add('COGS: profit report $report != account 5100 $book');
  return out;
}

/// Every report opens on these books, and the income statement, the balance
/// sheet and the dashboard chart show the same profit.
Future<void> checkReports() async {
  RParams year() => RParams(from: '2026-01-01', to: '2026-12-31');
  for (final def in [...reportDefs, ...reportDefs2]) {
    try {
      await def.build(sv, year());
    } catch (e, st) {
      fail('report ${def.id} failed: $e\n$st');
    }
  }
  final b = await balancesAt(sv, '2026-12-31');
  final profit = b.equity['ربح السنة الحالية'] ?? 0;
  final statement = await incomeStatement(sv, year());
  if (statement.rows.isNotEmpty) {
    expect(
      statement.rows.firstWhere((r) => r.first == 'صافي الربح (الخسارة)').last,
      fmtMoney(profit, 'USD'),
    );
  }
  // returns and cancellations that fall in a later month than their sale
  // belong to that later month, in the report as in the ledger
  for (var m = 1; m <= 12; m++) {
    final month = '2026-${'$m'.padLeft(2, '0')}';
    final report = (await sv.profit.byProduct(
      from: '$month-01',
      to: '$month-31',
    )).fold<int>(0, (a, r) => a + (r['cost'] as int));
    final book = await db.scalarInt(
      "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code='5100' AND e.date BETWEEN ? AND ?",
      ['$month-01', '$month-31'],
    );
    expect(report, book, reason: 'cost of goods sold in $month');
  }
  final months = await monthlyFigures(sv, '2026-12-31');
  expect(months.fold<int>(0, (a, m) => a + m.profit), profit);
}

class Run {
  Run(int seed) : r = Random(seed);
  final Random r;
  int day = 0;
  String get date =>
      DateTime.utc(2026, 2, 1 + day).toIso8601String().substring(0, 10);

  T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
  int qty() => (1 + r.nextInt(400)) * 500; // 0.05 .. 20
  bool get usd => r.nextInt(3) > 0;
  int price(bool usd, int lo, int hi) {
    final cents = lo * 100 + r.nextInt((hi - lo) * 100);
    return usd ? cents * 100 : cents * 10000 * 100;
  }

  Future<InvoiceInput> invoice(String type) async {
    final u = usd;
    final sale = type == 'sale';
    final items = [
      for (var k = 0; k <= r.nextInt(3); k++)
        ItemInput(
          productId: pick([sand, gravel]),
          unitId: m3,
          qty: qty(),
          unitPrice: price(u, sale ? 8 : 3, sale ? 20 : 10),
          estUnitCost: d('5'),
        ),
    ];
    final dec = u ? 2 : 0;
    final sub = items.fold<int>(
      0,
      (a, i) => a + Fx.roundMoney(Fx.lineTotal(i.qty, i.unitPrice), dec),
    );
    final disc = r.nextBool() ? 0 : Fx.roundMoney(sub ~/ 10, dec);
    final paid = switch (r.nextInt(3)) {
      0 => 0,
      1 => sub - disc,
      _ => Fx.roundMoney((sub - disc) ~/ 3, dec),
    };
    return InvoiceInput(
      docType: type,
      date: date,
      currency: u ? 'USD' : 'SYP',
      rate: u ? r1 : sypRate,
      contactId: sale ? cust : supp,
      discount: disc,
      paid: paid,
      cashboxId: u ? usdBox : sypBox,
      items: items,
    );
  }

  Future<DRowish?> anyOf(String sql) async {
    final rows = await db.q(sql);
    return rows.isEmpty ? null : pick(rows);
  }

  Future<void> giveBack(String type) async {
    final o = await anyOf(
      "SELECT * FROM invoices WHERE status='posted' AND doc_type='$type'",
    );
    if (o == null) return;
    final lines = await db.q('SELECT * FROM invoice_items WHERE invoice_id=?', [
      o['id'],
    ]);
    final l = pick(lines);
    final q = l['qty'] as int;
    final cash = r.nextBool();
    final take = r.nextInt(3) == 0 ? q : (q ~/ (2 + r.nextInt(2)) ~/ 500) * 500;
    if (take <= 0) return;
    final cur = o['currency_code'] as String;
    final pre = await sv.trading.returnPreview(
      l['id'] as int,
      take,
      cur == 'USD' ? 2 : 0,
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: '${type}_return',
        date: date,
        currency: cur,
        rate: o['rate'] as int,
        contactId: o['contact_id'] as int?,
        originalInvoiceId: o['id'] as int,
        paid: cash ? pre.lt - pre.disc : 0,
        cashboxId: cur == 'USD' ? usdBox : sypBox,
        items: [
          ItemInput(
            productId: l['product_id'] as int,
            unitId: l['unit_id'] as int,
            qty: take,
            unitPrice: l['unit_price'] as int,
            originalItemId: l['id'] as int,
          ),
        ],
      ),
    );
  }

  Future<void> settle(String type, String account, int sign) async {
    final u = usd;
    final cur = u ? 'USD' : 'SYP';
    final who = type == 'receipt' ? cust : supp;
    final owed =
        sign *
        await db.scalarInt(
          'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND l.currency_code=?',
          [account, cur],
        );
    if (owed <= 0) return;
    var amt = r.nextBool() ? owed : owed ~/ 2;
    amt = Fx.roundMoney(amt, u ? 2 : 0);
    if (amt <= 0 || amt > owed) return;
    await sv.treasury.create(
      VoucherInput(
        type: type,
        date: date,
        cashboxId: u ? usdBox : sypBox,
        amount: amt,
        rate: u ? r1 : sypRate,
        contactId: who,
      ),
    );
  }

  Future<(String, Future<void> Function())> step() async {
    if (r.nextInt(3) == 0) day++;
    switch (r.nextInt(16)) {
      case 0 || 1 || 2:
        final i = await invoice('purchase');
        return ('purchase', () => sv.trading.saveAndPost(i));
      case 3 || 4 || 5 || 6:
        final i = await invoice('sale');
        return ('sale', () => sv.trading.saveAndPost(i));
      case 7:
        return ('sale return', () => giveBack('sale'));
      case 8:
        return ('purchase return', () => giveBack('purchase'));
      case 9:
        final o = await anyOf("SELECT id FROM invoices WHERE status='posted'");
        return (
          'cancel invoice ${o?['id']}',
          () async {
            if (o == null) return;
            await sv.trading.cancel(o['id'] as int, 'test', reverseDate: date);
          },
        );
      case 10:
        final o = await anyOf(
          "SELECT id,doc_type FROM invoices WHERE status='posted' AND doc_type IN ('sale','purchase')",
        );
        if (o == null) return ('nothing', () async {});
        final i = await invoice(o['doc_type'] as String);
        return (
          'correct invoice ${o['id']}',
          () => sv.trading.correctPosted(o['id'] as int, i, 'test'),
        );
      case 11:
        return ('receipt', () => settle('receipt', '1200', 1));
      case 12:
        return ('payment', () => settle('payment', '2100', -1));
      case 13:
        final out = usd;
        return (
          'exchange',
          () => sv.treasury.create(
            VoucherInput(
              type: 'exchange',
              date: date,
              cashboxId: out ? usdBox : sypBox,
              amount: out ? d('50') : d('400000'),
              rate: out ? r1 : sypRate,
              toCashboxId: out ? sypBox : usdBox,
              toAmount: out ? d('520000') : d('38'),
              toRate: out ? sypRate : r1,
            ),
          ),
        );
      case 14:
        final o = await anyOf("SELECT id FROM vouchers WHERE status='posted'");
        return (
          'cancel voucher ${o?['id']}',
          () async {
            if (o == null) return;
            await sv.treasury.cancel(o['id'] as int, 'test', reverseDate: date);
          },
        );
      default:
        final p = pick([sand, gravel]);
        final actual = r.nextInt(60) * 10000;
        return (
          'stock count',
          () => sv.inventory.postCount(date, {
            p: (actual: actual, reason: 'جرد'),
          }),
        );
    }
  }
}

typedef DRowish = Map<String, Object?>;

void main() {
  const seeds = int.fromEnvironment('SEEDS', defaultValue: 4);
  const steps = int.fromEnvironment('STEPS', defaultValue: 160);
  for (var seed = 1; seed <= seeds; seed++) {
    test(
      'random work keeps the books right (seed $seed)',
      () async {
        await setup();
        await sv.accounting.setSetting('allow_negative_stock', '1');
        await sv.treasury.create(
          VoucherInput(
            type: 'capital',
            date: '2026-01-01',
            cashboxId: sypBox,
            amount: d('50000000'),
            rate: sypRate,
          ),
        );
        final run = Run(seed);
        final log = <String>[];
        var done = 0;
        for (var n = 0; n < steps; n++) {
          final (name, act) = await run.step();
          final before = await snapshot();
          try {
            await act();
            done++;
            log.add('$n ${run.date} $name');
          } on AppException catch (e) {
            log.add('$n ${run.date} $name -- refused: ${e.message}');
            expect(
              await snapshot(),
              before,
              reason: 'a refused step left something behind:\n${log.last}',
            );
            continue;
          }
          final bad = await problems();
          if (bad.isNotEmpty) {
            fail(
              'after step $n ($name):\n${bad.join('\n')}\n--- history ---\n${log.join('\n')}',
            );
          }
        }
        expect(done, greaterThan(steps ~/ 4), reason: log.join('\n'));
        await checkReports();
        await db.close();
      },
      timeout: const Timeout(Duration(minutes: 8)),
    );
  }
}
