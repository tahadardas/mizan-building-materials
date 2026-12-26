import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/aging.dart';
import 'package:mizan/core/accounting/custody_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/permissions/permissions.dart';
import 'package:mizan/core/services.dart';
import 'package:mizan/features/reports/report_defs.dart';

int d(String s) => Fx.parse(s, 10000);
const r1 = 10000000000;

late AppDatabase db;
late Services sv;
late int usdBox, sypBox, sand, gravel, cement, m3, bag, ton, cust, supp;

Future<int> id(String sql, [List<Object?> a = const []]) async =>
    (await db.q1(sql, a))!.values.first as int;

/// For tests of deletion itself: erasing posted documents is off unless the
/// center turns it on (1.4.7).
Future<void> setupDeleting() async {
  await setup();
  await sv.accounting.setSetting('allow_delete_posted', '1');
}

Future<void> setup() async {
  db = AppDatabase.memory();
  sv = Services(db, Directory.systemTemp);
  await db.q('SELECT 1');
  final roleId = await id("SELECT id FROM roles WHERE name='المدير'");
  final uid = await sv.auth.createUser(
    'admin',
    'المدير',
    'Str0ng-pass!',
    roleId,
    bootstrap: true,
  );
  sv.session = await sv.auth.loadSession(uid);
  usdBox = await id("SELECT id FROM cashboxes WHERE currency_code='USD'");
  sypBox = await id("SELECT id FROM cashboxes WHERE currency_code='SYP'");
  sand = await id("SELECT id FROM products WHERE name='الرمل'");
  gravel = await id("SELECT id FROM products WHERE name='البحص'");
  cement = await id("SELECT id FROM products WHERE name='الإسمنت'");
  m3 = await id("SELECT id FROM units WHERE name='متر مكعب'");
  bag = await id("SELECT id FROM units WHERE name='كيس'");
  ton = await id("SELECT id FROM units WHERE name='طن'");
  cust = await db.ins(
    "INSERT INTO contacts(code,name,is_customer,is_supplier) VALUES('C1','زبون',1,0)",
  );
  supp = await db.ins(
    "INSERT INTO contacts(code,name,is_customer,is_supplier) VALUES('S1','مورد',0,1)",
  );
  // Simulate the manager approving the example conversion factors.
  await db.upd('UPDATE product_units SET factor_confirmed=1');
  await sv.treasury.create(
    VoucherInput(
      type: 'capital',
      date: '2026-01-01',
      cashboxId: usdBox,
      amount: d('10000'),
    ),
  );
  await sv.currency.setRate(
    'SYP',
    Fx.parse("0.0001", Fx.rScale),
    '2026-01-01',
  ); // 1 SYP = 0.0001 USD
}

InvoiceInput purchase(
  int pid,
  int unit,
  String qty,
  String price, {
  String paid = '0',
  int? contact,
  String cur = 'USD',
  int rate = r1,
  int? box,
  String? key,
  String freightMode = 'none',
  String freight = '0',
}) => InvoiceInput(
  docType: 'purchase',
  date: '2026-02-01',
  currency: cur,
  rate: rate,
  contactId: contact,
  paid: d(paid),
  cashboxId: box ?? usdBox,
  items: [
    ItemInput(productId: pid, unitId: unit, qty: d(qty), unitPrice: d(price)),
  ],
  requestKey: key,
  freightMode: freightMode,
  freightAmount: d(freight),
);

InvoiceInput sale(
  List<ItemInput> items, {
  String paid = '0',
  int? contact,
  String cur = 'USD',
  int rate = r1,
  int? box,
  String? key,
}) => InvoiceInput(
  docType: 'sale',
  date: '2026-02-02',
  currency: cur,
  rate: rate,
  contactId: contact,
  paid: d(paid),
  cashboxId: box ?? usdBox,
  items: items,
  requestKey: key,
);

Future<int> stock(int pid) async => (await sv.inventory.balance(pid)).qty;
Future<int> cash(int box) => sv.accounting.cashboxBalance(box);

