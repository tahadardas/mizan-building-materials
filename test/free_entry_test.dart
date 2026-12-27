// The center's choice: nothing blocks recording or fixing a payment. A box may
// go below zero, a receipt may exceed the debt and an old sale stays editable.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/statements.dart';
import 'core_test.dart' hide main;

const sypRate = 1000000; // 0.0001 USD

Future<void> sound() async {
  final report = await sv.integrity.run();
  expect(
    report.where((x) => !x.ok).map((x) => '${x.title}: ${x.details}'),
    isEmpty,
  );
}

Future<int> bal(String code) => id(
  "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='$code'",
);

Future<int> boxBal(int box) => id(
  'SELECT COALESCE(SUM(debit_orig-credit_orig),0) FROM journal_lines WHERE cashbox_id=$box',
);

VoucherInput pay(
  String amount, {
  String date = '2026-02-03',
  int? box,
  int? rate,
  String type = 'drawing',
}) => VoucherInput(
  type: type,
  date: date,
  cashboxId: box ?? usdBox,
  amount: d(amount),
  rate: rate ?? r1,
);

VoucherInput receipt(String amount, {String date = '2026-02-03'}) =>
    VoucherInput(
      type: 'receipt',
      date: date,
      cashboxId: usdBox,
      amount: d(amount),
      rate: r1,
      contactId: cust,
      debtCurrency: 'USD',
      debtAmount: d(amount),
    );

InvoiceInput sell(String qty, String date, {String paid = '0'}) => InvoiceInput(
  docType: 'sale',
  date: date,
  currency: 'USD',
  rate: r1,
  contactId: cust,
  cashboxId: usdBox,
  paid: d(paid),
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('12')),
  ],
);

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('money can be paid out of an empty box and fixed later', () async {
    final had = await boxBal(usdBox);
    final a = await sv.treasury.create(pay('999999999'));
    expect(await boxBal(usdBox), had - d('999999999'));
    await sv.treasury.replace(a, pay('5'), reason: 'تصحيح');
    expect(await boxBal(usdBox), had - d('5'));
    await sound();
  });

  test('the limit can be switched back on', () async {
    await sv.accounting.setSetting('strict_limits', '1');
    await expectLater(
      sv.treasury.create(pay('999999999')),
      throwsA(isA<AppException>()),
    );
  });

  test('a foreign receipt is editable after money was paid out', () async {
    final a = await sv.treasury.create(
      pay('1000000', box: sypBox, rate: sypRate, type: 'capital'),
    );
    await sv.treasury.create(
      pay('400000', box: sypBox, rate: sypRate, date: '2026-02-05'),
    );
    await sv.treasury.replace(
      a,
      pay('900000', box: sypBox, rate: sypRate, type: 'capital'), reason: 'تصحيح');
    expect(await boxBal(sypBox), d('500000'));
    // a forgotten payment, entered with its old date
    await sv.treasury.create(
      pay('100000', box: sypBox, rate: sypRate, date: '2026-02-01'),
    );
    await sound();
  });

  test('a receipt can exceed the debt, and be edited freely', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '20', '5', paid: '0', contact: supp),
    );
    await sv.trading.saveAndPost(sell('2', '2026-02-02'));
    final a = await sv.treasury.create(receipt('50'));
    expect(await bal('1200'), d('-26'));
    await sv.treasury.replace(a, receipt('10'), reason: 'تصحيح');
    expect(await bal('1200'), d('14'));
    await sound();
  });

  test('an old sale is edited after later sales and purchases', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '20', '5', paid: '0', contact: supp),
    );
    final first = await sv.trading.saveAndPost(sell('2', '2026-02-02'));
    await sv.trading.saveAndPost(sell('3', '2026-02-05'));
    final edited = await sv.trading.correctPosted(
      first,
      sell('4', '2026-02-02'),
      'تعديل',
    );
    expect(edited, first);
    expect(await stock(sand), d('13'));
    expect(await bal('1200'), d('84'));
    expect(await bal('5100'), d('35'));
    await sound();
  });

  test('an old sale is edited even after the material was counted', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '20', '5', paid: '0', contact: supp),
    );
    final first = await sv.trading.saveAndPost(sell('2', '2026-02-02'));
    await sv.inventory.postCount('2026-02-10', {
      sand: (actual: d('17'), reason: 'جرد'),
    });
    await sv.trading.correctPosted(first, sell('4', '2026-02-02'), 'تعديل');
    expect(await stock(sand), d('15'));
    await sound();
  });

  test('a sale made below zero is editable after the stock arrived', () async {
    await sv.accounting.setSetting('allow_negative_stock', '1');
    final a = await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: '2026-02-02',
        currency: 'USD',
        rate: r1,
        contactId: cust,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('2'),
            unitPrice: d('12'),
            estUnitCost: d('5'),
          ),
        ],
      ),
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-03',
        currency: 'USD',
        rate: r1,
        contactId: supp,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('20'),
            unitPrice: d('6'),
          ),
        ],
      ),
    );
    await sv.trading.saveAndPost(sell('3', '2026-02-05'));
    await sv.trading.correctPosted(a, sell('4', '2026-02-02'), 'تعديل');
    expect(await stock(sand), d('13'));
    expect(await bal('1200'), d('84'));
    await sound();
  });

  test('a worker is paid with nothing owed: it is a wage expense', () async {
    await db.ins(
      "INSERT INTO employees(code,name,pay_system,wage,currency_code,workdays_per_week,hours_per_day) VALUES('W9','سائق','daily',0,'USD',6,80000)",
    );
    final w = await id("SELECT id FROM employees WHERE code='W9'");
    VoucherInput v(String type, String amount) => VoucherInput(
      type: type,
      date: '2026-02-03',
      cashboxId: usdBox,
      amount: d(amount),
      rate: r1,
      employeeId: w,
    );
    // recorded first as an advance, then edited into a wage
    final a = await sv.treasury.create(v('advance', '40'));
    await sv.treasury.replace(a, v('wage', '40'), reason: 'تصحيح');
    expect(await bal('5200'), d('40'));
    expect(await bal('2200'), 0);
    expect(await bal('1300'), 0);
    await sound();

    // paying beyond the wages has its own rule
    await sv.accounting.setSetting('wage_within_due', '1');
    await expectLater(
      sv.treasury.create(v('wage', '5')),
      throwsA(predicate((e) => '$e'.contains('لا يوجد أجر'))),
    );
  });

  test('an old management expense leaves the box, not the profit', () async {
    final type = await id(
      "SELECT id FROM expense_types WHERE name LIKE '%إدارة سابقة%'",
    );
    final box = await boxBal(usdBox);
    await sv.treasury.create(
      VoucherInput(
        type: 'expense',
        date: '2026-02-03',
        cashboxId: usdBox,
        amount: d('90'),
        rate: r1,
        expenseTypeId: type,
      ),
    );
    expect(await boxBal(usdBox), box - d('90'));
    expect(await bal('3500'), d('90'));
    final s = await sv.partners.statement('2026-01-01', '2026-12-31');
    expect(s.netProfit, 0);
    final report = await partnersReport(
      sv,
      RParams(from: '2026-01-01', to: '2026-12-31'),
    );
    expect(
      report.rows.firstWhere((r) => r.first.contains('إدارة سابقة'))[1],
      '90.00',
    );
    final sheet = await balancesAt(sv, '2026-12-31');
    expect(sheet.totalAssets, sheet.totalClaims);
    await sound();
  });
}
