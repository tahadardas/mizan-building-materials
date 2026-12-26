// Advances, custody and exchange rates must be counted once, at what they cost.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';

import 'core_test.dart';
import 'free_entry_test.dart' show bal, sound;

late int worker;
final refused = throwsA(isA<AppException>());

int rate(String r) => d(r) * 1000000; // money scale to rate scale

Future<int> advance(String date, String amount) => sv.treasury.create(
  VoucherInput(
    type: 'advance',
    date: date,
    cashboxId: usdBox,
    amount: d(amount),
    rate: r1,
    employeeId: worker,
  ),
);

int fx(String per) => d(per) * 1000000; // value of one SYP, as a rate

Future<void> syp(String amount, String per) => sv.treasury.create(
  VoucherInput(
    type: 'capital',
    date: '2026-02-01',
    cashboxId: sypBox,
    amount: d(amount),
    rate: fx(per),
  ),
);

Future<int> boxBase() => id(
  "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1010' AND l.cashbox_id=?",
  [sypBox],
);

void main() {
  setUp(() async {
    await setupDeleting();
    await db.upd(
      "INSERT INTO employees(code,name,currency_code,pay_system,wage) VALUES('W1','عامل','USD','weekly',?)",
      [d('60')],
    );
    worker = await id("SELECT id FROM employees WHERE code='W1'");
  });
  tearDown(() => db.close());

  test('a consumed advance is not cancelled', () async {
    final a = await advance('2026-02-01', '10');
    // the worker's advance was taken out of what he was owed
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-05',
        cashboxId: usdBox,
        amount: d('10'),
        rate: r1,
        employeeId: worker,
      ),
    );
    await expectLater(sv.treasury.cancel(a, 'x'), refused);
    await expectLater(sv.treasury.delete(a), refused);
    await sound();
  });

  test('an advance is paid back into the box', () async {
    await advance('2026-02-01', '10');
    final before = await cash(usdBox);
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-05',
        cashboxId: usdBox,
        amount: d('4'),
        rate: r1,
        employeeId: worker,
      ),
    );
    expect(await bal('1300'), d('6'));
    expect(await cash(usdBox), before + d('4'));
    await sound();
  });

  test('an advance already taken back is not deducted again', () async {
    await advance('2026-02-01', '10');
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-20',
        cashboxId: usdBox,
        amount: d('10'),
        rate: r1,
        employeeId: worker,
      ),
    );
    final c = await sv.payroll.calculate(worker, '2026-02-01', '2026-02-07');
    expect(c.advanceBalance, 0);
  });

  test('custody leaves the box at what the money cost', () async {
    await syp('1000', '0.01'); // worth 10
    await sv.custody.issue(
      employeeId: worker,
      cashboxId: sypBox,
      amount: d('1000'),
      date: '2026-02-02',
      rate: fx('0.02'),
    );
    expect(await boxBase(), 0);
    expect(await bal('1310'), d('20'));
    await sound();
  });

  test('spent custody is not cancelled', () async {
    final issued = await sv.custody.issue(
      employeeId: worker,
      cashboxId: usdBox,
      amount: d('10'),
      date: '2026-02-02',
    );
    await sv.custody.returnCash(
      employeeId: worker,
      cashboxId: usdBox,
      amount: d('10'),
      date: '2026-02-03',
    );
    await expectLater(sv.custody.cancel(issued, 'x'), refused);
  });

  test('a later debt that eats a credit books the exchange difference', () async {
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-01',
        cashboxId: sypBox,
        contactId: cust,
        amount: d('1000'),
        rate: fx('0.01'),
        prepayment: true,
      ),
    );
    await sv.treasury.openContact(cust, {
      'SYP': (rate: fx('0.02'), receivable: d('1000'), payable: 0),
    }, '2026-02-02');
    expect(await bal('1200'), 0);
    expect(await bal('5500'), d('10'));
    await sound();
  });
}
