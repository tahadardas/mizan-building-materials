// Delivery notes against a sale.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/sales/delivery_dialog.dart';
import 'package:mizan/features/treasury/settlement_dialog.dart';
import 'core_test.dart' hide main;
import 'fast_entry_test.dart' show field, open;
import 'ui_audit_test.dart' show settle, close;

Future<int> sold() async {
  await sv.trading.saveAndPost(purchase(sand, m3, '100', '5', contact: supp));
  return sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: '2026-02-02',
      currency: 'USD',
      contactId: cust,
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
        ),
      ],
    ),
  );
}

Future<int> take(int invoice, String qty, {String receiver = 'أبو أحمد'}) =>
    sv.delivery.create(
      invoiceId: invoice,
      date: '2026-02-03',
      receiver: receiver,
      quantities: {sand: d(qty)},
    );

void main() {
  test('part is collected, the rest is waiting; never more', () async {
    await setup();
    final id = await sold();
    final before = await stock(sand);
    final note = await take(id, '4');
    expect((await sv.delivery.lines(id)).single.left, d('6'));
    expect(await stock(sand), before); // the invoice already moved the stock
    await expectLater(take(id, '7'), throwsA(anything));
    await expectLater(take(id, '1', receiver: ' '), throwsA(anything));
    final doc = await sv.delivery.document(id, note);
    expect(doc.signatures, contains('المستلم'));
    expect((await sv.delivery.pending()).rows, hasLength(1));
    await take(id, '6');
    expect((await sv.delivery.pending()).rows, isEmpty);
    await sv.delivery.cancel(note);
    expect((await sv.delivery.lines(id)).single.left, d('4'));
    await db.close();
  });

  test('a sale nobody collected can be followed', () async {
    await setup();
    final id = await sold();
    await sv.delivery.create(
      invoiceId: id,
      date: '2026-02-03',
      quantities: {sand: 0},
    );
    expect((await sv.delivery.pending()).rows, hasLength(1));
    await db.close();
  });

  testWidgets('the form opens with what is left', (t) async {
    int? id;
    // the first press opens nothing: the sale is recorded after setup
    await open(t, (c) async => id == null ? null : showDeliveryDialog(c, id!));
    await t.runAsync(() async => id = await sold());
    await t.tap(find.text('open'));
    await settle(t);
    expect(t.widget<TextField>(field('يُسلَّم الآن')).controller!.text, '10');
    expect(t.takeException(), isNull);
    await close(t);
  });

  testWidgets('the settlement form opens and shows both debts', (t) async {
    await open(t, (c) => showSettlementDialog(c));
    expect(find.text('تسوية ذمة بلا صندوق'), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  });
}
