// Correcting a purchase that had covered a negative-stock sale.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;

InvoiceInput bill({bool second = false}) => InvoiceInput(
  docType: 'purchase',
  date: '2026-02-03',
  currency: 'USD',
  rate: r1,
  contactId: supp,
  paid: 0,
  cashboxId: usdBox,
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d('50'), unitPrice: d('8')),
    if (second)
      ItemInput(productId: gravel, unitId: m3, qty: d('5'), unitPrice: d('6')),
  ],
);

Future<int> stockValue() => id(
  "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1100'",
);

Future<int> qty(int product) async => id(
  'SELECT COALESCE(SUM(qty),0) FROM stock_balances WHERE product_id=?',
  [product],
);

Future<int> open() => id(
  'SELECT COALESCE(SUM(remaining_negative_qty),0) FROM negative_stock_layers',
);

void main() {
  late int bought;
  setUp(() async {
    await setup();
    await sv.accounting.setSetting('allow_negative_stock', '1');
    // 10 m3 sold before any stock arrived, then bought at 8
    await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
          estUnitCost: d('7'),
        ),
      ], contact: cust),
    );
    bought = await sv.trading.saveAndPost(bill());
    expect(await open(), 0, reason: 'the purchase covered the sale');
  });
  tearDown(() => db.close());

  test('a material can be added by correcting it', () async {
    await sv.trading.correctPosted(bought, bill(second: true), 'مادة ناقصة');

    expect(await open(), 0);
    expect(await qty(sand), 400000); // 40 m3
    expect(await qty(gravel), 50000);
    // ledger and stock agree: 40 x 8 + 5 x 6
    expect(await stockValue(), d('350'));
    expect(
      await id('SELECT COALESCE(SUM(value_base),0) FROM stock_balances'),
      d('350'),
    );
    final bad = [
      for (final c in await sv.integrity.run())
        if (!c.ok) '${c.title}: ${c.details}',
    ];
    expect(bad, isEmpty);
  });

  test('not after some of the covered sale came back', () async {
    final sold = await id("SELECT id FROM invoices WHERE doc_type='sale'");
    final line = await id('SELECT id FROM invoice_items WHERE invoice_id=?', [
      sold,
    ]);
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-04',
        currency: 'USD',
        rate: r1,
        contactId: cust,
        originalInvoiceId: sold,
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
    await expectLater(
      sv.trading.correctPosted(bought, bill(second: true), 'مادة ناقصة'),
      throwsA(isA<AppException>()),
    );
    expect(await stockValue(), d('328')); // nothing was half undone
  });

  test('a correction that covers less reopens the rest', () async {
    final smaller = bill()
      ..items.replaceRange(0, 1, [
        ItemInput(productId: sand, unitId: m3, qty: d('4'), unitPrice: d('8')),
      ]);
    await sv.trading.correctPosted(bought, smaller, 'الكمية 4');
    expect(await open(), 60000); // 6 m3 still uncovered
    expect(await qty(sand), -60000);
    final bad = [
      for (final c in await sv.integrity.run())
        if (!c.ok) '${c.title}: ${c.details}',
    ];
    expect(bad, isEmpty);
  });
}
