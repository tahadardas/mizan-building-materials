// Cards, rates, users and operations can be removed; what is in use is kept.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/features/settings/recycle_bin.dart';
import 'core_test.dart' hide main;

Future<int> _count(String sql) => db.scalarInt(sql);

void main() {
  test('an unused card is deleted, a used one is refused', () async {
    await setupDeleting();
    await sv.master.delete('contacts', 'contacts', cust);
    expect(await _count('SELECT COUNT(*) FROM contacts WHERE id=$cust'), 0);

    await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '5', paid: '0', contact: supp),
    );
    for (final (table, id) in [('contacts', supp), ('products', sand)]) {
      await expectLater(
        sv.master.delete(table, table, id),
        throwsA(isA<AppException>()),
      );
    }
    await sv.master.delete('products', 'products', cement);
    expect(await _count('SELECT COUNT(*) FROM products WHERE id=$cement'), 0);
  });

  test('a trip and a rental go to the bin', () async {
    await setupDeleting();
    final eq = await db.ins(
      "INSERT INTO equipment(code,name,type) VALUES('T1','تريلا','truck')",
    );
    final trip = await sv.equipment.addTrip(
      equipmentId: eq,
      date: '2026-02-01',
      kind: 'outbound',
      driver: 'أحمد',
    );
    final rent = await sv.equipment.addRental(
      equipmentId: eq,
      date: '2026-02-01',
      contactId: cust,
      hours: d('2') ~/ 100,
      hourRate: d('10'),
      currency: 'USD',
      rate: r1,
    );
    await sv.equipment.deleteDoc('trip', trip);
    await sv.equipment.deleteDoc('rental', rent);
    expect(
      await _count("SELECT COUNT(*) FROM journal_entries WHERE source_type='rental'"),
      0,
    );
    expect(await _count('SELECT COUNT(*) FROM equipment_rentals WHERE number>0'), 0);
    expect((await deletedDocuments(sv)).length, 2);
  });

  test('a rate is corrected and removed', () async {
    await setupDeleting();
    await sv.currency.setRate('SYP', 100, '2026-01-01');
    final id = await _count('SELECT MAX(id) FROM exchange_rates');
    await sv.currency.updateRate(id, 200, '2026-01-02');
    expect(
      await _count('SELECT rate_to_base FROM exchange_rates WHERE id=$id'),
      200,
    );
    await sv.currency.deleteRate(id);
    expect(await _count('SELECT COUNT(*) FROM exchange_rates WHERE id=$id'), 0);
  });

  test('a pay sheet and a custody movement go to the bin', () async {
    await setupDeleting();
    final emp = await sv.master.save('employees', 'employees', null, {
      'name': 'سامر',
      'pay_mode': 'monthly',
      'wage': d('300'),
      'currency_code': 'USD',
    });
    final pay = await sv.payroll.post(emp, '2026-03-01', '2026-03-31', rate: r1);
    await sv.payroll.delete(pay);
    // the month is free to run again
    await sv.payroll.post(emp, '2026-03-01', '2026-03-31', rate: r1);

    final cus = await sv.custody.issue(
      employeeId: emp,
      cashboxId: usdBox,
      amount: d('10'),
      date: '2026-03-02',
    );
    await sv.custody.delete(cus);
    expect(
      await _count("SELECT COUNT(*) FROM journal_entries WHERE source_type='custody'"),
      0,
    );
    expect((await deletedDocuments(sv)).length, 2);
  });

  test('pay sheet and custody movement are edited in place', () async {
    await setupDeleting();
    final emp = await sv.master.save('employees', 'employees', null, {
      'name': 'سامر',
      'pay_mode': 'monthly',
      'wage': d('300'),
      'currency_code': 'USD',
    });
    final pay = await sv.payroll.post(emp, '2026-03-01', '2026-03-31', rate: r1);
    final neu = await sv.payroll.replace(
      pay,
      emp,
      '2026-03-01',
      '2026-03-31',
      bonus: d('20'),
      rate: r1, reason: 'تصحيح');
    final p = await db.q('SELECT * FROM payroll_entries WHERE number>0');
    expect(p.single['id'], neu);
    expect(p.single['number'], 1);
    expect(p.single['net'], d('320'));

    final cus = await sv.custody.issue(
      employeeId: emp,
      cashboxId: usdBox,
      amount: d('10'),
      date: '2026-03-02',
    );
    await sv.custody.replace(
      cus,
      employeeId: emp,
      cashboxId: usdBox,
      amount: d('15'),
      date: '2026-03-02', reason: 'تصحيح');
    final c = await db.q('SELECT * FROM custody_txns WHERE number>0');
    expect(c.single['amount'], d('15'));
    expect(c.single['number'], 1);
    expect(await sv.custody.balance(emp, 'USD'), d('15'));
  });

  test('opening balances are removed and entered again', () async {
    await setupDeleting();
    await sv.inventory.postOpening(sand, d('5') , d('50'), '2026-01-01');
    await sv.inventory.deleteOpening(sand, reason: 'تصحيح');
    await sv.inventory.postOpening(sand, d('2'), d('20'), '2026-01-01');
    await sv.inventory.deleteOpening(sand, reason: 'تصحيح');
    expect((await sv.inventory.balance(sand)).qty, 0);

    Future<int> cash() => _count(
      "SELECT COALESCE(SUM(debit_orig-credit_orig),0) FROM journal_lines WHERE cashbox_id=$usdBox",
    );
    final before = await cash();
    await sv.treasury.setCashOpening(usdBox, d('100'), r1, '2026-01-01');
    await sv.treasury.setCashOpening(usdBox, d('40'), r1, '2026-01-01', reason: 'تصحيح');
    final opened = await cash();
    await sv.treasury.setCashOpening(usdBox, 0, r1, '2026-01-01', reason: 'تصحيح');
    expect(opened - await cash(), d('40'));
    expect(before, isNotNull);

    await sv.treasury.openContact(cust, {
      'USD': (rate: r1, receivable: d('7'), payable: 0),
    }, '2026-01-01');
    await sv.treasury.removeOpening('opening_contact', cust, reason: 'تصحيح');
    // the entry stays beside its undoing: nothing is owed
    expect(
      await _count(
        'SELECT COALESCE(SUM(debit_base-credit_base),0) FROM journal_lines WHERE contact_id=$cust',
      ),
      0,
    );
  });

  test('a stock count and a distribution can be taken back', () async {
    await setupDeleting();
    await sv.inventory.postOpening(sand, d('5'), d('50'), '2026-01-01');
    final count = await sv.inventory.postCount('2026-02-01', {
      sand: (actual: d('3'), reason: 'خطأ عد'),
    });
    await sv.inventory.deleteCount(count);
    expect((await sv.inventory.balance(sand)).qty, d('5'));
    expect(
      await _count(
        "SELECT COUNT(*) FROM journal_entries WHERE source_type='stock_count'",
      ),
      0,
    );
    expect(await sv.inventory.verifyBalances(), isEmpty);
    await expectLater(
      sv.partners.undistribute('2026-02', reason: 'تصحيح'),
      throwsA(isA<AppException>()),
    );
  });
}
