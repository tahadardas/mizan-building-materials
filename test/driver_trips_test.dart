// The center's own truck brings a purchase: the driver is a worker card, his
// trips are counted on the invoice and his pay lands on his own account.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'core_test.dart' hide main;

late int truck, driver;

Future<void> fleet() async {
  await setup();
  truck = await db.ins(
    "INSERT INTO equipment(code,name) VALUES('T1','تريلا المركز')",
  );
  driver = await db.ins(
    "INSERT INTO employees(code,name,currency_code) VALUES('D1','أبو أحمد','USD')",
  );
}

InvoiceInput load({
  int trips = 3,
  String rate = '10',
  int? who,
  String? area,
  String? payIn,
}) => InvoiceInput(
      docType: 'purchase',
      date: '2026-02-01',
      currency: 'USD',
      rate: r1,
      contactId: supp,
      items: [
        ItemInput(productId: sand, unitId: m3, qty: d('30'), unitPrice: d('5')),
      ],
      freightMode: 'own',
      freightEquipmentId: truck,
      driverId: who,
      driverTrips: trips,
      driverRate: d(rate),
      driverArea: area,
      driverCurrency: payIn,
    );

Future<int> owed() => id(
  "SELECT COALESCE(SUM(l.credit_orig-l.debit_orig),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='2200' AND l.employee_id=$driver",
);

Future<void> sound() async {
  final report = await sv.integrity.run();
  expect(
    report.where((x) => !x.ok).map((x) => '${x.title}: ${x.details}'),
    isEmpty,
  );
}

void main() {
  test('the driver is owed trips × rate, and a wage voucher pays it', () async {
    await fleet();
    await sv.trading.saveAndPost(load(who: driver));
    expect(await owed(), d('30'));
    await sv.treasury.create(
      VoucherInput(
        type: 'wage',
        date: '2026-02-02',
        cashboxId: usdBox,
        amount: d('30'),
        rate: r1,
        employeeId: driver,
      ),
    );
    expect(await owed(), 0);
    await sound();
  });

  test('cancelling the invoice takes the driver pay back', () async {
    await fleet();
    final inv = await sv.trading.saveAndPost(load(who: driver));
    await sv.trading.cancel(inv, 'خطأ', reverseDate: '2026-02-01');
    expect(await owed(), 0);
    await sound();
  });

  test('a driver needs at least one trip', () async {
    await fleet();
    await expectLater(
      sv.trading.saveAndPost(load(who: driver, trips: 0)),
      throwsA(anything),
    );
    expect(await owed(), 0);
  });

  test('a worker card can be paid monthly or by the trip', () async {
    await fleet();
    Future<int> card(String mode, {int wage = 0, int rate = 0}) =>
        sv.master.save('employees', 'employees', null, {
          'name': '$mode $wage',
          'currency_code': 'USD',
          'pay_mode': mode,
          'wage': wage,
          'trip_rate': rate,
        });
    final monthly = await card('monthly', wage: d('310'));
    final full = await sv.payroll.calculate(
      monthly,
      '2026-01-01',
      '2026-01-31',
    );
    expect(full.base, d('310'));
    expect(full.missingDates, isEmpty);
    // half of April, then one absent day
    await sv.payroll.setAttendance(monthly, '2026-04-02', 'absent');
    final half = await sv.payroll.calculate(
      monthly,
      '2026-04-01',
      '2026-04-15',
    );
    expect(half.base, d('155'));
    expect(half.absenceDeduction, Fx.mulDiv(d('310'), 1, 30));
    final byTrip = await card('trip', rate: d('7'));
    final none = await sv.payroll.calculate(
      byTrip,
      '2026-01-01',
      '2026-01-31',
    );
    expect(none.base, 0);
    expect(none.missingDates, isEmpty);
  });

  test('pay for an area in pounds on a dollar invoice', () async {
    await fleet();
    await sv.currency.setRate('SYP', 1000000, '2026-01-01');
    await sv.trading.saveAndPost(
      load(who: driver, trips: 1, rate: '75000', area: 'عدرا', payIn: 'SYP'),
    );
    final line = await db.q1(
      "SELECT l.currency_code c,l.credit_orig v,je.description FROM journal_lines l JOIN journal_entries je ON je.id=l.entry_id WHERE l.employee_id=$driver",
    );
    expect(line!['c'], 'SYP');
    expect(line['v'], d('75000'));
    await sound();
  });

  test('the report counts each driver\'s trips, pay and balance', () async {
    await fleet();
    await sv.trading.saveAndPost(load(who: driver));
    await sv.trading.saveAndPost(load(who: driver, trips: 2));
    final r = await [...reportDefs, ...reportDefs2]
        .firstWhere((x) => x.id == 'driver_trips')
        .build(sv, RParams(from: '2026-01-01', to: '2026-12-31'));
    final sum = r.rows.firstWhere((x) => x.first == 'مجموع أبو أحمد');
    expect(sum, contains('5'));
    expect(sum.join(' '), contains('50.00'));
    expect(r.rows.where((x) => x.contains('أبو أحمد')), hasLength(2));
  });
}
