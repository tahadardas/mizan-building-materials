// The books of one spring, used to reconcile every report. Figures are chosen
// so that each total can be worked out by hand (base currency: USD).
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';

import 'core_test.dart' hide main;
import 'load_scenario.dart';

late int sold, worker, loader, tractor;

InvoiceInput _doc(
  String type,
  String date,
  int product,
  int unit,
  String qty,
  String price, {
  int? contact,
  int? original,
  int? originalItem,
  int? estimate,
}) => InvoiceInput(
  docType: type,
  date: date,
  currency: 'USD',
  contactId: contact,
  originalInvoiceId: original,
  cashboxId: usdBox,
  items: [
    ItemInput(
      productId: product,
      unitId: unit,
      qty: d(qty),
      unitPrice: d(price),
      originalItemId: originalItem,
      estUnitCost: estimate,
    ),
  ],
);

Future<int> _item(int invoice) =>
    id('SELECT id FROM invoice_items WHERE invoice_id=? LIMIT 1', [invoice]);

Future<void> springBooks() async {
  await loadScenario();
  // sand: buy 10 at 20, sell 4 at 30, one comes back, one goes back
  final bought = await sv.trading.saveAndPost(
    _doc('purchase', '2026-03-01', sand, m3, '10', '20', contact: supp),
  );
  sold = await sv.trading.saveAndPost(
    _doc('sale', '2026-03-02', sand, m3, '4', '30', contact: cust),
  );
  await sv.trading.saveAndPost(
    _doc(
      'sale_return',
      '2026-03-03',
      sand,
      m3,
      '1',
      '30',
      contact: cust,
      original: sold,
      originalItem: await _item(sold),
    ),
  );
  await sv.trading.saveAndPost(
    _doc(
      'purchase_return',
      '2026-03-04',
      sand,
      m3,
      '1',
      '20',
      contact: supp,
      original: bought,
      originalItem: await _item(bought),
    ),
  );
  await sv.treasury.create(
    VoucherInput(
      type: 'receipt',
      date: '2026-03-05',
      cashboxId: usdBox,
      amount: d('50'),
      contactId: cust,
      debtCurrency: 'USD',
      debtAmount: d('50'),
    ),
  );
  await sv.treasury.create(
    VoucherInput(
      type: 'payment',
      date: '2026-03-06',
      cashboxId: usdBox,
      amount: d('100'),
      contactId: supp,
      debtCurrency: 'USD',
      debtAmount: d('100'),
    ),
  );
  // a worker at 10 a day: an advance of 15, six days, 30 of the 45 paid
  worker = await db.ins(
    "INSERT INTO employees(code,name,pay_system,wage,currency_code) VALUES('W1','عامل','daily',?,'USD')",
    [d('10')],
  );
  await sv.treasury.create(
    VoucherInput(
      type: 'advance',
      date: '2026-03-02',
      cashboxId: usdBox,
      amount: d('15'),
      employeeId: worker,
    ),
  );
  for (final day in ['01', '02', '03', '04', '05', '07']) {
    await sv.payroll.setAttendance(worker, '2026-03-$day', 'full');
  }
  await sv.payroll.post(
    worker,
    '2026-03-01',
    '2026-03-07',
    advanceDeduct: d('15'),
    rate: r1,
  );
  await sv.treasury.create(
    VoucherInput(
      type: 'wage',
      date: '2026-03-08',
      cashboxId: usdBox,
      amount: d('30'),
      employeeId: worker,
    ),
  );
  // the loader: 5 hours at 20, 40 paid; fuel for it, 30
  loader = await db.ins(
    "INSERT INTO equipment(code,name) VALUES('B1','تركس')",
  );
  tractor = await db.ins(
    "INSERT INTO equipment(code,name) VALUES('T2','جرار')",
  );
  await sv.equipment.addRental(
    equipmentId: loader,
    date: '2026-03-12',
    contactId: cust,
    site: 'ورشة',
    hours: d('5'),
    hourRate: d('20'),
    currency: 'USD',
    rate: r1,
    paid: d('40'),
    cashboxId: usdBox,
  );
  await sv.equipment.addExpense(
    equipmentId: loader,
    date: '2026-03-13',
    kind: 'fuel',
    liters: d('10'),
    amount: d('30'),
    currency: 'USD',
    rate: r1,
    payment: 'cash',
    cashboxId: usdBox,
  );
  await sv.equipment.addTrip(
    equipmentId: tractor,
    date: '2026-03-14',
    kind: 'outbound',
    trips: 2,
    qtyActual: d('8'),
    tripCost: d('5'),
    currency: 'USD',
  );
  await sv.equipment.addTrip(
    equipmentId: tractor,
    date: '2026-03-15',
    kind: 'inbound',
    quarry: 'المقلع',
    trips: 1,
    qtyActual: d('25'),
    tripCost: d('10'),
    currency: 'USD',
  );
  // counted one sand short; then cement sold that was never bought
  await sv.inventory.postCount('2026-03-16', {
    sand: (actual: d('5'), reason: 'تلف أو هدر'),
  });
  await sv.accounting.setSetting('allow_negative_stock', '1');
  await sv.trading.saveAndPost(
    _doc(
      'sale',
      '2026-03-17',
      cement,
      bag,
      '2',
      '6',
      contact: cust,
      estimate: d('4'),
    ),
  );
}
