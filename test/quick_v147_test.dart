// The focused checks of 1.4.7: each scenario on a small in-memory database.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/chart_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/printing/template.dart';
import 'package:mizan/features/sales/invoice_doc.dart';
import 'package:mizan/features/products/price_manager.dart';
import 'package:mizan/features/reports/cash_flow.dart';
import 'package:mizan/features/reports/report_defs.dart';

import 'core_test.dart' hide main;

ChartNode? node(List<ChartNode> list, String code) {
  for (final n in list) {
    final hit = n.code == code ? n : node(n.children, code);
    if (hit != null) return hit;
  }
  return null;
}

Future<RData> report(String id, {String account = '', String from = '2026-01-01'}) =>
    reportDefs.followedBy(reportDefs2).firstWhere((r) => r.id == id).build(
      sv,
      RParams(from: from, to: '2026-12-31', account: account),
    );

/// The owner's load of section 21 (25 m3 bought at 80,000, 52 L of diesel at
/// 15,500, driver 150,000, sold at 150,000, 2,000,000 collected), with a
/// custody, a depreciation, a stock count and a dollar sale beside it.
final rate = Fx.parse('0.0001', Fx.rScale);
Future<void> acceptanceBooks() async {
  await sv.treasury.create(
    VoucherInput(
      type: 'capital',
      date: '2026-02-01',
      cashboxId: sypBox,
      amount: d('10000000'),
      rate: rate,
    ),
  );
  final driver = await db.ins(
    "INSERT INTO employees(code,name,currency_code) VALUES('D1','سائق','SYP')",
  );
  final truck = await db.ins(
    "INSERT INTO equipment(code,name) VALUES('T1','تريلا المركز')",
  );
  await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'purchase',
      date: '2026-02-02',
      currency: 'SYP',
      rate: rate,
      contactId: supp,
      freightMode: 'own',
      freightEquipmentId: truck,
      freightAmount: d('956000'),
      driverId: driver,
      driverTrips: 1,
      driverRate: d('150000'),
      items: [
        ItemInput(
          productId: gravel,
          unitId: m3,
          qty: d('25'),
          unitPrice: d('80000'),
        ),
      ],
    ),
  );
  await sv.treasury.create(
    VoucherInput(
      type: 'expense',
      date: '2026-02-02',
      cashboxId: sypBox,
      amount: d('806000'),
      rate: rate,
      equipmentId: truck,
      expenseTypeId: await id('SELECT id FROM expense_types ORDER BY id LIMIT 1'),
    ),
  );
  await sv.trading.saveAndPost(
    sale(
      [
        ItemInput(
          productId: gravel,
          unitId: m3,
          qty: d('25'),
          unitPrice: d('150000'),
        ),
      ],
      contact: cust,
      paid: '2000000',
      cur: 'SYP',
      rate: rate,
      box: sypBox,
    ),
  );
  // the rest of the programme, so every report has something to read
  final worker = await db.ins(
    "INSERT INTO employees(code,name,currency_code) VALUES('W9','عامل','USD')",
  );
  await sv.custody.issue(
    employeeId: worker,
    cashboxId: usdBox,
    amount: d('10'),
    date: '2026-03-02',
  );
  await sv.depreciation.setUp(
    equipmentId: truck,
    cost: d('1300'),
    salvage: d('100'),
    months: 12,
    start: '2026-01-10',
  );
  await sv.depreciation.run('2026-03-31');
  await sv.trading.saveAndPost(purchase(sand, m3, '10', '10', contact: supp));
  await sv.inventory.postCount('2026-03-05', {
    sand: (actual: d('9'), reason: 'عد'),
  });
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('01 opposite balances under an account that nets to nothing', () async {
    // one customer owes 100, another is owed 100, both before the period
    final other = await db.ins(
      "INSERT INTO contacts(code,name,is_customer) VALUES('C9','زبون آخر',1)",
    );
    await sv.accounting.post(
      date: '2026-01-10',
      sourceType: 'opening_contact',
      sourceId: cust,
      description: 'افتتاحي',
      lines: [
        JLine.dr('1200', 100000, currency: 'USD', contactId: cust),
        JLine.cr('1200', 100000, currency: 'USD', contactId: other),
      ],
    );
    final data = await report('trial', account: '1200', from: '2026-03-01');
    expect(data.rows.map((r) => r[1].trim()), hasLength(3));
    expect(data.rows.first.sublist(6), ['0.00', '0.00']);
    expect(data.totals![2], data.totals![3]);
    expect(data.totals![2], isNot('0.00'));
  });

  test('02 accounts 3900 and 4900 stay ordinary after the tree changes', () async {
    await sv.accounting.post(
      date: '2026-01-10',
      sourceType: 'opening_contact',
      sourceId: cust,
      description: 'افتتاحي',
      lines: [
        JLine.dr('1200', 5000, currency: 'USD', contactId: cust),
        JLine.cr('3900', 5000, currency: 'USD'),
      ],
    );
    final before = node(await chartOfAccounts(sv.db, '2026-12-31'), '3900')!;
    expect(before.balance, isNot(0));
    final group = await sv.accounts.addGroup('3', 'مجموعة حقوق');
    await sv.accounts.addGroup('4', 'مجموعة إيرادات');
    final tree = await chartOfAccounts(sv.db, '2026-12-31');
    final after = node(tree, '3900')!;
    expect(after.group, isFalse);
    expect(node(tree, '4900')!.group, isFalse);
    final (_, lines) = await ledgerOf(
      sv.db,
      after.lines,
      '2026-01-01',
      '2026-12-31',
    );
    expect(lines, isNotEmpty);
    expect(after.balance, before.balance);
    // nothing is posted to an aggregate account, and no id collides
    expect(group, isNot('3900'));
    await expectLater(
      sv.accounting.post(
        date: '2026-02-01',
        sourceType: 'opening_contact',
        sourceId: supp,
        description: 'x',
        lines: [
          JLine.dr(group, 1000, currency: 'USD'),
          JLine.cr('3900', 1000, currency: 'USD'),
        ],
      ),
      throwsA(isA<AppException>()),
    );
    await expectLater(report('trial', account: '9999'), throwsA(anything));
  });

  test('09 cash flows of accounts added by hand', () async {
    final machine = await sv.accounts.add('1', 'معدات مكتب');
    Future<void> pay(int id, List<JLine> lines) => sv.accounting.post(
      date: '2026-02-03',
      sourceType: 'opening_contact',
      sourceId: id,
      description: 'x',
      lines: [...lines, JLine.cr('1010', 30000, currency: 'USD', cashboxId: usdBox)],
    );
    // one payment for two things
    await pay(cust, [
      JLine.dr(machine, 20000, currency: 'USD'),
      JLine.dr('5400', 10000, currency: 'USD'),
    ]);
    var f = await cashFlow(sv, '2026-02-01', '2026-02-28');
    expect(f.unclassified, -20000);
    expect(f.operating, -10000);
    expect(f.bridged, f.operating);
    await sv.accounts.setCashClass(machine, 'investing');
    f = await cashFlow(sv, '2026-02-01', '2026-02-28');
    expect(f.unclassified, 0);
    expect(f.investing, -20000);
    expect(f.bridged, f.operating);
    expect(
      f.start + f.operating + f.investing + f.financing + f.of(['fx', 'opening']),
      f.end,
    );
  });

  test('08 every report builds over custody, depreciation, count and SYP', () async {
    await acceptanceBooks();
    for (final def in reportDefs.followedBy(reportDefs2)) {
      final params = RParams(from: '2026-01-01', to: '2026-12-31');
      await expectLater(def.build(sv, params), completes, reason: def.id);
    }
    final journal = await report('journal');
    final ledger = await report('ledger');
    expect(journal.totals![5], journal.totals![6]);
    expect(ledger.totals!.sublist(3, 5), journal.totals!.sublist(5));
    final trial = await report('trial');
    expect(trial.totals![1], 'الإجمالي (متوازن)');
    expect(trial.totals!.sublist(4, 6), journal.totals!.sublist(5));
  });

  test('04 the load: stock, cash, customer and profit, counted once', () async {
    await acceptanceBooks();
    Future<int> account(String code) => db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
      [code],
    );
    // in dollars at 0.0001: stock 295.60 sold for 375.00
    expect(-await account('4100'), d('375'));
    expect(await account('5100'), d('295.6'));
    expect(-await account('4100') - await account('5100'), d('79.4'));
    expect((await sv.inventory.balance(gravel)).qty, 0);
    // the customer still owes 1,750,000 SYP
    expect(
      await db.scalarInt(
        "SELECT SUM(debit_orig-credit_orig) FROM journal_lines WHERE contact_id=? AND currency_code='SYP'",
        [cust],
      ),
      d('1750000'),
    );
    expect(await cash(sypBox), d('11194000'));
    final checks = await sv.integrity.run();
    expect([for (final c in checks) if (!c.ok) c], isEmpty);
    expect(await db.q('PRAGMA foreign_key_check'), isEmpty);
    expect((await db.q('PRAGMA integrity_check')).single.values.single, 'ok');
  });

  test('07 price table writes and removes one unit and currency', () async {
    Future<int> count() => db.scalarInt('SELECT COUNT(*) FROM product_prices');
    await sv.products.savePrices([
      (product: sand, unit: m3, cur: 'SYP', kind: 'retail', was: null, price: d('150000')),
      (product: sand, unit: m3, cur: 'SYP', kind: 'wholesale', was: null, price: d('140000')),
      (product: sand, unit: m3, cur: 'USD', kind: 'retail', was: null, price: d('12')),
    ]);
    expect(await count(), 3);
    await sv.products.savePrices([
      (product: sand, unit: m3, cur: 'SYP', kind: 'retail', was: d('150000'), price: d('155000')),
      (product: sand, unit: m3, cur: 'USD', kind: 'retail', was: d('12'), price: null),
    ]);
    expect(await count(), 2);
    // margin over the price, markup over the cost: not the same figure
    expect(percentOf(d('30'), d('150')), '20.0%');
    expect(percentOf(d('30'), d('120')), '25.0%');
    expect(percentOf(d('30'), 0), '—');
  });

  test('05 an earlier purchase corrected: later cost follows', () async {
    final buy = await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '5', contact: supp),
    );
    await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('4'), unitPrice: d('9')),
      ], contact: cust),
    );
    await sv.trading.correctPosted(
      buy,
      purchase(sand, m3, '10', '6', contact: supp),
      'سعر الشراء',
    );
    final left = await sv.inventory.balance(sand);
    expect((left.qty, left.value), (d('6'), d('36')));
    expect((await sv.integrity.run()).where((c) => !c.ok), isEmpty);
    // the audit log keeps the entry as it was before the correction
    final log = await db.q(
      "SELECT old_data FROM audit_logs WHERE act='update' AND entity='invoice' AND old_data IS NOT NULL",
    );
    expect('${log.first['old_data']}', contains('entries'));
  });

  test('06 a dollar debt paid in pounds: rates differ, books balance', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '10', '5', contact: supp));
    await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('10'), unitPrice: d('10')),
      ], contact: cust),
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-05',
        cashboxId: sypBox,
        amount: d('900000'),
        rate: Fx.parse('0.0001', Fx.rScale),
        contactId: cust,
        debtCurrency: 'USD',
        debtAmount: d('100'),
      ),
    );
    await expectBalanced();
    final trial = await report('trial');
    expect(trial.totals![1], 'الإجمالي (متوازن)');
    // 900,000 pounds are 90 dollars: 10 lost on the rate
    expect(
      await db.scalarInt(
        "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='5500'",
      ),
      d('10'),
    );
  });

  test('11 the designer knows the balance before and after an invoice', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '5', contact: supp));
    Future<int> sell(String qty, {String paid = '0', String date = '2026-02-02'}) =>
        sv.trading.saveAndPost(
          InvoiceInput(
            docType: 'sale',
            date: date,
            currency: 'USD',
            rate: Fx.rScale,
            contactId: cust,
            paid: d(paid),
            cashboxId: usdBox,
            items: [
              ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('10')),
            ],
          ),
        );
    Future<(String?, String?)> balances(int id) async {
      final f = (await invoiceDoc(sv, id)).fields;
      return (f['customer.balance_before'], f['customer.balance_after']);
    }

    final first = await sell('10', paid: '30');
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-02',
        cashboxId: usdBox,
        amount: d('20'),
        rate: Fx.rScale,
        contactId: cust,
        debtCurrency: 'USD',
        debtAmount: d('20'),
      ),
    );
    final second = await sell('5');
    expect(await balances(first), ('0.00', '70.00 لنا'));
    expect(await balances(second), ('50.00 لنا', '100.00 لنا'));
    // a later day changes nothing before it
    await sell('1', date: '2026-02-09');
    expect(await balances(second), ('50.00 لنا', '100.00 لنا'));
    // correcting the first keeps its place in the day
    await sv.trading.correctPosted(
      first,
      InvoiceInput(
        docType: 'sale',
        date: '2026-02-02',
        currency: 'USD',
        rate: Fx.rScale,
        contactId: cust,
        items: [
          ItemInput(productId: sand, unitId: m3, qty: d('8'), unitPrice: d('10')),
        ],
      ),
      'كمية',
    );
    expect(await balances(first), ('0.00', '80.00 لنا'));
    // the second still shows what was true when it was issued
    expect(await balances(second), ('50.00 لنا', '100.00 لنا'));
    // nothing is invented for a cancelled invoice
    await sv.trading.cancel(second, 'خطأ');
    expect(
      await balances(second),
      ('غير متوفر تاريخياً', 'غير متوفر تاريخياً'),
    );
    expect(fieldLabels, contains('customer.balance_before'));
  });
}
