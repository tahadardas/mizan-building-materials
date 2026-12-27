// Phase 01: accounting correctness. Every expected figure is worked out by hand.
import 'package:flutter_test/flutter_test.dart';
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
}
