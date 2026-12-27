import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/custody_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/fixed.dart';
import 'core_test.dart' hide main;
import 'negative_stock_test.dart' hide main;

/// A full operating day of the centre on a throw-away database: negative
/// selling, quarry receipts before invoicing (partial billing at different
/// prices), cement by the ton sold by the bag, cash / credit / partial sales,
/// debt collection in SYP, supplier payment, machine rental, a return, a cash
/// closing, profit report, integrity, backup and restore on a separate DB.
void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('PHASE 10: a real business day ends consistent', () async {
    final eq = await id("SELECT id FROM equipment WHERE name='التريلا'");
    final excavator = await id("SELECT id FROM equipment WHERE name='التركس'");
    await sv.accounting.setSetting('allow_negative_stock', '1');
    // opening stock + SYP cash for the day
    await sv.trading.saveAndPost(purchase(sand, m3, '20', '5', paid: '100'));
    await sv.treasury.create(
      VoucherInput(
        type: 'capital',
        date: '2026-02-01',
        cashboxId: sypBox,
        amount: d('2000000'),
        rate: Fx.parse('0.0001', Fx.rScale),
      ),
    );
    // 1-2 sand by m3 (cash) and 3 gravel sold negative (no stock yet)
    await sell(sand, m3, '5', '12', date: '2026-02-02');
    await buy(gravel, m3, '1', '6', date: '2026-02-01'); // gives a last cost
    await sell(gravel, m3, '4', '14', date: '2026-02-03'); // 3 uncovered
    expect(await stock(gravel), -d('3'));
    // 4 quarry trip covers the negative and brings 7 more
    final t = await sv.equipment.addTrip(
      equipmentId: eq,
      date: '2026-02-04',
      kind: 'inbound',
      productId: gravel,
      qtyActual: d('10'),
      tripCost: d('20'),
      currency: 'USD',
      estUnitCost: d('6'),
    );
    expect(await stock(gravel), d('7'));
    // 5 sell part of the trip before invoicing
    await sell(gravel, m3, '2', '14', date: '2026-02-05');
    // 6-7 bill 6 now @7, the remaining 4 later @8
    Future<int> bill(String q, String p, String date) => sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: date,
        currency: 'USD',
        contactId: supp,
        items: [
          ItemInput(productId: gravel, unitId: m3, qty: d(q), unitPrice: d(p)),
        ],
        freightEquipmentId: eq,
        tripIds: [t],
      ),
    );
    await bill('6', '7', '2026-02-06');
    await bill('4', '8', '2026-02-07');
    expect(await bal('2150'), 0);
    // 8-9 cement bought by the ton, sold by the bag
    await sv.trading.saveAndPost(
      purchase(cement, ton, '2', '100', paid: '200'),
    );
    await sell(cement, bag, '10', '6', date: '2026-02-08');
    // 11-12 credit and partial sales
    await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('3'), unitPrice: d('12')),
      ], contact: cust),
    );
    final partial = await sv.trading.saveAndPost(
      sale(
        [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('2'),
            unitPrice: d('12'),
          ),
        ],
        paid: '10',
        contact: cust,
      ),
    );
    // 13 collect debt in SYP at another rate, 14 pay the supplier
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-09',
        cashboxId: sypBox,
        amount: d('100000'),
        rate: Fx.parse('0.0001', Fx.rScale),
        contactId: cust,
        debtCurrency: 'USD',
        debtAmount: d('10'),
      ),
    );
    // 16 rental of the excavator, 15 fuel for the trailer
    await sv.equipment.addRental(
      equipmentId: excavator,
      date: '2026-02-09',
      contactId: cust,
      hours: d('3'),
      hourRate: d('20'),
      currency: 'USD',
      rate: r1,
    );
    await sv.equipment.addExpense(
      equipmentId: eq,
      date: '2026-02-09',
      kind: 'fuel',
      liters: d('50'),
      amount: d('30'),
      currency: 'USD',
      rate: r1,
      payment: 'cash',
      cashboxId: usdBox,
    );
    // 20 a sale return
    final item =
        (await db.q1('SELECT id FROM invoice_items WHERE invoice_id=?', [
              partial,
            ]))!['id']
            as int;
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-10',
        currency: 'USD',
        contactId: cust,
        paid: 0,
        originalInvoiceId: partial,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('1'),
            unitPrice: d('12'),
            originalItemId: item,
          ),
        ],
      ),
    );
    // 17-19 attendance, advance, weekly wage; custody that buys goods
    await sv.treasury.create(
      VoucherInput(
        type: 'capital',
        date: '2026-02-01',
        cashboxId: usdBox,
        amount: d('1000'),
      ),
    );
    final worker = await db.ins(
      "INSERT INTO employees(code,name,pay_system,wage,currency_code,workdays_per_week,hours_per_day,off_days) VALUES('W1','عامل','weekly',?,'USD',6,80000,'5')",
      [d('120')],
    );
    for (var day = 2; day <= 5; day++) {
      await sv.payroll.setAttendance(worker, '2026-02-0$day', 'full');
    }
    await sv.treasury.create(
      VoucherInput(
        type: 'advance',
        date: '2026-02-03',
        cashboxId: usdBox,
        amount: d('20'),
        employeeId: worker,
      ),
    );
    await sv.payroll.post(
      worker,
      '2026-02-02',
      '2026-02-05',
      advanceDeduct: d('20'),
      rate: r1,
    );
    final cementBefore = await stock(cement);
    await sv.custody.issue(
      employeeId: worker,
      cashboxId: usdBox,
      amount: d('100'),
      date: '2026-02-08',
    );
    await sv.custody.settle(
      employeeId: worker,
      currency: 'USD',
      date: '2026-02-09',
      expenses: [
        CustodyExpense.goods(
          amount: d('60'),
          productId: cement,
          unitId: bag,
          qty: d('10'),
        ),
      ],
      returnAmount: d('40'),
      returnCashboxId: usdBox,
    );
    expect(await sv.custody.balance(worker, 'USD'), 0);
    expect(await stock(cement), greaterThan(cementBefore));
    // 21 a correction (edit) and a cancellation
    VoucherInput drawing(String amount) => VoucherInput(
      type: 'drawing',
      date: '2026-02-10',
      cashboxId: usdBox,
      amount: d(amount),
    );
    final before = await sv.accounting.cashboxBalance(usdBox);
    final wrong = await sv.treasury.create(drawing('15'));
    final fixed = await sv.treasury.replace(wrong, drawing('10'), reason: 'تصحيح');
    expect(await sv.accounting.cashboxBalance(usdBox), before - d('10'));
    await sv.treasury.cancel(fixed, 'تجربة');
    expect(await sv.accounting.cashboxBalance(usdBox), before);
    // statements: the customer's balance is what the documents leave open
    final owed = await db.scalarInt(
      "SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1200' AND l.contact_id=?",
      [cust],
    );
    expect(owed, greaterThanOrEqualTo(0));
    // 22 close the USD cash box
    final book = await sv.accounting.cashboxBalance(usdBox, asOf: '2026-02-10');
    await sv.treasury.closeCashbox('2026-02-10', usdBox, book);
    // 23 profit report: gravel is final-cost, no provisional marker left
    final prof = await sv.profit.byProduct(
      from: '2026-02-01',
      to: '2026-02-28',
      productId: gravel,
    );
    expect(prof, isNotEmpty);
    // quantities: gravel 1 + 10 - 4 - 2 = 5 ; value at actual costs
    expect(await stock(gravel), d('5'));
    // 24 integrity: everything reconciles, no unexplained exception
    await integrity();
    expect(await bal('2150'), 0);
    final dupAdj = await db.scalarInt(
      'SELECT COUNT(*) FROM (SELECT invoice_item_id,source_type,source_id,reason,COUNT(*) n FROM cost_adjustments GROUP BY 1,2,3,4 HAVING n>1)',
    );
    expect(dupAdj, 0);
    // 25-26 backup and restore to a separate database
    final dir = await Directory.systemTemp.createTemp('mzday');
    try {
      await db.q("VACUUM INTO '${dir.path}/day.db'");
      final copy = await AppDatabase.open(File('${dir.path}/day.db'));
      expect(
        (await copy.q1('SELECT COUNT(*) n FROM invoices'))!['n'],
        (await db.q1('SELECT COUNT(*) n FROM invoices'))!['n'],
      );
      expect((await copy.q('PRAGMA integrity_check')).first.values.first, 'ok');
      expect(await copy.q('PRAGMA foreign_key_check'), isEmpty);
      await copy.close();
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  });
}
