import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/policies.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/reports/year_close.dart';
import 'core_test.dart' hide main;

Future<void> sell() async {
  await sv.trading.saveAndPost(purchase(sand, m3, '10', '5', contact: supp));
  await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: '2026-02-02',
      currency: 'USD',
      paid: d('60'),
      cashboxId: usdBox,
      items: [
        ItemInput(productId: sand, unitId: m3, qty: d('4'), unitPrice: d('15')),
      ],
    ),
  );
}

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('the year paper balances', () async {
    await sell();
    final doc = await yearDoc(sv, 2026);
    final assets = doc.rows.firstWhere((r) => r.first == 'مجموع الأصول').last;
    expect(doc.rows.last.last, assets);
  });

  test('under the rule, an unrecorded sale is waiting', () async {
    await sell();
    expect((await sv.delivery.pending()).rows, isEmpty);
    await sv.accounting.setSetting(Policy.deliverAll, '1');
    await sv.accounting.setSetting('delivery_from', '2026-01-01');
    expect((await sv.delivery.pending()).rows, hasLength(1));
  });
}
