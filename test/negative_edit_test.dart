// A purchase whose material was sold below zero around it is still edited: the
// documents after it are costed again as if it had been typed right.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell, sound;

InvoiceInput load(String date, String qty, String price) => InvoiceInput(
  docType: 'purchase',
  date: date,
  currency: 'USD',
  rate: r1,
  contactId: supp,
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d(price)),
  ],
);

Future<int> save(InvoiceInput i) => sv.trading.saveAndPost(i);

Future<void> edit(int id, InvoiceInput i) =>
    sv.trading.correctPosted(id, i, 'تعديل');

/// Cost of goods sold, stock value and quantity: what an edit must get right.
Future<(int, int, int)> books() async => (
  await id(
    "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='5100'",
  ),
  await id(
    "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1100'",
  ),
  await stock(sand),
);

Future<void> start() async {
  await setup();
  await sv.accounting.setSetting('allow_negative_stock', '1');
}

/// The books of [history] typed directly, in a database of its own.
Future<(int, int, int)> typed(List<InvoiceInput Function()> history) async {
  await start();
  for (final doc in history) {
    await save(doc());
  }
  await sound();
  final b = await books();
  await db.close();
  return b;
}

void main() {
  tearDown(() => db.close());

  // [wrong] is typed at position [at] of the history, then edited into [right]
  Future<void> same(
    List<InvoiceInput Function()> before,
    InvoiceInput Function() wrong,
    InvoiceInput Function() right,
    List<InvoiceInput Function()> after,
  ) async {
    final want = await typed([...before, right, ...after]);
    await start();
    for (final doc in before) {
      await save(doc());
    }
    final bad = await save(wrong());
    for (final doc in after) {
      await save(doc());
    }

    await edit(bad, right());

    await sound();
    expect(await books(), want);
  }

  test('the price of a purchase followed by a sale below zero', () async {
    await same(
      [],
      () => load('2026-02-02', '10', '8'),
      () => load('2026-02-02', '10', '6'),
      [() => sell('14', '2026-02-05')],
    );
  });

  test('a purchase that covered an earlier sale below zero', () async {
    await same(
      [() => load('2026-02-01', '2', '8'), () => sell('6', '2026-02-01')],
      () => load('2026-02-02', '10', '8'),
      () => load('2026-02-02', '10', '6'),
      [() => sell('3', '2026-02-05')],
    );
  });

  test('a later purchase had covered the sale below zero', () async {
    await same(
      [],
      () => load('2026-02-02', '10', '8'),
      () => load('2026-02-02', '12', '7'),
      [
        () => sell('15', '2026-02-05'),
        () => load('2026-02-06', '20', '9'),
        () => sell('5', '2026-02-07'),
      ],
    );
  });

  test('a smaller quantity leaves a later sale below zero', () async {
    await same(
      [],
      () => load('2026-02-02', '30', '8'),
      () => load('2026-02-02', '10', '8'),
      [() => sell('15', '2026-02-05'), () => load('2026-02-06', '10', '9')],
    );
  });

  test('a purchase moved to an earlier day, ahead of a short sale', () async {
    await same(
      [],
      () => load('2026-02-09', '10', '8'),
      () => load('2026-02-03', '10', '8'),
      [() => sell('14', '2026-02-12'), () => load('2026-02-14', '9', '11')],
    );
  });

  test('a return blocks the edit until it is cancelled', () async {
    await start();
    final first = await save(load('2026-02-02', '10', '8'));
    final sold = await save(sell('14', '2026-02-05'));
    final line = await id('SELECT id FROM invoice_items WHERE invoice_id=$sold');
    final back = await save(
      InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-06',
        currency: 'USD',
        rate: r1,
        contactId: cust,
        originalInvoiceId: sold,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('2'),
            unitPrice: d('12'),
            originalItemId: line,
          ),
        ],
      ),
    );
    final count = await id('SELECT COUNT(*) FROM invoices');

    // a return was priced on the old cost, so the edit asks for it to go first
    await expectLater(
      edit(first, load('2026-02-02', '10', '6')),
      throwsA(isA<AppException>()),
    );
    await sound();
    expect(await stock(sand), d('-2'));
    expect(await id('SELECT COUNT(*) FROM invoices'), count);

    await sv.trading.cancel(back, 'سيعاد');
    await edit(first, load('2026-02-02', '10', '6'));
    final again = await id(
      "SELECT id FROM invoices WHERE doc_type='purchase' AND status='posted'",
    );
    await edit(again, load('2026-02-02', '20', '7'));

    await sound();
    expect(await stock(sand), d('6'));
    expect(
      await id(
        "SELECT COALESCE(SUM(debit_orig-credit_orig),0) FROM journal_lines WHERE contact_id=$cust",
      ),
      d('168'),
    );
    // 14 sold, all at 7
    final (cogs, value, _) = await books();
    expect(cogs, d('98'));
    expect(value, d('42'));
  });

  test('a count after the sale is taken again at the corrected cost', () async {
    await start();
    final first = await save(load('2026-02-02', '10', '8'));
    await save(sell('14', '2026-02-05'));
    await save(load('2026-02-06', '10', '9'));
    await sv.inventory.postCount('2026-02-07', {
      sand: (actual: d('5'), reason: 'تلف أو هدر'),
    });

    await edit(first, load('2026-02-02', '10', '6'));

    await sound();
    expect(await stock(sand), d('5'));
    // 6 left of the second load at 9, one lost, five on the shelf
    expect((await books()).$2, d('45'));
  });
}