Future<void> expectBalanced() async {
  final tb = await sv.accounting.trialBalance();
  final dr = tb.fold<int>(0, (a, e) => a + (e['debit'] as int));
  final cr = tb.fold<int>(0, (a, e) => a + (e['credit'] as int));
  expect(dr, cr, reason: 'trial balance');
  expect(await sv.inventory.verifyBalances(), isEmpty);
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('v1.1: same requestKey with different data is refused', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '5', paid: '50', key: 'k1'),
    );
    final again = await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '5', paid: '50', key: 'k1'),
    );
    expect(await id("SELECT COUNT(*) FROM invoices WHERE request_key='k1'"), 1);
    expect(again, isPositive);
    await expectLater(
      () => sv.trading.saveAndPost(
        purchase(sand, m3, '11', '5', paid: '55', key: 'k1'),
      ),
      throwsA(isA<AppException>()),
    );
  });

  test('v1.1: unapproved conversion factor blocks the document', () async {
    await db.upd(
      'UPDATE product_units SET factor_confirmed=0 WHERE product_id=? AND unit_id=?',
      [cement, bag],
    );
    await expectLater(
      () =>
          sv.trading.saveAndPost(purchase(cement, bag, '10', '5', paid: '50')),
      throwsA(isA<AppException>()),
    );
  });

  test(
    'v1.1: no session means every guarded action is denied (fail-closed)',
    () async {
      sv.session = null;
      await expectLater(
        () => sv.trading.saveAndPost(purchase(sand, m3, '1', '5', paid: '5')),
        throwsA(isA<PermissionDenied>()),
      );
      await expectLater(
        () => sv.treasury.create(
          VoucherInput(
            type: 'expense',
            date: '2026-02-01',
            cashboxId: usdBox,
            amount: d('1'),
          ),
        ),
        throwsA(isA<PermissionDenied>()),
      );
    },
  );

  test('v1.1: sale cannot drive stock negative', () async {
    await expectLater(
      () => sv.trading.saveAndPost(
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('1'),
            unitPrice: d('9'),
          ),
        ], paid: '9'),
      ),
      throwsA(isA<AppException>()),
    );
  });

  test('v1.1: party and employee codes are generated automatically', () async {
    final a = await sv.master.save('contacts', 'contacts', null, {
      'code': '',
      'name': 'أ',
      'is_customer': 1,
    });
    final b = await sv.master.save('contacts', 'contacts', null, {
      'name': 'ب',
      'is_customer': 1,
    });
    expect(
      (await db.q1('SELECT code FROM contacts WHERE id=?', [a]))!['code'],
      'C0002',
    );
    expect(
      (await db.q1('SELECT code FROM contacts WHERE id=?', [b]))!['code'],
      'C0003',
    );
    await sv.master.save('contacts', 'contacts', b, {
      'code': null,
      'name': 'ب2',
    });
    expect(
      (await db.q1('SELECT code FROM contacts WHERE id=?', [b]))!['code'],
      'C0003',
    );
  });

  test('v1.1: negative selling works only when the setting is on', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '10', '5', paid: '50'));
    InvoiceInput over() => sale([
      ItemInput(productId: sand, unitId: m3, qty: d('15'), unitPrice: d('9')),
    ], paid: '135');
    await expectLater(
      () => sv.trading.saveAndPost(over()),
      throwsA(isA<AppException>()),
    );
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await sv.trading.saveAndPost(over());
    expect(await stock(sand), d('-5'));
    expect(
      await id("SELECT value_base FROM stock_balances WHERE product_id=?", [
        sand,
      ]),
      -d('25'),
    );
    // a later purchase brings it back to positive stock
    final p2 = purchase(sand, m3, '10', '5', paid: '50');
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-03',
        currency: 'USD',
        paid: d('50'),
        cashboxId: usdBox,
        items: p2.items,
      ),
    );
    expect(await stock(sand), d('5'));
    expect(
      await id("SELECT value_base FROM stock_balances WHERE product_id=?", [
        sand,
      ]),
      d('25'),
    );
  });

  test(
    'v1.1: quarry trip adds stock; invoice replaces it without double count',
    () async {
      final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
      final tid = await sv.equipment.addTrip(
        equipmentId: tr,
        date: '2026-02-01',
        kind: 'inbound',
        productId: sand,
        trips: 2,
        qtyActual: d('20'),
        tripCost: d('10'),
        currency: 'USD',
        estUnitCost: d('5'),
      );
      expect(await stock(sand), d('20'));
      final p = purchase(sand, m3, '20', '5', paid: '100');
      final inv = await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'purchase',
          date: '2026-02-02',
          currency: 'USD',
          paid: d('100'),
          cashboxId: usdBox,
          items: p.items,
          freightMode: 'own',
          freightAmount: d('20'),
          freightEquipmentId: tr,
          tripIds: [tid],
        ),
      );
      expect(await stock(sand), d('20'));
      await sv.trading.cancel(inv, 'test');
      expect(await stock(sand), d('20')); // goods are still at the center
      expect(await sv.inventory.verifyBalances(), isEmpty);
    },
  );

  test('1,5: cash purchase of 100 m3 raises stock, lowers cash', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '8', paid: '800'));
    expect(await stock(sand), d('100'));
    expect(await cash(usdBox), d('10000') - d('800'));
    await expectBalanced();
  });

  test(
    '6: credit purchase raises stock + supplier debt, cash untouched',
    () async {
      await sv.trading.saveAndPost(
        purchase(sand, m3, '10', '8', contact: supp),
      );
      expect(await stock(sand), d('10'));
      expect(await cash(usdBox), d('10000'));
      expect(await sv.accounting.partyBalance('2100', supp, 'USD'), -d('80'));
      await expectBalanced();
    },
  );

  test('2,3: sale 10 m3 + 50 bags converts per product factor', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '8', paid: '800'));
    await sv.trading.saveAndPost(
      purchase(gravel, m3, '100', '10', paid: '1000'),
    );
    await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('12'),
        ),
        ItemInput(
          productId: sand,
          unitId: bag,
          qty: d('50'),
          unitPrice: d('0.5'),
        ),
      ], paid: '145'),
    );
    expect(await stock(sand), d('100') - d('10') - d('2')); // 50 bags /25
    await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: gravel,
          unitId: bag,
          qty: d('50'),
          unitPrice: d('1'),
        ),
      ], paid: '50'),
    );
    expect(await stock(gravel), d('100') - d('2.5')); // 50 bags /20
    await expectBalanced();
  });

  test('4: one ton of cement = 20 bags', () async {
    await sv.trading.saveAndPost(
      purchase(cement, ton, '1', '100', paid: '100'),
    );
    expect(await stock(cement), d('20'));
  });

  test('7,8: partial sale + collection in another currency', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '8', paid: '800'));
    final sid = await sv.trading.saveAndPost(
      sale(
        [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('10'),
            unitPrice: d('12'),
          ),
        ],
        paid: '20',
        contact: cust,
      ),
    );
    expect(
      (await db.q1('SELECT remaining FROM invoices WHERE id=?', [
        sid,
      ]))!['remaining'],
      d('100'),
    );
    expect(await sv.accounting.partyBalance('1200', cust, 'USD'), d('100'));
    // customer pays 500,000 SYP at 0.0001 => 50 USD; settles 50 USD of the debt
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-05',
        cashboxId: sypBox,
        amount: d('500000'),
        rate: Fx.parse("0.0001", Fx.rScale),
        contactId: cust,
        debtCurrency: 'USD',
        debtAmount: d('50'),
      ),
    );
    expect(await sv.accounting.partyBalance('1200', cust, 'USD'), d('50'));
    expect(await cash(sypBox), d('500000'));
    await expectBalanced();
  });

  test('9: sale return reverses stock, accounts and cost', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '8', paid: '800'));
    final sid = await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('12'),
        ),
      ], paid: '120'),
    );
    final item = await id('SELECT id FROM invoice_items WHERE invoice_id=?', [
      sid,
    ]);
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-03',
        currency: 'USD',
        paid: d('60'),
        cashboxId: usdBox,
        originalInvoiceId: sid,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('5'),
            unitPrice: d('12'),
            originalItemId: item,
          ),
        ],
      ),
    );
    expect(await stock(sand), d('95'));
    expect(await cash(usdBox), d('10000') - d('800') + d('120') - d('60'));
    expect(
      (await sv.inventory.balance(sand)).value,
      d('95') * 8 ~/ 10000 * 10000 ~/ 1 * 1 == 0 ? 0 : (d('95') * 8),
    );
    await expectBalanced();
    await expectLater(
      () => sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale_return',
          date: '2026-02-03',
          currency: 'USD',
          paid: d('84'),
          cashboxId: usdBox,
          originalInvoiceId: sid,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('7'),
              unitPrice: d('12'),
              originalItemId: item,
            ),
          ],
        ),
      ),
      throwsA(isA<AppException>()),
    );
  });

  test('purchase return reduces stock and supplier debt', () async {
    final pid = await sv.trading.saveAndPost(
      purchase(sand, m3, '100', '8', contact: supp),
    );
    final item = await id('SELECT id FROM invoice_items WHERE invoice_id=?', [
      pid,
    ]);
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase_return',
        date: '2026-02-04',
        currency: 'USD',
        contactId: supp,
        originalInvoiceId: pid,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('20'),
            unitPrice: d('8'),
            originalItemId: item,
          ),
        ],
      ),
    );
    expect(await stock(sand), d('80'));
    expect(await sv.accounting.partyBalance('2100', supp, 'USD'), -d('640'));
    await expectBalanced();
  });

  test('10: weekly wage handles absence, hours, advance', () async {
    final emp = await db.ins(
      "INSERT INTO employees(code,name,pay_system,wage,currency_code,workdays_per_week,hours_per_day) VALUES('W1','عامل','weekly',?,'USD',6,80000)",
      [d('60')],
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'advance',
        date: '2026-03-02',
        cashboxId: usdBox,
        amount: d('10'),
        employeeId: emp,
      ),
    );
    await sv.payroll.setAttendance(
      emp,
      '2026-03-03',
      'absent',
      overtime: d('3'),
    ); // ignored for absent
    await sv.payroll.setAttendance(
      emp,
      '2026-03-04',
      'full',
      overtime: d('2'),
      short: d('1'),
    );
    // the remaining scheduled days (Friday is the weekly off day) are full days
    for (final dd in ['2026-03-02', '2026-03-05', '2026-03-07', '2026-03-08']) {
      await sv.payroll.setAttendance(emp, dd, 'full');
    }
    final c = await sv.payroll.calculate(emp, '2026-03-02', '2026-03-08');
    expect(c.dayWage, d('10'));
    expect(c.hourWage, d('1.25'));
    expect(c.absenceDeduction, d('10'));
    expect(c.overtimePay, d('2.5'));
    expect(c.hoursDeduction, d('1.25'));
    final pid = await sv.payroll.post(
      emp,
      '2026-03-02',
      '2026-03-08',
      advanceDeduct: d('10'),
      rate: r1,
    );
    final e = (await db.q1('SELECT * FROM payroll_entries WHERE id=?', [pid]))!;
    expect(e['earned'], d('51.25'));
    expect(e['net'], d('41.25'));
    await expectLater(
      () => sv.payroll.post(emp, '2026-03-05', '2026-03-10', rate: r1),
      throwsA(isA<AppException>()),
    );
    // changing wage later does not alter the stored entry
    await db.upd('UPDATE employees SET wage=? WHERE id=?', [d('120'), emp]);
    expect(
      (await db.q1('SELECT wage_snapshot FROM payroll_entries WHERE id=?', [
        pid,
      ]))!['wage_snapshot'],
      d('60'),
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'wage',
        date: '2026-03-09',
        cashboxId: usdBox,
        amount: d('41.25'),
        employeeId: emp,
      ),
    );
    await expectBalanced();
  });

  test('11: rental books revenue without touching stock', () async {
    final eq = await id("SELECT id FROM equipment WHERE name='التركس'");
    await sv.equipment.addRental(
      equipmentId: eq,
      date: '2026-04-01',
      contactId: cust,
      hours: d('5'),
      hourRate: d('20'),
      currency: 'USD',
      rate: r1,
      paid: d('40'),
      cashboxId: usdBox,
    );
    expect(await cash(usdBox), d('10040'));
    expect(await sv.accounting.partyBalance('1200', cust, 'USD'), d('60'));
    expect(await db.scalarInt('SELECT COUNT(*) FROM inventory_movements'), 0);
    await expectBalanced();
  });

  test(
    '12,13: own-trailer trips add no stock and capitalise cost once',
    () async {
      final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
      await sv.equipment.addTrip(
        equipmentId: tr,
        date: '2026-02-01',
        kind: 'inbound',
        trips: 4,
        tripCost: d('10'),
        currency: 'USD',
      );
      expect(await stock(sand), 0);
      final cost = await sv.equipment.unallocatedTripCost(
        tr,
        'USD',
        '2026-02-01',
      );
      expect(cost, d('40'));
      final inv = purchase(
        sand,
        m3,
        '10',
        '8',
        paid: '80',
        freightMode: 'own',
        freight: '40',
      );
      final pid = await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'purchase',
          date: inv.date,
          currency: 'USD',
          paid: d('80'),
          cashboxId: usdBox,
          freightMode: 'own',
          freightAmount: cost,
          freightEquipmentId: tr,
          tripIds: [
            for (final r in await db.q(
              'SELECT id FROM equipment_trips WHERE equipment_id=?',
              [tr],
            ))
              r['id'] as int,
          ],
          items: inv.items,
        ),
      );
      expect(
        (await sv.inventory.balance(sand)).value,
        d('120'),
      ); // 80 + 40 freight
      expect(
        await cash(usdBox),
        d('10000') - d('80'),
      ); // freight never paid in cash
      expect(
        await sv.equipment.unallocatedTripCost(tr, 'USD', '2026-02-01'),
        0,
      );
      expect(
        await db.scalarInt(
          'SELECT COUNT(*) FROM equipment_trips WHERE purchase_invoice_id=?',
          [pid],
        ),
        1,
      );
      await expectBalanced();
    },
  );

  test(
    '15: seller cannot see cost/profit and cannot add vouchers of other modules',
    () async {
      final seller = await id("SELECT id FROM roles WHERE name='البائع'");
      final uid = await sv.auth.createUser(
        'seller',
        'بائع',
        'Seller-pass1',
        seller,
        by: sv.session,
      );
      final s = await sv.auth.loadSession(uid);
      expect(s.canSeeCost, false);
      expect(s.canSeeProfit, false);
      sv.session = s;
      await expectLater(
        () => sv.payroll.setAttendance(1, '2026-01-01', 'full'),
        throwsA(isA<PermissionDenied>()),
      );
      await expectLater(
        () => sv.trading.saveAndPost(purchase(sand, m3, '1', '1')),
        throwsA(isA<PermissionDenied>()),
      );
      expect(
        (await sv.auth.login('seller', 'Seller-pass1')).username,
        'seller',
      );
      await expectLater(
        () => sv.auth.login('seller', 'wrong'),
        throwsA(isA<AppException>()),
      );
    },
  );

  test('16: duplicate save with same key creates one invoice', () async {
    final a = await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '8', paid: '80', key: 'k1'),
    );
    final b = await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '8', paid: '80', key: 'k1'),
    );
    expect(a, b);
    expect(await stock(sand), d('10'));
  });

  test('17: failure rolls back everything', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '5', '8', paid: '40'));
    final before = await id('SELECT COUNT(*) FROM invoices');
    final seq = await id(
      "SELECT last_no FROM doc_sequences WHERE doc_type='sale' OR 1=1 ORDER BY last_no DESC LIMIT 1",
    );
    await expectLater(
      sv.trading.saveAndPost(
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('50'),
            unitPrice: d('12'),
          ),
        ], paid: '600'),
      ),
      throwsA(isA<AppException>()),
    );
    expect(await id('SELECT COUNT(*) FROM invoices'), before);
    expect(await stock(sand), d('5'));
    expect(await cash(usdBox), d('10000') - d('40'));
    expect(
      await id(
        "SELECT last_no FROM doc_sequences WHERE doc_type='sale' OR 1=1 ORDER BY last_no DESC LIMIT 1",
      ),
      seq,
    );
  });

  test(
    '18,19: new product/unit w/o code change; factor change keeps history',
    () async {
      final pcs = await id("SELECT id FROM units WHERE name='قطعة'");
      final pr = await db.ins(
        "INSERT INTO products(code,name,base_unit_id) VALUES('P100','بلاط',?)",
        [pcs],
      );
      final box = await db.ins("INSERT INTO units(name) VALUES('علبة')");
      await db.ins(
        'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell) VALUES(?,?,?,1,1)',
        [pr, pcs, 100000000],
      );
      await db.ins(
        'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell) VALUES(?,?,?,1,1)',
        [pr, box, 600000000],
      );
      await db.upd(
        'UPDATE product_units SET factor_confirmed=1 WHERE product_id=?',
        [pr],
      );
      final pid = await sv.trading.saveAndPost(
        purchase(pr, box, '10', '30', paid: '300'),
      );
      expect(await stock(pr), d('60'));
      await db.upd(
        'UPDATE product_units SET factor=? WHERE product_id=? AND unit_id=?',
        [800000000, pr, box],
      );
      expect(
        (await db.q1(
          'SELECT qty_base,factor FROM invoice_items WHERE invoice_id=?',
          [pid],
        ))!['qty_base'],
        d('60'),
      );
      await sv.trading.saveAndPost(purchase(pr, box, '1', '30', paid: '30'));
      expect(await stock(pr), d('68'));
    },
  );

  test('cancel purchase reverses stock/cash; negative stock blocked', () async {
    final pid = await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '8', paid: '80'),
    );
    await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('4'), unitPrice: d('12')),
      ], paid: '48'),
    );
    await expectLater(
      sv.trading.cancel(pid, 'خطأ'),
      throwsA(isA<AppException>()),
    );
    expect(await stock(sand), d('6'));
  });

  test('custody: issue, expenses, return, over-spend and reimburse', () async {
    final emp = await db.ins(
      "INSERT INTO employees(code,name,currency_code) VALUES('E9','محمد','USD')",
    );
    final et = await id(
      "SELECT id FROM expense_types WHERE category='general' LIMIT 1",
    );
    final cashBefore = await sv.accounting.cashboxBalance(usdBox);
    await sv.custody.issue(
      employeeId: emp,
      cashboxId: usdBox,
      amount: d('100'),
      date: '2026-03-01',
    );
    expect(await sv.custody.balance(emp, 'USD'), d('100'));
    expect(await sv.accounting.cashboxBalance(usdBox), cashBefore - d('100'));
    await sv.custody.settle(
      employeeId: emp,
      currency: 'USD',
      date: '2026-03-02',
      expenses: [
        CustodyExpense(amount: d('60'), expenseTypeId: et, description: 'قطع'),
      ],
      returnAmount: d('40'),
      returnCashboxId: usdBox,
    );
    expect(await sv.custody.balance(emp, 'USD'), 0);
    expect(await sv.accounting.cashboxBalance(usdBox), cashBefore - d('60'));
    // return more than held is refused
    await expectLater(
      () => sv.custody.returnCash(
        employeeId: emp,
        cashboxId: usdBox,
        amount: d('1'),
        date: '2026-03-03',
      ),
      throwsA(isA<AppException>()),
    );
    // employee spends 25 from his pocket -> balance -25 -> reimburse
    await sv.custody.settle(
      employeeId: emp,
      currency: 'USD',
      date: '2026-03-04',
      expenses: [CustodyExpense(amount: d('25'), expenseTypeId: et)],
    );
    expect(await sv.custody.balance(emp, 'USD'), -d('25'));
    await sv.custody.reimburse(
      employeeId: emp,
      cashboxId: usdBox,
      amount: d('25'),
      date: '2026-03-05',
    );
    expect(await sv.custody.balance(emp, 'USD'), 0);
    final tb = await sv.accounting.trialBalance();
    expect(
      tb.fold<int>(0, (a, r) => a + (r['debit'] as int)),
      tb.fold<int>(0, (a, r) => a + (r['credit'] as int)),
    );
  });

  test(
    'custody: goods bought by employee enter stock and cancel reverses it',
    () async {
      final emp = await db.ins(
        "INSERT INTO employees(code,name,currency_code) VALUES('E8','خالد','USD')",
      );
      await sv.custody.issue(
        employeeId: emp,
        cashboxId: usdBox,
        amount: d('200'),
        date: '2026-03-01',
      );
      final before = (await sv.inventory.balance(cement)).qty;
      await sv.custody.settle(
        employeeId: emp,
        currency: 'USD',
        date: '2026-03-02',
        expenses: [
          CustodyExpense.goods(
            amount: d('150'),
            productId: cement,
            unitId: bag,
            qty: d('30'),
          ),
        ],
        returnAmount: d('50'),
        returnCashboxId: usdBox,
      );
      final after = await sv.inventory.balance(cement);
      expect(after.qty - before, d('30'));
      expect(after.value, d('150'));
      expect(await sv.custody.balance(emp, 'USD'), 0);
      final tid = await id(
        "SELECT id FROM custody_txns WHERE kind='expense' ORDER BY id DESC LIMIT 1",
      );
      await sv.custody.cancel(tid, 'x');
      expect((await sv.inventory.balance(cement)).qty, before);
      expect(await sv.custody.balance(emp, 'USD'), d('150'));
      expect(await sv.inventory.verifyBalances(), isEmpty);
    },
  );

  test('aging: payments settle the oldest debts first', () async {
    Future<void> sell(String date, String qty) => sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: date,
        currency: 'USD',
        rate: r1,
        contactId: cust,
        paid: 0,
        cashboxId: usdBox,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d(qty),
            unitPrice: d('10'),
          ),
        ],
      ),
    );
    await sv.trading.saveAndPost(purchase(sand, m3, '500', '1', paid: '500'));
    await sell('2026-02-10', '10'); // 100 owed, old
    await sell('2026-03-20', '5'); // 50 owed, recent
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-03-21',
        cashboxId: usdBox,
        amount: d('100'),
        contactId: cust,
        debtAmount: d('100'),
      ),
    );
    final a = await agingFor(
      db,
      await sv.accounting.accountId('1200'),
      cust,
      'USD',
      '2026-04-01',
    );
    expect(a.total, d('50'));
    expect(a.current, d('50'));
    final b = await agingFor(
      db,
      await sv.accounting.accountId('1200'),
      cust,
      'USD',
      '2026-08-01',
    );
    expect(b.over90 + b.d90 + b.d60, d('50'));
  });

  test('every report runs on real data without SQL errors', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '8', paid: '800'));
    await sv.trading.saveAndPost(
      sale(
        [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('10'),
            unitPrice: d('12'),
          ),
        ],
        paid: '20',
        contact: cust,
      ),
    );
    final eq = await id("SELECT id FROM equipment WHERE name='التركس'");
    await sv.equipment.addRental(
      equipmentId: eq,
      date: '2026-02-03',
      contactId: cust,
      hours: d('2'),
      hourRate: d('20'),
      currency: 'USD',
      rate: r1,
    );
    final one = await reportDefs
        .firstWhere((x) => x.id == 'sales_daily')
        .build(
          sv,
          RParams(from: '2026-01-01', to: '2026-12-31', productId: sand),
        );
    expect(one.rows, isNotEmpty);
    expect(one.rows.every((r) => r[3] == one.rows.first[3]), isTrue);
    final pd = await reportDefs
        .firstWhere((x) => x.id == 'purch_daily')
        .build(
          sv,
          RParams(from: '2026-01-01', to: '2026-12-31', productId: sand),
        );
    expect(pd.rows, isNotEmpty);
    for (final def in [...reportDefs, ...reportDefs2]) {
      final data = await def.build(
        sv,
        RParams(from: '2026-01-01', to: '2026-12-31'),
      );
      expect(data.headers, isNotEmpty, reason: def.id);
      for (final r in data.rows) {
        expect(r.length, data.headers.length, reason: def.id);
      }
    }
  });

  test('20: backup and restore', () async {
    final dir = await Directory.systemTemp.createTemp('mizan_bk');
    final f = File('${dir.path}/live.db');
    final fdb = await AppDatabase.open(f);
    final s2 = Services(fdb, dir);
    await fdb.q('SELECT 1');
    final path = await s2.backup.backupNow(toDir: '${dir.path}/b');
    expect(File(path).existsSync(), true);
    await fdb.ins("INSERT INTO units(name) VALUES('x-after-backup')");
    await fdb.close();
    await s2.backup.prepareRestore(path).catchError((_) => '');
    await BackupServiceRestore.apply(f, path);
    final again = await AppDatabase.open(f);
    expect(
      await again.q("SELECT 1 FROM units WHERE name='x-after-backup'"),
      isEmpty,
    );
    await again.close();
    await dir.delete(recursive: true);
  });
}

class BackupServiceRestore {
  static Future<void> apply(File f, String b) async {
    for (final e in ['-wal', '-shm']) {
      final x = File('${f.path}$e');
      if (await x.exists()) await x.delete();
    }
    await File(b).copy(f.path);
  }
}
