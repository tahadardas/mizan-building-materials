// A worker may be paid more than he has earned, unless the center forbids it.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/policies.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show bal, sound;

void main() {
  late int worker;
  setUp(() async {
    await setup();
    // the limits on boxes and debts are a separate rule
    await sv.accounting.setSetting(Policy.strictLimits, '1');
    await db.upd(
      "INSERT INTO employees(code,name,currency_code) VALUES('W1','سائق','USD')",
      const [],
    );
    worker = await id("SELECT id FROM employees WHERE code='W1'");
  });
  tearDown(() => db.close());

  VoucherInput wage(String amount, [String date = '2026-02-03']) => VoucherInput(
    type: 'wage',
    date: date,
    cashboxId: usdBox,
    amount: d(amount),
    rate: r1,
    employeeId: worker,
  );

  /// The driver earns [amount] by one trip on a purchase of [date].
  Future<void> earn(String amount, String date) async {
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: date,
        currency: 'USD',
        rate: r1,
        contactId: supp,
        freightMode: 'own',
        freightAmount: d('1'),
        driverId: worker,
        driverTrips: 1,
        driverRate: d(amount),
        items: [
          ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('5')),
        ],
      ),
    );
  }

  test('more than the wage is paid by default, and can be edited', () async {
    await earn('30', '2026-02-01');
    final v = await sv.treasury.create(wage('10'));

    await sv.treasury.replace(v, wage('60'), reason: 'تصحيح');

    expect(await bal('5200'), d('60'));
    expect(await bal('2200'), 0);
    await sound();
  });

  test('wages dated later are not counted twice', () async {
    await earn('30', '2026-02-01');
    await earn('30', '2026-02-10');

    await sv.treasury.create(wage('60', '2026-02-05'));

    expect(await bal('5200'), d('60'));
    expect(await bal('2200'), 0);
    await sound();
  });

  test('the policy refuses it', () async {
    await sv.accounting.setSetting(Policy.wageCap, '1');
    await earn('30', '2026-02-01');

    await expectLater(
      sv.treasury.create(wage('60')),
      throwsA(
        isA<AppException>().having((e) => e.message, 'm', contains('السياسات')),
      ),
    );
    await sv.treasury.create(wage('30'));
    expect(await bal('2200'), 0);
  });
}
