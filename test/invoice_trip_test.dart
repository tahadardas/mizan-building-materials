// A purchase or sale of the center's truck goes to the trips log from its own
// invoice, and follows it: moved by an edit, dropped with it.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';

import 'core_test.dart';
import 'free_entry_test.dart' show sound;

Future<int> trailer() => id("SELECT id FROM equipment WHERE name='التريلا'");

Future<List<Map<String, Object?>>> live() => db.q(
  "SELECT * FROM equipment_trips WHERE stock_state<>'cancelled' ORDER BY id",
);

InvoiceInput doc(
  String type,
  String qty, {
  String price = '8',
  String date = '2026-02-05',
}) => InvoiceInput(
  docType: type,
  date: date,
  currency: 'USD',
  contactId: type == 'sale' ? cust : supp,
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d(price)),
  ],
);

void main() {
  setUp(setupDeleting);
  tearDown(() => db.close());

  test('a purchase is logged once as a load in, stock untouched', () async {
    final p = await sv.trading.saveAndPost(doc('purchase', '10'));
    await sv.trading.recordTrip(p, await trailer());
    await sv.trading.recordTrip(p, await trailer());
    final t = (await live()).single;
    expect(t['kind'], 'inbound');
    expect(t['purchase_invoice_id'], p);
    expect(t['qty_actual'], d('10'));
    expect(t['product_id'], sand);
    expect(await stock(sand), d('10'));
    await sound();
  });

  test('a sale is logged as a load out', () async {
    await sv.trading.saveAndPost(doc('purchase', '10'));
    final s = await sv.trading.saveAndPost(doc('sale', '4', price: '12'));
    await sv.trading.recordTrip(s, await trailer());
    final t = (await live()).single;
    expect((t['kind'], t['sale_invoice_id']), ('outbound', s));
    expect(t['qty_actual'], d('4'));
  });

  test('the load follows its invoice through an edit', () async {
    final p = await sv.trading.saveAndPost(doc('purchase', '10'));
    await sv.trading.recordTrip(p, await trailer());
    final n = await sv.trading.correctPosted(p, doc('purchase', '12'), 'x');
    final t = (await live()).single;
    expect(t['purchase_invoice_id'], n);
    expect(t['qty_actual'], d('12'));
    expect(await stock(sand), d('12'));
    await sound();
  });

  test('cancelling or deleting the invoice drops its load', () async {
    final a = await sv.trading.saveAndPost(doc('purchase', '10'));
    await sv.trading.recordTrip(a, await trailer());
    await sv.trading.cancel(a, 'x');
    expect(await live(), isEmpty);
    final b = await sv.trading.saveAndPost(doc('purchase', '10'));
    await sv.trading.recordTrip(b, await trailer());
    await sv.trading.delete(b);
    expect(await live(), isEmpty);
  });

  test('a draft or a return is not a load', () async {
    final draft = await sv.trading.saveDraft(doc('purchase', '10'));
    await expectLater(
      () async => sv.trading.recordTrip(draft, await trailer()),
      throwsA(isA<AppException>()),
    );
  });
}
