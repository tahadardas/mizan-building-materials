// Phase 01: accounting correctness. Every expected figure is worked out by hand.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/product_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/features/sales/invoice_doc.dart';

import 'core_test.dart' hide main;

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

Future<Map<String, Object?>> row(String sql, [List<Object?> a = const []]) async =>
    (await db.q1(sql, a))!;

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
        (await row('SELECT balance_before b FROM invoices WHERE id=?', [id]))['b']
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
      syInvoice('sale', '2025-12-05', '2', '2000000', contact: cust, product: sand),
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
      send: [
        ...cardUnits,
        PUnit(ton, d('20'), true, true, confirmed: true),
      ],
    );
    await sv.products.savePrices([
      (product: cement, unit: ton, cur: 'SYP', kind: 'wholesale', was: null, price: d('60000')),
      (product: cement, unit: ton, cur: 'SYP', kind: 'retail', was: null, price: d('65000')),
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
        u.unitId == ton
            ? PUnit(ton, d(v), true, true, confirmed: true)
            : u,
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
      send: [for (final u in fresh) if (u.unitId != ton) u],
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
    await sound();
  });

  test('TEST-05 a corrected purchase price reaches the cost of what was sold', () async {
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
    final was = [d('60'), d('40'), d('60'), -d('1000000'), d('600000'), d('6')];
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
    await sound();
  });
}
