// A return can be deleted whatever happened after it: the books then read as if
// it had never been typed.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell, sound;
import 'negative_edit_test.dart' show load, books;

Future<int> save(InvoiceInput i) => sv.trading.saveAndPost(i);

Future<InvoiceInput> back(int of, String date, String qty) async {
  final line = await id('SELECT id FROM invoice_items WHERE invoice_id=$of');
  final sale =
      await id("SELECT COUNT(*) FROM invoices WHERE id=$of AND doc_type='sale'") ==
      1;
  return InvoiceInput(
    docType: sale ? 'sale_return' : 'purchase_return',
    date: date,
    currency: 'USD',
    rate: r1,
    contactId: sale ? cust : supp,
    originalInvoiceId: of,
    items: [
      ItemInput(
        productId: sand,
        unitId: m3,
        qty: d(qty),
        unitPrice: d(sale ? '12' : '8'),
        originalItemId: line,
      ),
    ],
  );
}

/// Types a history with a return in it, deletes the return, and compares with
/// the same history typed without it.
Future<void> same(
  Future<int> Function() before,
  Future<InvoiceInput> Function(int of) returned,
  List<InvoiceInput Function()> after,
) async {
  Future<(int, int, int)> run(bool withReturn) async {
    await setupDeleting();
    await sv.accounting.setSetting('allow_negative_stock', '1');
    final of = await before();
    final r = withReturn ? await save(await returned(of)) : null;
    for (final doc in after) {
      await save(doc());
    }
    if (r != null) await sv.trading.delete(r);
    await sound();
    expect(
      await id(
        "SELECT COUNT(*) FROM invoices WHERE doc_type LIKE '%return' AND number>0",
      ),
      0,
    );
    return books();
  }

  final want = await run(false);
  await db.close();
  expect(await run(true), want);
}

void main() {
  tearDown(() => db.close());

  test('a sale return followed by more sales', () async {
    await same(
      () async {
        await save(load('2026-02-02', '10', '8'));
        return save(sell('6', '2026-02-03'));
      },
      (of) => back(of, '2026-02-04', '2'),
      [() => sell('3', '2026-02-05'), () => load('2026-02-06', '5', '9')],
    );
  });

  test('a sale return whose goods were sold again', () async {
    await same(
      () async {
        await save(load('2026-02-02', '10', '8'));
        return save(sell('10', '2026-02-03'));
      },
      (of) => back(of, '2026-02-04', '4'),
      [() => sell('4', '2026-02-05')],
    );
  });

  test('a return of a sale made below zero', () async {
    await same(
      () async {
        await save(load('2026-02-02', '5', '8'));
        return save(sell('9', '2026-02-03'));
      },
      (of) => back(of, '2026-02-04', '3'),
      [() => load('2026-02-05', '10', '9'), () => sell('2', '2026-02-06')],
    );
  });

  test('a purchase return followed by sales', () async {
    await same(
      () => save(load('2026-02-02', '10', '8')),
      (of) => back(of, '2026-02-03', '4'),
      [() => load('2026-02-04', '10', '10'), () => sell('5', '2026-02-05')],
    );
  });

  test('a count taken since keeps its quantities', () async {
    await setupDeleting();
    await save(load('2026-02-02', '10', '8'));
    final sold = await save(sell('6', '2026-02-03'));
    final r = await save(await back(sold, '2026-02-04', '2'));
    await save(sell('1', '2026-02-05'));
    await sv.inventory.postCount('2026-02-06', {
      sand: (actual: d('5'), reason: 'تلف أو هدر'),
    });

    await expectLater(sv.trading.delete(r), throwsA(isA<AppException>()));
    await sound();
    expect(await stock(sand), d('5'));
  });
}
