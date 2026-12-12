import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  Future<int> weekly(String wage, {String off = '5', int wd = 6}) => db.ins(
    "INSERT INTO employees(code,name,pay_system,wage,currency_code,workdays_per_week,hours_per_day,off_days) VALUES('W9','عامل','weekly',?,'USD',?,80000,?)",
    [d(wage), wd, off],
  );
  Future<void> fullDays(int emp, List<String> days) async {
    for (final x in days) {
      await sv.payroll.setAttendance(emp, x, 'full');
    }
  }

  test(
    'full scheduled week equals the weekly wage exactly; 3 days = 60',
    () async {
      final emp = await weekly('120');
      // Sat 7 .. Fri 13 March 2026: Friday is off => 6 scheduled days
      await fullDays(emp, [
        '2026-03-07',
        '2026-03-08',
        '2026-03-09',
        '2026-03-10',
        '2026-03-11',
        '2026-03-12',
      ]);
      var c = await sv.payroll.calculate(emp, '2026-03-07', '2026-03-13');
      expect(c.base, d('120'));
      expect(c.absenceDeduction, 0);
      expect(c.hourWage, d('2.5'));
      expect(c.missingDates, isEmpty);
      c = await sv.payroll.calculate(emp, '2026-03-07', '2026-03-09');
      expect(c.base, d('60'));
    },
  );

  test(
    'off day is not an absence; half day deducts half a day; no double hours',
    () async {
      final emp = await weekly('120');
      await fullDays(emp, [
        '2026-03-07',
        '2026-03-08',
        '2026-03-09',
        '2026-03-10',
      ]);
      await sv.payroll.setAttendance(
        emp,
        '2026-03-11',
        'half',
        short: d('2'),
      ); // hours ignored on half days
      await sv.payroll.setAttendance(emp, '2026-03-12', 'absent');
      final c = await sv.payroll.calculate(emp, '2026-03-07', '2026-03-13');
      expect(c.base, d('120'));
      expect(c.absenceDeduction, d('30')); // 20 + 10
      expect(c.hoursDeduction, 0);
      expect(c.earnedBefore(0, 0), d('90'));
    },
  );

  test('missing attendance blocks posting', () async {
    final emp = await weekly('120');
    await fullDays(emp, ['2026-03-07', '2026-03-08']);
    final c = await sv.payroll.calculate(emp, '2026-03-07', '2026-03-13');
    expect(c.missingDates.length, 4);
    await expectLater(
      () => sv.payroll.post(emp, '2026-03-07', '2026-03-13', rate: r1),
      throwsA(isA<AppException>()),
    );
  });

  test(
    'advance settled at its carrying value; fx goes to 5500, not wages',
    () async {
      final emp = await db.ins(
        "INSERT INTO employees(code,name,pay_system,wage,currency_code,workdays_per_week,hours_per_day) VALUES('W8','عامل','weekly',?,'SYP',6,80000)",
        [d('600000')],
      );
      // cash in the SYP box at 1 SYP = 0.0001 USD
      await sv.treasury.create(
        VoucherInput(
          type: 'capital',
          date: '2026-02-01',
          cashboxId: sypBox,
          amount: d('1000000'),
          rate: Fx.parse('0.0001', Fx.rScale),
        ),
      );
      // advance of 100,000 SYP when 1 SYP = 0.0001 USD (book 10 USD)
      await sv.treasury.create(
        VoucherInput(
          type: 'advance',
          date: '2026-03-01',
          cashboxId: sypBox,
          amount: d('100000'),
          rate: Fx.parse('0.0001', Fx.rScale),
          employeeId: emp,
        ),
      );
      for (final x in [
        '2026-03-02',
        '2026-03-03',
        '2026-03-04',
        '2026-03-05',
        '2026-03-07',
        '2026-03-08',
      ]) {
        await sv.payroll.setAttendance(emp, x, 'full');
      }
      // payroll at a new rate 1 SYP = 0.00012 USD
      await sv.payroll.post(
        emp,
        '2026-03-02',
        '2026-03-08',
        advanceDeduct: d('100000'),
        rate: Fx.parse('0.00012', Fx.rScale),
      );
      Future<int> bal(String c) async =>
          (await db.q1(
                'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
                [c],
              ))!['b']
              as int;
      expect(await bal('5200'), d('72')); // 600,000 SYP at 0.00012
      expect(await bal('1300'), 0); // advance fully cleared (orig and base)
      expect(
        await bal('5500'),
        -d('2'),
      ); // advance at today's rate 12 vs carried 10 => gain of 2
      await expectBalanced();
    },
  );

  test('D01 B12: absence on the weekly holiday never deducts', () async {
    final emp = await weekly('120');
    await fullDays(emp, [
      '2026-03-07',
      '2026-03-08',
      '2026-03-09',
      '2026-03-10',
      '2026-03-11',
      '2026-03-12',
    ]);
    await sv.payroll.setAttendance(emp, '2026-03-13', 'absent');
    final c = await sv.payroll.calculate(emp, '2026-03-07', '2026-03-13');
    expect(c.base, d('120'));
    expect(c.absenceDeduction, 0);
    expect(c.absentDays, 0);
    expect(c.overtime, 0);
  });

  test('D02 B12: work on the holiday is overtime, not a regular day', () async {
    final emp = await weekly('120');
    await fullDays(emp, [
      '2026-03-07',
      '2026-03-08',
      '2026-03-09',
      '2026-03-10',
      '2026-03-11',
      '2026-03-12',
    ]);
    await sv.payroll.setAttendance(emp, '2026-03-13', 'full');
    final c = await sv.payroll.calculate(emp, '2026-03-07', '2026-03-13');
    expect(c.fullDays, 6);
    expect(c.base, d('120'));
    expect(c.overtime, d('8')); // hours_per_day = 8
    expect(c.overtimePay, d('20')); // 8h x 2.5
  });

  test(
    'review: before hire not payable; a period is never posted twice',
    () async {
      final emp = await weekly('120');
      await db.upd("UPDATE employees SET hire_date='2026-03-09' WHERE id=?", [
        emp,
      ]);
      await expectLater(
        () => sv.payroll.setAttendance(emp, '2026-03-08', 'full'),
        throwsA(isA<AppException>()),
      );
      await fullDays(emp, [
        '2026-03-09',
        '2026-03-10',
        '2026-03-11',
        '2026-03-12',
      ]);
      final c = await sv.payroll.calculate(emp, '2026-03-07', '2026-03-13');
      expect(c.base, d('80'));
      expect(c.missingDates, isEmpty);
      await sv.payroll.post(emp, '2026-03-07', '2026-03-13', rate: r1);
      await expectLater(
        () => sv.payroll.post(emp, '2026-03-09', '2026-03-12', rate: r1),
        throwsA(isA<AppException>()),
      );
      // the snapshot keeps the wage used, whatever changes later
      await db.upd('UPDATE employees SET wage=? WHERE id=?', [d('999'), emp]);
      final e = await db.q1('SELECT wage_snapshot,net FROM payroll_entries');
      expect(e!['wage_snapshot'], d('120'));
      expect(e['net'], d('80'));
    },
  );
}
