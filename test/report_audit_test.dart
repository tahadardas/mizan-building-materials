// Every report over one small day of business: none fails, none is blank when
// there is something to show, and the figures match ones worked out by hand.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/widgets/common.dart';
import 'package:mizan/features/reports/report_defs.dart';

import 'core_test.dart' hide main;

late int cash, other;

Future<void> seed() async {
  final day = today();
  Future<int> buy(int product, int unit, String qty, String price) =>
      sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'purchase',
          date: day,
          currency: 'USD',
          rate: r1,
          contactId: supp,
          items: [
            ItemInput(
              productId: product,
              unitId: unit,
              qty: d(qty),
              unitPrice: d(price),
            ),
          ],
        ),
      );
  await buy(sand, m3, '50', '8'); // 400 owed to the supplier
  await buy(cement, bag, '40', '5'); // 200 more
  // a second customer with the same name must not be merged with the first
  other = await db.ins(
    "INSERT INTO contacts(code,name,is_customer) SELECT 'C-2',name,1 FROM contacts WHERE id=?",
    [cust],
  );
  cash = await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: day,
      currency: 'USD',
      rate: r1,
      paid: d('30'),
      cashboxId: usdBox,
      items: [
        ItemInput(productId: sand, unitId: m3, qty: d('2'), unitPrice: d('15')),
      ],
    ),
  );
  Future<void> credit(int who, List<ItemInput> items) => sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: day,
      currency: 'USD',
      rate: r1,
      contactId: who,
      items: items,
    ),
  );
  await credit(cust, [
    ItemInput(productId: sand, unitId: m3, qty: d('7'), unitPrice: d('15')),
    ItemInput(productId: cement, unitId: bag, qty: d('10'), unitPrice: d('9')),
  ]); // 105 + 90
  await credit(other, [
    ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('15')),
  ]);
  final line = await id('SELECT id FROM invoice_items WHERE invoice_id=$cash');
  await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale_return',
      date: day,
      currency: 'USD',
      rate: r1,
      originalInvoiceId: cash,
      paid: d('15'),
      cashboxId: usdBox,
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('1'),
          unitPrice: d('15'),
          originalItemId: line,
        ),
      ],
    ),
  );
  for (final (type, amount) in [('receipt', '50'), ('payment', '100')]) {
    await sv.treasury.create(
      VoucherInput(
        type: type,
        date: day,
        cashboxId: usdBox,
        amount: d(amount),
        contactId: type == 'receipt' ? cust : supp,
      ),
    );
  }
  await sv.treasury.create(
    VoucherInput(
      type: 'capital',
      date: day,
      cashboxId: sypBox,
      amount: d('900000'),
      rate: r1 ~/ 10000,
    ),
  );
  final worker = await db.ins(
    "INSERT INTO employees(code,name,pay_system,wage,currency_code) VALUES('W9','سالم','daily',?,'USD')",
    [d('10')],
  );
  await sv.treasury.create(
    VoucherInput(
      type: 'advance',
      date: day,
      cashboxId: usdBox,
      amount: d('5'),
      employeeId: worker,
    ),
  );
  await sv.payroll.setAttendance(worker, day, 'full');
  final truck = await id("SELECT id FROM equipment WHERE name LIKE '%تريلا%'");
  final loader = await id(
    "SELECT id FROM equipment WHERE name LIKE '%تركس%' LIMIT 1",
  );
  await sv.equipment.addTrip(
    equipmentId: truck,
    date: day,
    kind: 'inbound',
    productId: sand,
    quarry: 'مقلع النهر',
    driver: 'أبو أحمد',
    trips: 3,
    currency: 'USD',
  );
  await sv.equipment.addExpense(
    equipmentId: truck,
    date: day,
    kind: 'fuel',
    liters: d('20'),
    amount: d('12'),
    currency: 'USD',
    rate: r1,
    payment: 'cash',
    cashboxId: usdBox,
  );
  await sv.equipment.addRental(
    equipmentId: loader,
    date: day,
    contactId: cust,
    hours: d('3'),
    hourRate: d('20'),
    currency: 'USD',
    rate: r1,
  );
}

Future<RData> run(String report, {String q = ''}) =>
    [...reportDefs, ...reportDefs2]
        .firstWhere((r) => r.id == report)
        .build(
          sv,
          RParams(from: '${today().substring(0, 4)}-01-01', to: today(), q: q),
        );

String text(RData data) => [
  ...data.lead,
  ...data.rows,
  ...data.subtotals,
  if (data.totals != null) data.totals!,
].map((r) => r.join('|')).join('\n');

void main() {
  setUp(() async {
    await setup();
    await seed();
  });

  test('every report runs and lines up with its headings', () async {
    // these have nothing to show on this day, for a reason of their own
    const nothing = {
      'stock_counts',
      'negative_stock',
      'driver_trips',
      'trips_tractor', 'tax_return',
    };
    final all = [...reportDefs, ...reportDefs2];
    for (final def in all) {
      final data = await run(def.id);
      for (final row in [...data.lead, ...data.rows, ...data.subtotals]) {
        expect(row.length, data.headers.length, reason: def.id);
      }
      if (data.totals != null) {
        expect(data.totals!.length, data.headers.length, reason: def.id);
      }
      if (!nothing.contains(def.id)) {
        expect(data.rows, isNotEmpty, reason: '${def.id} ${def.title}');
      }
    }
    expect(all.length, greaterThan(30));
  });

  test(
    'sales by customer keeps namesakes apart and never adds units',
    () async {
      final data = await run('sales_customer');
      final mine = data.rows.where((r) => r.first != 'نقدي').toList();
      expect(mine.length, 2, reason: text(data));
      final both = mine.firstWhere((r) => r.join('|').contains('195.00'));
      // 7 m3 and 10 bags are not 17 of anything
      expect(both, isNot(contains('17')), reason: text(data));
    },
  );

  test('sales by product say their unit', () async {
    final data = await run('sales_product');
    final unit = data.headers.indexOf('الوحدة');
    expect(unit, greaterThan(0));
    final sandRow = data.rows.firstWhere((r) => r[unit] == 'متر مكعب');
    expect(sandRow, contains('9')); // 2 + 7 + 1 sold, 1 returned
  });

  test('an advance not yet deducted shows under wages', () async {
    expect(text(await run('wages')), contains('سالم'));
  });

  test('a return is not counted as an invoice', () async {
    final data = await run('sales_monthly');
    expect(data.rows.single[2], '3', reason: text(data));
    expect(data.rows.single[3], '225.00', reason: text(data));
  });

  test('trips say their currency and unit', () async {
    final data = await run('trips_trailer');
    expect(data.headers, containsAll(['الوحدة', 'العملة']));
  });
}
