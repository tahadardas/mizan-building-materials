// The owner's load: 25 m3 bought at 80,000 SYP, 52 L of diesel at 15,500, the
// driver 150,000, sold at 150,000 a metre with 2,000,000 collected.
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';

import 'core_test.dart' hide main;

final rate = Fx.parse('0.0001', Fx.rScale);

Future<void> loadScenario() async {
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
}
