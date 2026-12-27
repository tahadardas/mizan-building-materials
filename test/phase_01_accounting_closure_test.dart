// Phase 01: accounting correctness. Every expected figure is worked out by hand.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/partner_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:mizan/core/accounting/product_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/widgets/common.dart' show fmtMoney;
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/sales/invoice_doc.dart';

import 'core_test.dart' hide main;
import 'load_scenario.dart';
import 'phase_01_fixture.dart';

final syp = Fx.parse('0.0001', Fx.rScale);

InvoiceInput syInvoice(
  String type,
  String date,
  String qty,
  String price, {
  int? contact,
  String paid = '0',
  int? product,
}) => InvoiceInput(
  docType: type,
  date: date,
  currency: 'SYP',
  rate: syp,
  contactId: contact,
  cashboxId: sypBox,
  paid: d(paid),
  items: [
    ItemInput(
      productId: product ?? gravel,
      unitId: m3,
      qty: d(qty),
      unitPrice: d(price),
    ),
  ],
);

VoucherInput receipt(String date, String amount) => VoucherInput(
  type: 'receipt',
  date: date,
  cashboxId: sypBox,
  amount: d(amount),
  rate: syp,
  contactId: cust,
  debtCurrency: 'SYP',
  debtAmount: d(amount),
);

Future<Map<String, Object?>> row(
  String sql, [
  List<Object?> a = const [],
]) async => (await db.q1(sql, a))!;

Future<int> owed(int contact, [String account = '1200']) =>
    sv.accounting.partyBalance(account, contact, 'SYP');

