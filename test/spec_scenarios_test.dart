// The center's own scenarios T01..T30, with the numbers given for them, in
// pounds as the accounting currency where the numbers are in pounds.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/custody_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';

import 'core_test.dart';
import 'free_entry_test.dart' show bal, sound;

const one = Fx.rScale;
int rt(int n) => n * one;
final refused = throwsA(isA<AppException>());

/// The books kept in pounds.
Future<void> pounds() async {
  await db.close();
  await setup();
  await db.upd('DELETE FROM journal_lines');
  await db.upd('DELETE FROM journal_entries');
  await db.upd('DELETE FROM vouchers');
  await db.upd('DELETE FROM exchange_rates');
  await sv.accounting.setSetting('base_currency', 'SYP');
  await db.upd("UPDATE currencies SET is_base=(code='SYP')");
}

InvoiceInput doc(
  String type,
  String qty,
  String price, {
  String date = '2026-02-02',
  String cur = 'SYP',
  String paid = '0',
  String discount = '0',
  int? product,
  int? unit,
  String? key,
  int? original,
  int? originalItem,
}) => InvoiceInput(
  docType: type,
  date: date,
  currency: cur,
  rate: one,
  contactId: type.startsWith('sale') ? cust : supp,
  paid: d(paid),
  cashboxId: cur == 'SYP' ? sypBox : usdBox,
  discount: d(discount),
  requestKey: key,
  originalInvoiceId: original,
  items: [
    ItemInput(
      productId: product ?? sand,
      unitId: unit ?? m3,
      qty: d(qty),
      unitPrice: d(price),
      originalItemId: originalItem,
    ),
  ],
);

/// A day of February 2026; the 7th is a Saturday, the 13th a Friday.
String on(int day) => '2026-02-${'$day'.padLeft(2, '0')}';

Future<int> post(InvoiceInput i) => sv.trading.saveAndPost(i);
Future<int> itemOf(int invoice) =>
    id('SELECT id FROM invoice_items WHERE invoice_id=?', [invoice]);
Future<int> stockValue() async => (await sv.inventory.balance(sand)).value;
Future<int> worker(String cur, String wage) => db.ins(
  "INSERT INTO employees(code,name,currency_code,pay_system,pay_mode,wage,workdays_per_week,hours_per_day,off_days) VALUES(?,'عامل',?,'weekly','weekly',?,6,80000,'5')",
  ['W${DateTime.now().microsecondsSinceEpoch}', cur, d(wage)],
);

