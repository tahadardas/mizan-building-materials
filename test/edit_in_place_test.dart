// Editing a posted document changes it under the same number, and what it
// said before stays in the journal, taken back by a reversing entry.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'core_test.dart' hide main;

Future<int> n(String sql) async => id(sql);

Future<Map<String, Object?>> doc(String table, int i) async =>
    (await db.q1('SELECT * FROM $table WHERE id=?', [i]))!;

Future<int> bal(String code) async => n(
  "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='$code'",
);

/// What was posted before the edit is still in the journal, each replaced entry
/// beside one that takes all of it back.
Future<void> kept() async {
  expect(
    await n("SELECT COUNT(*) FROM journal_entries WHERE kind='reversal'"),
    greaterThan(0),
  );
  expect(
    await db.q(
      'SELECT e.source_type,e.source_id,l.account_id,SUM(l.debit_base-l.credit_base) v '
      'FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id '
      "WHERE EXISTS(SELECT 1 FROM journal_entries r WHERE r.source_type=e.source_type AND r.source_id=e.source_id AND r.kind='reversal') "
      'GROUP BY 1,2,3 HAVING v<>0',
    ),
    isEmpty,
  );
}

Future<void> sound() async {
  final report = await sv.integrity.run();
  expect(
    report.where((x) => !x.ok).map((x) => '${x.title}: ${x.details}'),
    isEmpty,
  );
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  InvoiceInput sand10(String price) => sale(
    [ItemInput(productId: sand, unitId: m3, qty: d('2'), unitPrice: d(price))],
    paid: '0',
    contact: cust,
  );

  test('a sale keeps its number and keeps the entry it replaces', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '20', '5', paid: '100'));
    final a = await sv.trading.saveAndPost(sand10('12'));
    final before = await doc('invoices', a);
    final b = await sv.trading.correctPosted(a, sand10('13'), 'تعديل');
    final after = await doc('invoices', b);
    expect(after['number'], before['number']);
    expect(after['total'], d('26'));
    expect(
      await n(
        "SELECT COUNT(*) FROM invoices WHERE doc_type='sale' AND number>0",
      ),
      1,
    );
    await kept();
    expect(await bal('1200'), d('26'));
    expect(await stock(sand), d('18'));
    // the next one does not skip a number
    final c = await sv.trading.saveAndPost(sand10('12'));
    expect((await doc('invoices', c))['number'], (after['number'] as int) + 1);
    await sound();
  });

  // one date for everything after the first purchase: stock stays in order
  const later = '2026-02-10';

  InvoiceInput sell(String qty) => InvoiceInput(
    docType: 'sale',
    date: later,
    currency: 'USD',
    rate: r1,
    contactId: cust,
    items: [
      ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('12')),
    ],
  );

  Future<int> line(int invoice) async =>
      n('SELECT id FROM invoice_items WHERE invoice_id=$invoice');

  Future<void> giveBack(String type, int of, String qty) async {
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: '${type}_return',
        date: '2026-02-10',
        currency: 'USD',
        rate: r1,
        contactId: type == 'sale' ? cust : supp,
        cashboxId: usdBox,
        originalInvoiceId: of,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d(qty),
            unitPrice: d('12'),
            originalItemId: await line(of),
          ),
        ],
      ),
    );
  }

  /// A month of work resting on one purchase priced [price].
  Future<int> month(String price) async {
    final first = await sv.trading.saveAndPost(
      purchase(sand, m3, '20', price, paid: '0', contact: supp),
    );
    final s1 = await sv.trading.saveAndPost(sell('4'));
    final second = await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: later,
        currency: 'USD',
        rate: r1,
        contactId: supp,
        items: [
          ItemInput(productId: sand, unitId: m3, qty: d('10'), unitPrice: d('7')),
        ],
      ),
    );
    final s2 = await sv.trading.saveAndPost(sell('3'));
    await sv.trading.cancel(s2, 'x', reverseDate: '2026-02-10');
    await giveBack('sale', s1, '1');
    await giveBack('purchase', second, '2');
    await sv.trading.saveAndPost(sell('5'));
    await sv.inventory.postCount('2026-02-10', {
      sand: (actual: d('17'), reason: 'جرد'),
    });
    await sv.trading.saveAndPost(sell('6'));
    return first;
  }

  /// Everything the books say, independent of row ids.
  Future<List<Object?>> books() async => [
    await db.q(
      'SELECT a.code, SUM(l.debit_base-l.credit_base) v FROM journal_lines l JOIN accounts a ON a.id=l.account_id GROUP BY a.code HAVING v<>0 ORDER BY a.code',
    ),
    await db.q(
      'SELECT product_id,qty,value_base FROM stock_balances ORDER BY 1',
    ),
    await db.q(
      "SELECT v.doc_type,v.number,i.qty_base,i.cost_value,i.unit_cost_base FROM invoice_items i JOIN invoices v ON v.id=i.invoice_id WHERE v.doc_type<>'purchase' ORDER BY 1,2,3",
    ),
    await db.q('SELECT diff_qty,diff_value FROM stock_count_items'),
  ];

  test('fixing a purchase price gives the books as if typed right', () async {
    await month('6');
    final right = await books();
    await db.close();
    await setup();
    final first = await month('5');
    final entries = await n('SELECT COUNT(*) FROM journal_entries');
    final edited = await sv.trading.correctPosted(
      first,
      purchase(sand, m3, '20', '6', paid: '0', contact: supp),
      'تعديل',
    );
    expect(edited, first);
    expect((await doc('invoices', first))['total'], d('120'));
    expect(await books(), right);
    // the replaced entry stays, with the one that takes it back
    expect(await n('SELECT COUNT(*) FROM journal_entries'), entries + 2);
    await kept();
    await sound();
  });

  test('a quantity fix after sales, and one too small for them', () async {
    final a = await sv.trading.saveAndPost(
      purchase(sand, m3, '20', '5', paid: '0', contact: supp),
    );
    await sv.trading.saveAndPost(sell('8'));
    final before = await books();
    await expectLater(
      sv.trading.correctPosted(
        a,
        purchase(sand, m3, '5', '5', paid: '0', contact: supp),
        'تعديل',
      ),
      throwsA(predicate((e) => '$e'.contains('لا يمكن تعديل المستند'))),
    );
    expect(await books(), before);
    await sv.trading.correctPosted(
      a,
      purchase(sand, m3, '30', '5', paid: '0', contact: supp),
      'تعديل',
    );
    expect(await stock(sand), d('22'));
    await sound();
  });

  test('a material added to a purchase that was sold from', () async {
    final a = await sv.trading.saveAndPost(
      purchase(sand, m3, '20', '5', paid: '0', contact: supp),
    );
    await sv.trading.saveAndPost(sell('8'));
    await sv.trading.correctPosted(
      a,
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-01',
        currency: 'USD',
        rate: r1,
        contactId: supp,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('20'),
            unitPrice: d('5'),
          ),
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('3'),
            unitPrice: d('4'),
          ),
        ],
      ),
      'تعديل',
    );
    expect(await stock(gravel), d('3'));
    expect(await stock(sand), d('12'));
    await sound();
  });

  VoucherInput expense(String amount, String date) => VoucherInput(
    type: 'capital',
    date: date,
    cashboxId: usdBox,
    amount: d(amount),
    rate: r1,
  );

  test('a voucher keeps its number and keeps the entry it replaces', () async {
    final a = await sv.treasury.create(expense('100', '2026-02-03'));
    final before = await doc('vouchers', a);
    final cash = await bal('1010');
    final b = await sv.treasury.replace(a, expense('110', '2026-02-03'), reason: 'تصحيح');
    final after = await doc('vouchers', b);
    expect(after['number'], before['number']);
    expect(await bal('1010'), cash + d('10'));
    expect(await n('SELECT COUNT(*) FROM vouchers WHERE number<0'), 1);
    await kept();
    await sound();
  });

  test('a refused edit changes nothing', () async {
    final a = await sv.treasury.create(expense('100', '2026-02-03'));
    final before = await doc('vouchers', a);
    await expectLater(
      sv.treasury.replace(a, expense('0', '2026-02-03'), reason: 'تصحيح'),
      throwsA(anything),
    );
    expect(await doc('vouchers', a), before);
  });

  test('a rental keeps its number and keeps the entry it replaces', () async {
    final ex = await id("SELECT id FROM equipment WHERE name='التركس'");
    Future<int> rent(int hours) => sv.equipment.addRental(
      equipmentId: ex,
      date: '2026-02-09',
      contactId: cust,
      hours: d('$hours'),
      hourRate: d('20'),
      currency: 'USD',
      rate: r1,
    );
    final a = await rent(3);
    final before = await doc('equipment_rentals', a);
    final b = await sv.equipment.replaceDoc('rental', a, () => rent(4), reason: 'تصحيح');
    expect((await doc('equipment_rentals', b))['number'], before['number']);
    expect(await bal('1200'), d('80'));
    await kept();
    await sound();
  });
}
