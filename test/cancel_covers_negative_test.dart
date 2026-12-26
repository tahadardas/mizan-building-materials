// Goods that come back because an older sale is cancelled are stock like any
// other: they must cover what was sold negative in the meantime.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;

ItemInput sandLine(String qty) =>
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('9'));

Future<int> value() =>
    id('SELECT value_base FROM stock_balances WHERE product_id=?', [sand]);
Future<int> ledger(String code) => db.scalarInt(
  'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
  [code],
);

Future<void> clean() async {
  final bad = [
    for (final c in await sv.integrity.run())
      if (!c.ok) '${c.title}: ${c.details}',
  ];
  expect(bad, isEmpty);
}

void main() {
  late int first;
  setUp(() async {
    await setup();
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await sv.trading.saveAndPost(purchase(sand, m3, '10', '5', paid: '50'));
    first = await sv.trading.saveAndPost(sale([sandLine('10')], paid: '90'));
    // two metres arrive at 8, then six are sold: four of them negative at 8
    final second = purchase(sand, m3, '2', '8', paid: '16');
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-02',
        currency: 'USD',
        paid: d('16'),
        cashboxId: usdBox,
        items: second.items,
      ),
    );
    await sv.trading.saveAndPost(sale([sandLine('6')], paid: '54'));
    expect(await stock(sand), d('-4'));
    expect(await value(), -d('32'));
  });
  tearDown(() => db.close());

  test('cancelling the older sale covers the negative quantity', () async {
    await sv.trading.cancel(first, 'خطأ', reverseDate: '2026-02-02');
    expect(await stock(sand), d('6'));
    expect(await sv.negative.openQty(sand), 0);
    // the four were really bought at 5, not the provisional 8
    expect(await value(), d('30'));
    expect(await ledger('5100'), d('36'));
    await clean();
    expect(await sv.accounting.layerMismatchAsOf('2026-02-02'), isEmpty);
  });

  test('so does correcting it to a smaller quantity', () async {
    await sv.trading.correctPosted(
      first,
      sale([sandLine('7')], paid: '63'),
      'الكمية سبعة',
    );
    expect(await stock(sand), d('-1'));
    expect(await sv.negative.openQty(sand), d('1'));
    await clean();
  });

  test('returning part of what comes back leaves the rest open', () async {
    await sv.trading.correctPosted(
      first,
      sale([sandLine('9')], paid: '81'),
      'الكمية تسعة',
    );
    expect(await stock(sand), d('-3'));
    expect(await sv.negative.openQty(sand), d('3'));
    await clean();
  });

  test('a return that closed a negative sale cannot be cancelled after '
      'stock has arrived again', () async {
    final line = await id(
      'SELECT MAX(id) FROM invoice_items WHERE product_id=?',
      [sand],
    );
    final negativeSale = await id(
      "SELECT MAX(id) FROM invoices WHERE doc_type='sale'",
    );
    final ret = await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-02',
        currency: 'USD',
        contactId: null,
        originalInvoiceId: negativeSale,
        paid: d('36'),
        cashboxId: usdBox,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('4'),
            unitPrice: d('9'),
            originalItemId: line,
          ),
        ],
      ),
    );
    expect(await sv.negative.openQty(sand), 0);
    final next = purchase(sand, m3, '20', '6', paid: '120');
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-03',
        currency: 'USD',
        paid: d('120'),
        cashboxId: usdBox,
        items: next.items,
      ),
    );
    await expectLater(
      () => sv.trading.cancel(ret, 'خطأ', reverseDate: '2026-02-03'),
      throwsA(isA<AppException>()),
    );
    expect(await stock(sand), d('20'));
    await clean();
  });
}