Future<void> sound() async {
  await expectBalanced();
  expect(await db.q('PRAGMA foreign_key_check'), isEmpty);
  expect((await db.q('PRAGMA integrity_check')).single.values.single, 'ok');
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('TEST-01 a corrected date takes the balance of its new day', () async {
    await sv.treasury.openContact(cust, {
      'SYP': (rate: syp, receivable: d('1000000'), payable: 0),
    }, '2025-12-01');
    await sv.trading.saveAndPost(
      syInvoice('purchase', '2025-12-02', '10', '50000', contact: supp),
    );
    final first = await sv.trading.saveAndPost(
      syInvoice('sale', '2025-12-10', '2', '100000', contact: cust),
    );
    await sv.treasury.create(receipt('2025-12-15', '400000'));
    Future<int> before(int id) async =>
        (await row('SELECT balance_before b FROM invoices WHERE id=?', [
              id,
            ]))['b']
            as int;
    expect(await before(first), d('1000000'));
    // the same day and party: the balance it was issued with stays
    final again = await sv.trading.correctPosted(
      first,
      syInvoice('sale', '2025-12-10', '2', '100000', contact: cust),
      'تصحيح خطأ إدخال',
    );
    expect(await before(again), d('1000000'));
    final moved = await sv.trading.correctPosted(
      again,
      syInvoice('sale', '2025-12-20', '2', '100000', contact: cust),
      'تصحيح التاريخ',
    );
    expect(await before(moved), d('600000'));
    expect(await owed(cust), d('800000'));
    final fields = (await invoiceDoc(sv, moved)).fields;
    expect(fields['customer.balance_before'], contains('600,000'));
    expect(fields['customer.balance_after'], contains('800,000'));
    // one live entry per document, none counted twice
    expect(
      await db.q(
        'SELECT source_type,source_id,kind FROM journal_entries GROUP BY 1,2,3 HAVING COUNT(*)>1',
      ),
      isEmpty,
    );
    // back to the 12th: before the receipt again
    final back = await sv.trading.correctPosted(
      moved,
      syInvoice('sale', '2025-12-12', '2', '100000', contact: cust),
      'تصحيح التاريخ',
    );
    expect(await before(back), d('1000000'));
    await sound();
  });

  /// Debit less credit on an account, in the base currency.
  Future<int> book(String code) => db.scalarInt(
    'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
    [code],
  );

  test('TEST-02 a corrected opening balance keeps what was there', () async {
    Future<List<int>> history(String source) async => [
      await db.scalarInt(
        'SELECT COUNT(*) FROM journal_entries WHERE source_type=?',
        [source],
      ),
      await db.scalarInt(
        'SELECT COUNT(*) FROM journal_entries WHERE source_type=?',
        ['${source}_v'],
      ),
    ];
    // cash: 1,000,000 then 1,250,000
    await sv.treasury.setCashOpening(sypBox, d('1000000'), syp, '2025-12-01');
    await expectLater(
      sv.treasury.setCashOpening(sypBox, d('1250000'), syp, '2025-12-01'),
      throwsA(anything),
      reason: 'no reason given',
    );
    await sv.treasury.setCashOpening(
      sypBox,
      d('1250000'),
      syp,
      '2025-12-01',
      reason: 'تصحيح خطأ إدخال',
    );
    expect(await cash(sypBox), d('1250000'));
    expect(await history('opening_cash'), [1, 2]);

    // a party
    await sv.treasury.openContact(cust, {
      'SYP': (rate: syp, receivable: d('1000000'), payable: 0),
    }, '2025-12-01');
    await sv.treasury.removeOpening('opening_contact', cust, reason: 'خطأ');
    expect(await owed(cust), 0);
    await sv.treasury.openContact(cust, {
      'SYP': (rate: syp, receivable: d('1250000'), payable: 0),
    }, '2025-12-01');
    expect(await owed(cust), d('1250000'));
    expect(await history('opening_contact'), [1, 2]);

    // stock: 10 m3 worth 1,000, then 12 m3 worth 1,200
    await sv.inventory.postOpening(sand, d('10'), d('1000'), '2025-12-01');
    await expectLater(
      sv.inventory.deleteOpening(sand, reason: '  '),
      throwsA(anything),
    );
    await sv.inventory.deleteOpening(sand, reason: 'كمية خاطئة');
    await sv.inventory.postOpening(sand, d('12'), d('1200'), '2025-12-01');
    expect(await stock(sand), d('12'));
    expect(await book('1100'), d('1200'));
    expect(await history('opening_stock'), [1, 2]);
    // 3900 carries only what stands: 125.00 cash + 125.00 party + 1,200 stock
    expect(await book('3900'), -d('1450'));

    // once a sale was costed on it, it stays
    await sv.trading.saveAndPost(
      syInvoice(
        'sale',
        '2025-12-05',
        '2',
        '2000000',
        contact: cust,
        product: sand,
      ),
    );
    await expectLater(
      sv.inventory.deleteOpening(sand, reason: 'خطأ'),
      throwsA(anything),
    );
    expect(await book('1100'), d('1000'));
    await sound();
  });

  test('TEST-03 an older card loses neither a unit nor a price', () async {
    Future<Map<String, Object?>> product() =>
        row('SELECT * FROM products WHERE id=?', [cement]);
    Future<List<PUnit>> units() async => [
      for (final u in await db.q(
        'SELECT * FROM product_units WHERE product_id=? AND active=1 ORDER BY id',
        [cement],
      ))
        PUnit(
          u['unit_id'] as int,
          u['factor'] as int,
          u['can_buy'] == 1,
          u['can_sell'] == 1,
          confirmed: u['factor_confirmed'] == 1,
        ),
    ];
    Future<void> save(
      Map<String, Object?> was,
      List<PUnit> wasUnits, {
      String? name,
      int? minStock,
      List<PUnit>? send,
    }) => sv.products.save(
      id: cement,
      code: was['code'] as String,
      name: name ?? was['name'] as String,
      categoryId: was['category_id'] as int?,
      baseUnitId: was['base_unit_id'] as int,
      minStock: minStock ?? was['min_stock'] as int,
      barcode: was['barcode'] as String?,
      notes: was['notes'] as String?,
      active: was['active'] == 1,
      units: send ?? wasUnits,
      prices: const [],
      was: was,
      wasUnits: wasUnits,
    );
    // the card is opened holding the bag only
    await db.upd('DELETE FROM product_units WHERE product_id=? AND unit_id=?', [
      cement,
      ton,
    ]);
    final card = await product();
    final cardUnits = await units();
    expect([for (final u in cardUnits) u.unitId], [bag]);
    // another window adds the ton, approves it and prices it
    await save(
      card,
      cardUnits,
      send: [...cardUnits, PUnit(ton, d('20'), true, true, confirmed: true)],
    );
    await sv.products.savePrices([
      (
        product: cement,
        unit: ton,
        cur: 'SYP',
        kind: 'wholesale',
        was: null,
        price: d('60000'),
      ),
      (
        product: cement,
        unit: ton,
        cur: 'SYP',
        kind: 'retail',
        was: null,
        price: d('65000'),
      ),
    ]);
    // the old card changes only the name
    await save(card, cardUnits, name: 'إسمنت أسود');
    final now = await units();
    expect({for (final u in now) u.unitId}, {bag, ton});
    final b = now.firstWhere((u) => u.unitId == ton);
    expect((b.factor, b.confirmed), (d('20'), true));
    expect(
      await db.scalarInt(
        'SELECT COUNT(*) FROM product_prices WHERE product_id=? AND unit_id=?',
        [cement, ton],
      ),
      2,
    );
    // independent edits of two windows both stay
    await save(card, cardUnits, minStock: d('3'));
    expect((await product())['name'], 'إسمنت أسود');
    expect((await product())['min_stock'], d('3'));
    // the same field, or the same unit, changed twice is refused whole
    await expectLater(
      save(card, cardUnits, name: 'اسم آخر'),
      throwsA(isA<ProductConflict>()),
    );
    final held = await product();
    final heldUnits = await units();
    List<PUnit> factor(String v) => [
      for (final u in heldUnits)
        u.unitId == ton ? PUnit(ton, d(v), true, true, confirmed: true) : u,
    ];
    await save(held, heldUnits, send: factor('25'));
    await expectLater(
      save(held, heldUnits, send: factor('40'), minStock: d('9')),
      throwsA(isA<ProductConflict>()),
    );
    expect((await units()).firstWhere((u) => u.unitId == ton).factor, d('25'));
    expect((await product())['min_stock'], d('3'));
    // taking a unit out on purpose still works
    final fresh = await units();
    await save(
      await product(),
      fresh,
      send: [
        for (final u in fresh)
          if (u.unitId != ton) u,
      ],
    );
    expect([for (final u in await units()) u.unitId], [bag]);
    await sound();
  });

  test('TEST-04 editing and cancelling keep the entries and the reasons', () async {
    await sv.trading.saveAndPost(
      syInvoice('purchase', '2025-12-02', '10', '50000', contact: supp),
    );
    final sold = await sv.trading.saveAndPost(
      syInvoice('sale', '2025-12-10', '2', '100000', contact: cust),
    );
    final entries = await db.scalarInt('SELECT COUNT(*) FROM journal_entries');
    final fixed = syInvoice('sale', '2025-12-10', '2', '90000', contact: cust);
    for (final blank in ['', '   ']) {
      await expectLater(
        sv.trading.correctPosted(sold, fixed, blank),
        throwsA(anything),
      );
    }
    expect(await db.scalarInt('SELECT COUNT(*) FROM journal_entries'), entries);
    final now = await sv.trading.correctPosted(sold, fixed, 'تصحيح السعر');
    expect(await owed(cust), d('180000'));
    // the old entry, its undoing and the new one
    expect(
      await db.scalarInt('SELECT COUNT(*) FROM journal_entries'),
      entries + 2,
    );
    final log = await row(
      "SELECT old_data,new_data FROM audit_logs WHERE entity='invoice' AND act='update' ORDER BY id DESC LIMIT 1",
    );
    expect('${log['new_data']}', contains('تصحيح السعر'));
    expect('${log['old_data']}', contains('entries'));

    final paid = await sv.treasury.create(receipt('2025-12-11', '50000'));
    await expectLater(
      sv.treasury.replace(paid, receipt('2025-12-11', '60000'), reason: ' '),
      throwsA(anything),
    );
    final paid2 = await sv.treasury.replace(
      paid,
      receipt('2025-12-11', '60000'),
      reason: 'تصحيح خطأ إدخال',
    );
    expect(await owed(cust), d('120000'));
    await sv.treasury.cancel(paid2, 'خطأ');
    await sv.trading.cancel(now, 'خطأ');
    expect(await owed(cust), 0);
    // nothing posted can be erased, whatever the database says
    await db.upd(
      "INSERT OR REPLACE INTO app_settings(skey,svalue) VALUES('allow_delete_posted','1')",
    );
    final before = await db.scalarInt('SELECT COUNT(*) FROM journal_lines');
    await expectLater(sv.trading.delete(now), throwsA(anything));
    await expectLater(sv.treasury.delete(paid2), throwsA(anything));
    expect(await db.scalarInt('SELECT COUNT(*) FROM journal_lines'), before);
    // a draft has no accounting in it and can go
    final draft = await sv.trading.saveDraft(
      syInvoice('sale', '2025-12-12', '1', '100000', contact: cust),
    );
    await sv.trading.delete(draft);
    // and nothing is cancelled without saying why, whoever asks the service
    for (final cancel in <Future<void> Function()>[
      () => sv.trading.cancel(1, ' '),
      () => sv.treasury.cancel(1, ''),
      () => sv.custody.cancel(1, ''),
      () => sv.payroll.cancel(1, ''),
      () => sv.equipment.cancelRental(1, ''),
      () => sv.depreciation.cancel(1, reason: ' '),
    ]) {
      await expectLater(cancel(), throwsA(isA<AppException>()));
    }
    await sound();
  });

  test(
    'TEST-05 a corrected purchase price reaches the cost of what was sold',
    () async {
      final bought = await sv.trading.saveAndPost(
        syInvoice('purchase', '2025-12-02', '10', '100000', contact: supp),
      );
      await sv.trading.saveAndPost(
        syInvoice('sale', '2025-12-10', '4', '150000', contact: cust),
      );
      // base currency at 1 SYP = 0.0001 USD
      Future<List<int>> books() async => [
        await book('1100'),
        await book('5100'),
        -await book('4100'),
        await owed(supp, '2100'),
        await owed(cust),
        await stock(gravel),
      ];
      final was = [
        d('60'),
        d('40'),
        d('60'),
        -d('1000000'),
        d('600000'),
        d('6'),
      ];
      expect(await books(), was);

      // fewer than were sold: refused, and nothing moved
      final count = await db.scalarInt('SELECT COUNT(*) FROM journal_lines');
      await expectLater(
        sv.trading.correctPosted(
          bought,
          syInvoice('purchase', '2025-12-02', '3', '100000', contact: supp),
          'تصحيح الكمية',
        ),
        throwsA(anything),
      );
      expect(await books(), was);
      expect(await db.scalarInt('SELECT COUNT(*) FROM journal_lines'), count);

      await sv.trading.correctPosted(
        bought,
        syInvoice('purchase', '2025-12-02', '10', '120000', contact: supp),
        'تصحيح السعر',
      );
      expect(await books(), [
        d('72'),
        d('48'),
        d('60'),
        -d('1200000'),
        d('600000'),
        d('6'),
      ]);
      expect((await sv.inventory.balance(gravel)).value, d('72'));
      // revenue 60 less cost 48: a profit of 12 (120,000 SYP)
      expect(-await book('4100') - await book('5100'), d('12'));
      final kept = await row(
        "SELECT old_data,new_data FROM audit_logs WHERE act='recost' ORDER BY id DESC LIMIT 1",
      );
      expect('${kept['old_data']}', contains('${d('40')}'));
      expect('${kept['new_data']}', contains('${d('48')}'));
      // once the month is closed, neither its price nor its date can move
      await sv.accounting.closePeriod('2025-12-31', acknowledgeOpen: true);
      final closed = await db.scalarInt('SELECT SUM(id) FROM journal_lines');
      for (final date in ['2025-12-02', '2026-01-05']) {
        await expectLater(
          sv.trading.correctPosted(
            bought,
            syInvoice('purchase', date, '10', '90000', contact: supp),
            'تصحيح السعر',
          ),
          throwsA(isA<AppException>()),
        );
      }
      expect(await db.scalarInt('SELECT SUM(id) FROM journal_lines'), closed);
      expect(await book('5100'), d('48'));
      await sound();
    },
  );

  test('TEST-10 every registered report against figures worked by hand', () async {
    await springBooks();
    await sv.accounting.setSetting('tax.2026.rate', '100');
    // USD base. Sales 375 + 120 - 30 + 12 = 477; cost 295.60 + 60 + 8 = 363.60.
    // Net = 113.40 + 95.60 haulage + 100 rental - 80.60 - 75 - 30 - 20 = 103.40.
    // Assets 11,034.40 cash + 287 owed to us + 92 stock = 11,413.40
    // = 280 suppliers + 30 wages + 11,000 capital + 103.40 profit.
    const expected = <String, List<String>>{
      'sales_daily': [
        'المجموع||||||||3,750,000|0|3,750,000|SYP',
        'المجموع||||||||102.00|0.00|102.00|USD',
      ],
      'sales_monthly': [
        '2026-02|SYP|1|3,750,000|2,000,000|1,750,000|375.00',
        '2026-03|USD|2|102.00|0.00|102.00|102.00',
        '477.00',
      ],
      'purch_daily': ['2,000,000|0|2,000,000|SYP', '180.00|0.00|180.00|USD'],
      'purch_monthly': [
        '2026-02|SYP|1|2,000,000|0|2,000,000|200.00',
        '2026-03|USD|1|180.00|0.00|180.00|180.00',
        '380.00',
      ],
      'sales_product': [
        'البحص|SYP|متر مكعب|25|3,750,000|375.00',
        'الرمل|USD|متر مكعب|3|90.00|90.00',
        'الإسمنت|USD|كيس|2|12.00|12.00',
        'المجموع|||||477.00',
      ],
      'sales_customer': [
        '3,750,000|375.00',
        '102.00|102.00',
        'المجموع|||||477.00',
      ],
      'purch_supplier': [
        'مورد|SYP|متر مكعب|25|2,000,000|200.00',
        'مورد|USD|متر مكعب|9|180.00|180.00',
      ],
      'open_customers': [
        'SYP|1,750,000|0|1,750,000',
        '120.00|80.00|40.00',
        '60.00|0.00|60.00',
        'USD|||112.00',
      ],
      'open_suppliers': ['2,000,000|0|2,000,000', '200.00|120.00|80.00'],
      'aging_customers': [
        'المجموع|SYP|0|0|0|0|1,750,000|1,750,000',
        '0.00|112.00|112.00',
      ],
      'aging_suppliers': ['0|2,000,000|2,000,000', '0.00|80.00|80.00'],
      'weekly': [
        'صافي المبيعات|477.00',
        'تكلفة البضاعة المباعة|363.60',
        'صافي الربح (الخسارة)|103.40',
        'صندوق الدولار|9,915.00',
        'صندوق الليرة|11,194,000',
        'مجموع المشتريات|180.00',
      ],
      'stock_balances': [
        'الرمل|متر مكعب|5|',
        'البحص|متر مكعب|0|',
        'الإسمنت|كيس|-2|',
      ],
      'product_moves': [
        'المجموع|متر مكعب|11|6|5',
        'المجموع|متر مكعب|25|25|0',
        'المجموع|كيس|0|2|-2',
      ],
      'stock_counts': ['الرمل|6|5|-1|-20.00'],
      'stock_value': [
        'الإسمنت|كيس|-2|0|-8.00',
        'الرمل|متر مكعب|5|20.0000|100.00',
        'المجموع||||92.00',
      ],
      'product_profit': [
        'البحص|25|375.00|295.60|79.40',
        'الرمل|3|90.00|60.00|30.00',
        '2|12.00|8.00|4.00',
        'المجموع||477.00|363.60|113.40',
      ],
      'negative_stock': ['الإسمنت|2|2|4.00|8.00'],
      'partners': [
        'مجموع الإيرادات|672.60',
        'صافي الربح (الخسارة)|103.40',
        'مشتريات الفترة (تُحسب تكلفتها عند بيعها فقط)|380.00',
        'دفعات للموردين (تسديد دين)|100.00',
      ],
      'cash_moves': [
        'SYP|12,000,000|806,000|11,194,000',
        'USD|10,090.00|175.00|9,915.00',
      ],
      'cash_in_out': [
        'المجموع|USD||10,090.00|175.00',
        'المجموع|SYP||12,000,000|806,000',
      ],
      'customers_bal': ['زبون|SYP|1,750,000|', 'زبون|USD|112.00|'],
      'suppliers_bal': ['مورد|SYP||2,000,000', 'مورد|USD||80.00'],
      'recv_pay': ['ذمم الزبائن|USD|112.00|', 'ذمم الموردين|SYP||2,000,000'],
      'expenses': ['المجموع||||SYP|956,000|0', 'المجموع||||USD|90.00|0.00'],
      'pnl': [
        'مجمل الربح||113.40',
        'مجموع الإيرادات الأخرى||195.60',
        'مجموع المصاريف||205.60',
        'صافي الربح (الخسارة)||103.40',
      ],
      'cash_flow': [
        'المقبوضات من الزبائن|290.00',
        'المدفوعات للموردين والناقلين|-100.00',
        'أجور وسلف وعهد العمال|-45.00',
        'مصاريف تشغيلية مدفوعة|-110.60',
        'صافي النقد من الأنشطة التشغيلية|34.40',
        'رأس المال المقبوض|11,000.00',
        'النقد في آخر الفترة|11,034.40',
      ],
      'balance_sheet': [
        'مجموع الموجودات||11,413.40',
        'مجموع المطاليب||310.00',
        'مجموع المطاليب وحقوق الملكية||11,413.40',
      ],
      'journal': ['الإجمالي|12,956.80|12,956.80'],
      'ledger': [
        'مجموع الحركة|12,956.80|12,956.80',
        '|92.00 مدين',
        '|287.00 مدين',
      ],
      'trial': [
        'الإجمالي (متوازن)|0.00|0.00|12,956.80|12,956.80|11,982.60|11,982.60',
        '|0.00|0.00|515.60|423.60|92.00|0.00',
      ],
      'attendance': ['عامل|6|0|0|0|0'],
      'wages': ['المجموع||USD|60.00|15.00|45.00|15.00'],
      'trips_trailer': ['المجموع||||1|25'],
      'driver_trips': ['مجموع سائق||||||1||150,000|150,000'],
      'trips_tractor': ['المجموع||||2|8'],
      'rental_hours': ['USD|100.00|40.00'],
      'equip_expenses': ['تركس|مازوت|USD|30.00|10'],
      'equip_profit': [
        'تركس|100.00|30.00|70.00',
        'تريلا المركز|95.60|95.60|0.00',
      ],
    };
    final all = [...reportDefs, ...reportDefs2];
    for (final def in all) {
      final r = await def.build(
        sv,
        RParams(from: '2026-01-01', to: '2026-12-31'),
      );
      final lines = [
        for (final x in r.rows) x.join('|'),
        for (final x in r.subtotals) x.join('|'),
        if (r.totals != null) r.totals!.join('|'),
      ];
      final text = lines.join('\n');
      if (def.id == 'audit_center') {
        expect(
          lines.where(
            (l) => !l.startsWith('سليم') && !l.startsWith('لا ينطبق'),
          ),
          isEmpty,
          reason: def.id,
        );
        continue;
      }
      if (def.id == 'tax_return') {
        // 103.40 and 11,413.40 at 100 pounds a dollar
        expect(text, contains(fmtMoney(d('10340'), 'SYP')), reason: def.id);
        expect(text, contains(fmtMoney(d('1141340'), 'SYP')), reason: def.id);
        continue;
      }
      expect(
        expected.keys,
        contains(def.id),
        reason: 'a report nobody reconciled',
      );
      for (final want in expected[def.id]!) {
        expect(text, contains(want), reason: '${def.id}\n$text');
      }
    }
    expect(all.length, 41);
    // the same totals straight from the tables, no service in between
    final sum = await row(
      'SELECT SUM(debit_base) d, SUM(credit_base) c FROM journal_lines',
    );
    expect((sum['d'], sum['c']), (d('12956.80'), d('12956.80')));

    // money that is neither earned nor spent: a loan taken and partly repaid,
    // an asset bought, a partner drawing, one box to another
    final a = sv.accounts;
    final asset = await a.add(await a.addGroup('1', 'أصول'), 'مولدة');
    await a.setCashClass(asset, 'investing');
    final loan = await a.add(await a.addGroup('2', 'قروض'), 'قرض');
    await a.setCashClass(loan, 'financing');
    final partner = await sv.partners.save(
      const Partner(code: '', name: 'شريك', share: fullShare),
    );
    final second = await db.ins(
      "INSERT INTO cashboxes(name,currency_code) VALUES('صندوق ثان','USD')",
    );
    Future<void> voucher(
      String type,
      String amount, {
      String? account,
      int direction = 1,
      String? who,
      int? to,
    }) => sv.treasury.create(
      VoucherInput(
        type: type,
        date: '2026-04-02',
        cashboxId: usdBox,
        amount: d(amount),
        accountCode: account,
        direction: direction,
        partnerCode: who,
        toCashboxId: to,
        toAmount: to == null ? 0 : d(amount),
        description: 'حركة اختبار',
      ),
    );
    await voucher('adjustment', '1000', account: loan);
    await voucher('adjustment', '200', account: loan, direction: -1);
    await voucher('adjustment', '300', account: asset, direction: -1);
    await voucher('drawing', '100', who: partner);
    await voucher('transfer', '500', to: second);
    Future<String> text(String id) async {
      final r = await all
          .firstWhere((x) => x.id == id)
          .build(sv, RParams(from: '2026-01-01', to: '2026-12-31'));
      return [for (final x in r.rows) x.join('|')].join('\n');
    }

    final flow = await text('cash_flow');
    for (final want in [
      'صافي النقد من الأنشطة التشغيلية|34.40',
      'شراء وبيع الأصول الثابتة والآليات|-300.00',
      'رأس المال المقبوض|11,000.00',
      'مسحوبات ودفعات الشركاء|-100.00',
      'قروض والتزامات أخرى|800.00',
      'صافي الزيادة (النقص) في النقد|11,434.40',
      'النقد في آخر الفترة|11,434.40',
    ]) {
      expect(flow, contains(want), reason: flow);
    }
    expect(await text('pnl'), contains('صافي الربح (الخسارة)||103.40'));
    expect(await cash(usdBox) + await cash(second), d('10315'));
    // changing dollars into pounds and wearing an asset out move no money
    await sv.treasury.create(
      VoucherInput(
        type: 'exchange',
        date: '2026-04-03',
        cashboxId: usdBox,
        amount: d('100'),
        toCashboxId: sypBox,
        toAmount: d('1000000'),
        toRate: syp,
      ),
    );
    await sv.depreciation.setUp(
      equipmentId: await db.scalarInt('SELECT MIN(id) FROM equipment'),
      cost: d('1300'),
      salvage: d('100'),
      months: 12,
      start: '2026-04-10',
    );
    await sv.depreciation.run('2026-04-30');
    expect(await text('cash_flow'), contains('النقد في آخر الفترة|11,434.40'));
    expect(await text('pnl'), contains('صافي الربح (الخسارة)||3.40'));
    // approving a month twice gives each partner one share; taking it back
    // leaves both entries and their reversals in the journal
    Future<int> shares() => db.scalarInt(
      "SELECT COALESCE(SUM(l.credit_base-l.debit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='$partner'",
    );
    final drawn = await shares();
    await sv.partners.distribute('2026-03');
    final once = await shares();
    expect(once, isNot(drawn));
    await sv.partners.distribute('2026-03', reason: 'إعادة اعتماد');
    expect(await shares(), once);
    final entries = await db.scalarInt('SELECT COUNT(*) FROM journal_entries');
    await sv.partners.undistribute('2026-03', reason: 'اعتمد خطأ');
    expect(await shares(), drawn);
    expect(
      await db.scalarInt('SELECT COUNT(*) FROM journal_entries'),
      greaterThan(entries),
    );
    await sound();
  });

  /// Everything a failed or repeated save could leave behind.
  Future<List<int>> footprint() async => [
    for (final table in [
      'invoices',
      'invoice_items',
      'vouchers',
      'journal_entries',
      'journal_lines',
      'inventory_movements',
      'audit_logs',
    ])
      await db.scalarInt('SELECT COUNT(*) FROM $table'),
    await stock(gravel),
    await owed(cust),
    await cash(sypBox),
  ];

  test(
    'TEST-06 a failed save leaves nothing, a repeated one adds nothing',
    () async {
      await sv.trading.saveAndPost(
        syInvoice('purchase', '2025-12-02', '10', '50000', contact: supp),
      );
      final input = InvoiceInput(
        docType: 'sale',
        date: '2025-12-10',
        currency: 'SYP',
        rate: syp,
        contactId: cust,
        cashboxId: sypBox,
        paid: d('50000'),
        requestKey: 'one-click',
        items: [
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('2'),
            unitPrice: d('100000'),
          ),
        ],
      );
      final before = await footprint();
      // fail at the sales line, after the invoice, its items and stock
      await db.customStatement(
        "CREATE TEMP TRIGGER boom BEFORE INSERT ON journal_lines WHEN NEW.account_id=(SELECT id FROM accounts WHERE code='4100') BEGIN SELECT RAISE(ABORT,'boom'); END",
      );
      await expectLater(sv.trading.saveAndPost(input), throwsA(anything));
      await expectLater(
        sv.treasury.create(
          VoucherInput(
            type: 'receipt',
            date: '2025-12-10',
            cashboxId: sypBox,
            amount: d('1000'),
            rate: syp,
            contactId: cust,
            debtCurrency: 'SYP',
            debtAmount: d('1000'),
            accountCode: '4100',
          ),
        ),
        throwsA(anything),
      );
      expect(await footprint(), before);
      await db.customStatement('DROP TRIGGER boom');
      // two clicks at once, then a third
      final ids = await Future.wait([
        sv.trading.saveAndPost(input),
        sv.trading.saveAndPost(input),
      ]);
      expect(ids.toSet().length, 1);
      expect(await sv.trading.saveAndPost(input), ids.first);
      expect(
        await db.scalarInt(
          "SELECT COUNT(*) FROM invoices WHERE doc_type='sale'",
        ),
        1,
      );
      expect(await stock(gravel), d('8'));
      expect(await owed(cust), d('150000'));
      VoucherInput pay() => VoucherInput(
        type: 'receipt',
        date: '2025-12-11',
        cashboxId: sypBox,
        amount: d('10000'),
        rate: syp,
        contactId: cust,
        debtCurrency: 'SYP',
        debtAmount: d('10000'),
        requestKey: 'one-receipt',
      );
      final two = await Future.wait([
        sv.treasury.create(pay()),
        sv.treasury.create(pay()),
      ]);
      expect(two.toSet().length, 1);
      expect(await owed(cust), d('140000'));
      expect((await db.q1('PRAGMA foreign_keys'))!.values.first, 1);
      expect(
        await db.scalarInt(
          'SELECT COUNT(*) FROM journal_entries e WHERE NOT EXISTS(SELECT 1 FROM journal_lines l WHERE l.entry_id=e.id)',
        ),
        0,
      );
      await sound();
    },
  );

  test('TEST-07 three lines and two receipts are never multiplied', () async {
    for (final p in [(gravel, m3), (sand, m3), (cement, bag)]) {
      await sv.trading.saveAndPost(
        purchase(p.$1, p.$2, '10', '10', contact: supp),
      );
    }
    // 500 + 300 + 200 = 1,000, two receipts of 300
    ItemInput line(int p, int u, String price) =>
        ItemInput(productId: p, unitId: u, qty: d('1'), unitPrice: d(price));
    await sv.trading.saveAndPost(
      sale([
        line(gravel, m3, '500'),
        line(sand, m3, '300'),
        line(cement, bag, '200'),
      ], contact: cust),
    );
    for (var i = 0; i < 2; i++) {
      await sv.treasury.create(
        VoucherInput(
          type: 'receipt',
          date: '2026-02-03',
          cashboxId: usdBox,
          amount: d('300'),
          contactId: cust,
          debtCurrency: 'USD',
          debtAmount: d('300'),
        ),
      );
    }
    Future<String> text(String id) async {
      final def = [...reportDefs, ...reportDefs2].firstWhere((r) => r.id == id);
      final r = await def.build(
        sv,
        RParams(from: '2026-01-01', to: '2026-12-31'),
      );
      return [
        for (final x in r.rows) x.join('|'),
        if (r.totals != null) r.totals!.join('|'),
      ].join('\n');
    }

    expect(
      await text('sales_monthly'),
      contains('2026-02|USD|1|1,000.00|0.00|1,000.00|1,000.00'),
    );
    expect(
      await text('sales_customer'),
      contains('زبون|USD|وحدات مختلفة||1,000.00|1,000.00'),
    );
    expect(
      await text('open_customers'),
      contains('USD|1,000.00|600.00|400.00'),
    );
    expect(await text('customers_bal'), contains('زبون|USD|400.00|'));
    expect(
      await text('cash_in_out'),
      contains('صندوق الدولار|USD|سند|10,600.00|0.00'),
    );
    expect(
      await text('product_profit'),
      contains('المجموع||1,000.00|30.00|970.00'),
    );
    await sound();
  });

  test(
    'TEST-08 exchange: what was recorded stays, the difference is booked',
    () async {
      final rate2 = Fx.parse('0.00008', Fx.rScale); // 12,500 pounds a dollar
      await sv.trading.saveAndPost(
        syInvoice('purchase', '2025-12-02', '10', '50000', contact: supp),
      );
      // 1,000,000 pounds owed at 10,000 = 100.00
      final id = await sv.trading.saveAndPost(
        syInvoice('sale', '2025-12-10', '2', '500000', contact: cust),
      );
      final asSold = await book('4100');
      await sv.currency.setRate('SYP', rate2, '2025-12-12');
      expect(await book('4100'), asSold);
      expect(
        (await row('SELECT rate FROM invoices WHERE id=?', [id]))['rate'],
        syp,
      );
      // collected in pounds at 12,500: 80.00 in the box, 20.00 lost
      await sv.treasury.create(
        VoucherInput(
          type: 'receipt',
          date: '2025-12-15',
          cashboxId: sypBox,
          amount: d('1000000'),
          rate: rate2,
          contactId: cust,
          debtCurrency: 'SYP',
          debtAmount: d('1000000'),
        ),
      );
      expect(await owed(cust), 0);
      expect(await book('1200'), 0);
      expect(await book('5500'), d('20'));
      expect(await book('4100'), -d('100'));
      // a debt of 100 dollars paid with 1,250,000 pounds at 12,500
      await sv.trading.saveAndPost(
        sale([
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('1'),
            unitPrice: d('100'),
          ),
        ], contact: cust),
      );
      await sv.treasury.create(
        VoucherInput(
          type: 'receipt',
          date: '2026-02-03',
          cashboxId: sypBox,
          amount: d('1250000'),
          rate: rate2,
          contactId: cust,
          debtCurrency: 'USD',
          debtAmount: d('100'),
        ),
      );
      expect(await sv.accounting.partyBalance('1200', cust, 'USD'), 0);
      expect(await book('1200'), 0);
      expect(await book('5500'), d('20'), reason: 'no second difference');
      expect(await cash(sypBox), d('2250000'));
      expect(
        await book('4100'),
        -d('200'),
        reason: 'revenue booked once per sale',
      );
      await sound();
    },
  );

  test('TEST-09 trial balance, ledger, journal and the chart agree', () async {
    await springBooks();
    final a = sv.accounts;
    final group = await a.addGroup('1', 'مجموعة اختبار');
    final one = await a.add(group, 'حساب أول');
    final two = await a.add(group, 'حساب ثان');
    Future<void> move(String code, int direction) => sv.treasury.create(
      VoucherInput(
        type: 'adjustment',
        date: '2026-04-01',
        cashboxId: usdBox,
        amount: d('70'),
        direction: direction,
        accountCode: code,
        description: 'قيد اختبار',
      ),
    );
    // opposite balances under one parent: the parent nets to nothing
    await move(one, -1);
    await move(two, 1);
    Future<List<List<String>>> trial() async =>
        (await [...reportDefs, ...reportDefs2]
                .firstWhere((r) => r.id == 'trial')
                .build(sv, RParams(from: '2026-01-01', to: '2026-12-31')))
            .rows;
    Future<void> agrees(String when) async {
      final rows = await trial();
      final moved = await db.q(
        'SELECT a.code, SUM(l.debit_base) d, SUM(l.credit_base) c FROM journal_lines l JOIN accounts a ON a.id=l.account_id GROUP BY a.id',
      );
      for (final m in moved) {
        final found = rows.where((r) => r[0] == m['code']).toList();
        expect(found, hasLength(1), reason: '$when: ${m['code']}');
        expect(
          [found.single[4], found.single[5]],
          [fmtMoney(m['d'] as int, 'USD'), fmtMoney(m['c'] as int, 'USD')],
          reason: '$when: ${m['code']}',
        );
      }
    }

    await agrees('first');
    final parent = (await trial()).firstWhere((r) => r[0] == group);
    expect(parent.sublist(4), ['70.00', '70.00', '0.00', '0.00']);
    await a.move(one, null);
    await agrees('moved out');
    expect((await trial()).firstWhere((r) => r[0] == group).sublist(4), [
      '0.00',
      '70.00',
      '0.00',
      '70.00',
    ]);
    await a.setActive(two, false);
    await agrees('stopped');
    final sum = await row(
      'SELECT SUM(debit_base) d, SUM(credit_base) c FROM journal_lines',
    );
    expect(sum['d'], sum['c']);
    final both = fmtMoney(sum['d'] as int, 'USD');
    for (final id in ['journal', 'ledger', 'trial']) {
      final def = [...reportDefs, ...reportDefs2].firstWhere((r) => r.id == id);
      final r = await def.build(
        sv,
        RParams(from: '2026-01-01', to: '2026-12-31', undone: true),
      );
      expect(r.totals!.join('|'), contains('$both|$both'), reason: id);
    }
    await sound();
  });

  test('TEST-11 the load, its collection, a new price and a return', () async {
    await loadScenario();
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-03',
        cashboxId: sypBox,
        amount: d('1750000'),
        rate: syp,
        contactId: cust,
        debtCurrency: 'SYP',
        debtAmount: d('1750000'),
      ),
    );
    Future<int> profit() async => -(await db.scalarInt(
      "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.type IN ('revenue','expense')",
    ));
    final sold =
        (await row("SELECT id FROM invoices WHERE doc_type='sale'"))['id']
            as int;
    // 2,000,000 goods + 806,000 diesel + 150,000 driver = 2,956,000 a load,
    // 118,240 a metre; sold 3,750,000; earned 794,000 (79.40)
    expect(await book('5100'), d('295.60'));
    expect(await profit(), d('79.40'));
    expect(await owed(cust), 0);
    expect(await stock(gravel), 0);
    final line = await row('SELECT * FROM invoice_items WHERE invoice_id=?', [
      sold,
    ]);
    await sv.products.savePrices([
      (
        product: gravel,
        unit: m3,
        cur: 'SYP',
        kind: 'wholesale',
        was: null,
        price: d('999999'),
      ),
    ]);
    expect(
      await row('SELECT * FROM invoice_items WHERE invoice_id=?', [sold]),
      line,
    );
    expect(await profit(), d('79.40'));
    // 5 metres come back, on account: 750,000 revenue and 591,200 cost
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-04',
        currency: 'SYP',
        rate: syp,
        contactId: cust,
        cashboxId: sypBox,
        originalInvoiceId: sold,
        items: [
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('5'),
            unitPrice: d('150000'),
            originalItemId: line['id'] as int,
          ),
        ],
      ),
    );
    expect(-await book('4100'), d('300'));
    expect(await book('5100'), d('236.48'));
    expect(await book('1100'), d('59.12'));
    expect(await stock(gravel), d('5'));
    expect(await owed(cust), -d('750000'));
    // diesel, pay and haulage were spent: they do not come back
    expect(await profit(), d('63.52'));
    await sound();
  });

  test('TEST-12 a V9 database upgrades without losing anything', () async {
    await springBooks();
    Future<List<Object?>> snapshot(AppDatabase from) async => [
      for (final q in [
        'SELECT COUNT(*) FROM products',
        'SELECT COUNT(*) FROM product_units',
        'SELECT COUNT(*) FROM product_prices',
        'SELECT COUNT(*) FROM invoices',
        'SELECT COUNT(*) FROM invoice_items',
        'SELECT COUNT(*) FROM vouchers',
        'SELECT COUNT(*) FROM journal_entries',
        'SELECT COUNT(*) FROM journal_lines',
        'SELECT COUNT(*) FROM exchange_rates',
        'SELECT SUM(debit_base-credit_base*3) FROM journal_lines',
        'SELECT SUM(qty_base+value_base*3) FROM inventory_movements',
        "SELECT group_concat(x) FROM (SELECT cashbox_id||':'||SUM(debit_orig-credit_orig) x FROM journal_lines WHERE cashbox_id IS NOT NULL GROUP BY cashbox_id)",
        "SELECT group_concat(x) FROM (SELECT contact_id||currency_code||SUM(debit_orig-credit_orig) x FROM journal_lines WHERE contact_id IS NOT NULL GROUP BY contact_id,currency_code)",
        'SELECT SUM(total*7+paid) FROM invoices',
      ])
        (await from.q1(q))!.values.first,
    ];
    final expected = await snapshot(db);
    final dir = await Directory.systemTemp.createTemp('mzp1');
    final now = '${dir.path}/now.db', old = File('${dir.path}/old.db');
    await db.customStatement("VACUUM INTO '${now.replaceAll("'", "''")}'");
    final raw = sqlite3.open(old.path);
    for (final s in File('test/fixtures/schema_v9.sql').readAsLinesSync()) {
      raw.execute(s);
    }
    raw.execute("ATTACH '${now.replaceAll("'", "''")}' AS cur");
    List<String> tables(String schema) => [
      for (final r in raw.select(
        "SELECT name FROM $schema.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
      ))
        r['name'] as String,
    ];
    final had = tables('main').toSet();
    // tables the program makes on opening, beside the declared schema
    for (final r in raw.select(
      "SELECT name,sql FROM cur.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
    )) {
      if (!had.contains(r['name'])) raw.execute(r['sql'] as String);
    }
    for (final table in tables('main')) {
      final cols = [
        for (final r in raw.select('PRAGMA main.table_info($table)')) r['name'],
      ].join(',');
      raw.execute(
        'INSERT OR REPLACE INTO main.$table($cols) SELECT $cols FROM cur.$table',
      );
    }
    expect([
      for (final r in raw.select('PRAGMA main.table_info(invoices)')) r['name'],
    ], isNot(contains('balance_before')));
    raw.execute('DETACH cur');
    raw.execute('PRAGMA user_version = 9');
    raw.close();
    final up = await AppDatabase.open(old);
    expect(await snapshot(up), expected);
    expect(
      (await up.q1('PRAGMA user_version'))!.values.first,
      AppDatabase.currentVersion,
    );
    // what was never recorded stays unknown
    expect(
      await up.scalarInt(
        'SELECT COUNT(*) FROM invoices WHERE balance_before IS NOT NULL',
      ),
      0,
    );
    expect(
      await up.scalarInt(
        'SELECT COUNT(*) FROM invoice_items WHERE price_source IS NOT NULL',
      ),
      0,
    );
    expect(await up.q('PRAGMA foreign_key_check'), isEmpty);
    expect((await up.q('PRAGMA integrity_check')).single.values.single, 'ok');
    await up.close();
  });
}