/// [trips] loads of 25 m3 at 70000, each with its diesel and driver.
Future<void> loads(int trips) async {
  final truck = await id("SELECT id FROM equipment WHERE name='التريلا'");
  final driver = await worker('SYP', '0');
  for (var k = 0; k < trips; k++) {
    await sv.equipment.addExpense(
      equipmentId: truck,
      date: '2026-02-01',
      kind: 'fuel',
      liters: d('52'),
      amount: d('806000'),
      currency: 'SYP',
      rate: one,
      payment: 'cash',
      cashboxId: sypBox,
    );
    await post(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-01',
        currency: 'SYP',
        rate: one,
        contactId: supp,
        freightMode: 'own',
        freightAmount: d('956000'),
        freightEquipmentId: truck,
        driverId: driver,
        driverTrips: 1,
        driverRate: d('150000'),
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('25'),
            unitPrice: d('70000'),
          ),
        ],
      ),
    );
  }
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('T01 one load of sand is costed once', () async {
    await pounds();
    await loads(1);
    expect(await stockValue(), d('2706000'));
    expect((await sv.inventory.avgCost(sand)), d('108240'));
    await sound();
  });

  test('T02 and T03: twenty loads bought and sold', () async {
    await pounds();
    await loads(20);
    for (var k = 0; k < 20; k++) {
      await post(doc('sale', '25', '200000'));
    }
    expect(-await bal('4100'), d('100000000'));
    expect(await bal('5100'), d('54120000'));
    expect(-await bal('4100') - await bal('5100'), d('45880000'));
    await sound();
  });

  test('T04 weighted average', () async {
    await pounds();
    await post(doc('purchase', '100', '70000'));
    await post(doc('purchase', '50', '100000'));
    expect(await stockValue(), d('12000000'));
    expect(await sv.inventory.avgCost(sand), d('80000'));
    await post(doc('sale', '30', '100000'));
    expect(await bal('5100'), d('2400000'));
    expect(await stock(sand), d('120'));
    expect(await stockValue(), d('9600000'));
  });

  test('T05 discount and return', () async {
    await pounds();
    await post(doc('purchase', '25', '100000'));
    final s = await post(doc('sale', '25', '200000', discount: '250000'));
    await post(
      doc(
        'sale_return',
        '5',
        '200000',
        original: s,
        originalItem: await itemOf(s),
      ),
    );
    expect(-await bal('4100'), d('3800000'));
    expect(await bal('5100'), d('2000000'));
    await sound();
  });

  test('T06 a ton of cement is twenty bags', () async {
    await post(
      doc('purchase', '1', '100', cur: 'USD', product: cement, unit: ton),
    );
    await post(doc('sale', '7', '10', cur: 'USD', product: cement, unit: bag));
    // cement is kept in bags: 13 of them, which is 0.65 of a ton
    expect(await stock(cement), d('13'));
    await sound();
  });

  test('T07 bags return at the factor they were sold at', () async {
    Future<void> perMetre(int factor) => db.upd(
      'UPDATE product_units SET factor=?, factor_confirmed=1 WHERE product_id=? AND unit_id=?',
      [factor, sand, bag],
    );
    await perMetre(5000000); // 20 bags to the metre
    await post(doc('purchase', '2', '100', cur: 'USD'));
    final s = await post(doc('sale', '20', '10', cur: 'USD', unit: bag));
    expect(await stock(sand), d('1'));
    await perMetre(4000000); // now 25
    await post(
      doc(
        'sale_return',
        '20',
        '10',
        cur: 'USD',
        unit: bag,
        original: s,
        originalItem: await itemOf(s),
      ),
    );
    expect(await stock(sand), d('2'));
    await sound();
  });

  Future<int> voucher(
    String type,
    String amount, {
    int? box,
    int? contact,
    int? employee,
    int? rate,
    String date = '2026-02-03',
    String? key,
  }) => sv.treasury.create(
    VoucherInput(
      type: type,
      date: date,
      cashboxId: box ?? sypBox,
      contactId: contact,
      employeeId: employee,
      amount: d(amount),
      rate: rate ?? one,
      requestKey: key,
    ),
  );

  test('T08 a debt paid in two parts', () async {
    await pounds();
    await sv.treasury.openContact(cust, {
      'SYP': (rate: one, receivable: d('3750000'), payable: 0),
    }, '2026-02-01');
    await voucher('receipt', '1000000', contact: cust);
    await voucher('receipt', '2750000', contact: cust);
    expect(await bal('1200'), 0);
  });

  test('T09 the exchange difference, collected and paid', () async {
    await pounds();
    await sv.treasury.openContact(cust, {
      'USD': (rate: rt(15000), receivable: d('100'), payable: 0),
    }, '2026-02-01');
    await voucher('receipt', '100', box: usdBox, contact: cust, rate: rt(16000));
    // more pounds for the same dollars collected: a gain
    expect(await bal('5500'), -d('100000'));
    await sv.treasury.openContact(supp, {
      'USD': (rate: rt(15000), receivable: 0, payable: d('100')),
    }, '2026-02-01');
    await voucher('payment', '100', box: usdBox, contact: supp, rate: rt(16000));
    // the dollars paid out cost 16000, the debt stood at 15000: a loss
    expect(await bal('5500'), 0);
    expect(await bal('2100'), 0);
    await sound();
  });

  test('T10 an advance settled at another rate', () async {
    await pounds();
    await voucher('capital', '100', box: usdBox, rate: rt(15000));
    final w = await worker('USD', '100');
    await voucher('advance', '100', box: usdBox, employee: w, rate: rt(15000));
    for (var day = 7; day <= 12; day++) {
      await sv.payroll.setAttendance(w, on(day), 'full');
    }
    await sv.payroll.post(
      w,
      '2026-02-07',
      '2026-02-13',
      advanceDeduct: d('100'),
      rate: rt(16000),
    );
    expect(await bal('1300'), 0);
    expect(await bal('5500'), isNot(0));
    await sound();
  });

  test('T11 a week with an absence, lateness, overtime and an advance', () async {
    await pounds();
    await voucher('capital', '1000000');
    final w = await worker('SYP', '600000');
    await voucher('advance', '100000', employee: w);
    for (var day = 7; day <= 10; day++) {
      await sv.payroll.setAttendance(w, on(day), 'full');
    }
    await sv.payroll.setAttendance(
      w,
      on(11),
      'full',
      late: d('2'),
      overtime: d('3'),
    );
    await sv.payroll.setAttendance(w, on(12), 'absent');
    final c = await sv.payroll.calculate(w, on(7), on(13));
    expect(c.earnedBefore(0, 0), d('512500'));
    final p = await sv.payroll.post(
      w,
      on(7),
      on(13),
      advanceDeduct: d('100000'),
      rate: one,
    );
    expect(await id('SELECT net FROM payroll_entries WHERE id=?', [p]), d('412500'));
  });

  test('T12 and T13 rentals earn and move no stock', () async {
    await pounds();
    var n = 0;
    for (final (hours, rate) in [(3, '500000'), (4, '750000')]) {
      final eq = await db.ins(
        "INSERT INTO equipment(code,name,type) VALUES('R${n++}','R$n','x')",
      );
      await sv.equipment.addRental(
        equipmentId: eq,
        date: '2026-02-05',
        contactId: cust,
        hours: d('$hours'),
        hourRate: d(rate),
        currency: 'SYP',
        rate: one,
      );
    }
    expect(-await bal('4300'), d('4500000'));
    expect(await id('SELECT COUNT(*) FROM inventory_movements'), 0);
  });

  test('T14 custody handed out, spent and returned', () async {
    final w = await worker('USD', '0');
    await sv.custody.issue(
      employeeId: w,
      cashboxId: usdBox,
      amount: d('500'),
      date: '2026-02-01',
    );
    await sv.custody.settle(
      employeeId: w,
      currency: 'USD',
      date: '2026-02-02',
      expenses: [
        CustodyExpense(
          amount: d('320'),
          expenseTypeId: await id('SELECT id FROM expense_types LIMIT 1'),
        ),
      ],
      returnAmount: d('180'),
      returnCashboxId: usdBox,
    );
    expect(await bal('1310'), 0);
  });

  test('T15 closing the first day ignores the second', () async {
    await pounds();
    await voucher('capital', '1000000', date: '2026-02-01');
    await voucher('capital', '300000', date: '2026-02-02');
    final c = await sv.treasury.closeCashbox('2026-02-01', sypBox, d('1000000'));
    expect(await id('SELECT diff FROM cash_closings WHERE id=?', [c]), 0);
  });

  test('T16 an old purchase is not pulled from under its sales', () async {
    final p = await post(doc('purchase', '10', '5', cur: 'USD'));
    await post(doc('sale', '4', '8', cur: 'USD', date: '2026-02-03'));
    await expectLater(() => sv.trading.cancel(p, 'x'), refused);
    await sound();
  });

  test('T17 and T18 one request, one document', () async {
    final i = doc('purchase', '10', '5', cur: 'USD', key: 'same');
    final a = await post(i);
    expect(await post(i), a);
    final j = doc('purchase', '1', '5', cur: 'USD', key: 'twice');
    final both = await Future.wait([post(j), post(j)]);
    expect(both.first, both.last);
    expect(await id('SELECT COUNT(*) FROM invoices'), 2);
    expect(await stock(sand), d('11'));
  });

  Future<String> books() async => [
    for (final t in [
      'invoices',
      'invoice_items',
      'inventory_movements',
      'journal_entries',
      'journal_lines',
      'stock_balances',
    ])
      '$t:${await db.q('SELECT * FROM $t')}',
  ].join();

  for (final (name, trigger) in [
    ('T19 after the header', 'BEFORE INSERT ON invoice_items'),
    ('T20 after the stock moves', 'BEFORE INSERT ON journal_entries'),
    (
      'T21 after the entry',
      "BEFORE UPDATE OF status ON invoices WHEN NEW.status='posted'",
    ),
  ]) {
    test('$name a failure leaves nothing behind', () async {
      await post(doc('purchase', '10', '5', cur: 'USD'));
      final before = await books();
      await db.customStatement(
        "CREATE TRIGGER boom $trigger BEGIN SELECT RAISE(ABORT,'boom'); END",
      );
      await expectLater(
        post(doc('sale', '3', '8', cur: 'USD')),
        throwsA(anything),
      );
      await db.customStatement('DROP TRIGGER boom');
      expect(await books(), before);
    });
  }

  test('T22 a document is reversed once', () async {
    await post(doc('purchase', '10', '5', cur: 'USD'));
    final s = await post(doc('sale', '3', '8', cur: 'USD'));
    await sv.trading.cancel(s, 'x');
    await expectLater(() => sv.trading.cancel(s, 'x'), refused);
    expect(await stock(sand), d('10'));
    await sound();
  });

  test('T23 and T24 returns add up to the sale and no further', () async {
    await post(doc('purchase', '10', '3.3333', cur: 'USD'));
    final s = await post(
      doc('sale', '7', '9.99', cur: 'USD', discount: '1.11'),
    );
    final item = await itemOf(s);
    Future<int> back(String qty) async => post(
      doc(
        'sale_return',
        qty,
        '9.99',
        cur: 'USD',
        original: s,
        originalItem: item,
      ),
    );
    for (final qty in ['1.5', '2.25', '3.25']) {
      await back(qty);
    }
    expect(await bal('4100'), 0);
    expect(await bal('5100'), 0);
    expect(await bal('1200'), 0);
    await expectLater(back('0.0001'), refused);
    await sound();
  });

  test('T25 a document cannot be slipped before later movements', () async {
    await post(doc('purchase', '10', '5', cur: 'USD', date: '2026-02-05'));
    await expectLater(
      post(doc('sale', '1', '8', cur: 'USD', date: '2026-02-01')),
      refused,
    );
  });

  test('T26 nothing enters a closed period', () async {
    await sv.accounting.setSetting('closed_through', '2026-01-31');
    await expectLater(
      post(doc('purchase', '1', '5', cur: 'USD', date: '2026-01-10')),
      refused,
    );
    await expectLater(voucher('capital', '1', date: '2026-01-10'), refused);
  });

  test('T30 profit in the reports is the profit in the journal', () async {
    await pounds();
    await loads(2);
    await post(doc('sale', '30', '200000'));
    final rows = await sv.profit.byProduct(
      from: '2026-01-01',
      to: '2026-12-31',
      like: '%',
    );
    int total(String k) => rows.fold<int>(0, (a, r) => a + (r[k] as int));
    expect(total('rev'), -await bal('4100'));
    expect(total('cost'), await bal('5100'));
    final audit = await sv.audit.run('2026-01-01', '2026-12-31');
    expect(
      [
        for (final c in audit)
          if (c.status.name == 'error' || c.status.name == 'critical') c.title,
      ],
      isEmpty,
    );
  });
}
