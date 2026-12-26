// Each rule refuses when switched off and changes nothing when left alone.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/policies.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell;

void main() {
  setUp(() async {
    await setup();
    await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '15', paid: '0', contact: supp),
    );
  });

  Future<void> refused(Future<Object?> Function() act, String word) =>
      expectLater(
        act(),
        throwsA(
          isA<AppException>().having((e) => e.message, 'why', contains(word)),
        ),
      );

  test('below cost, credit and future dates can each be refused', () async {
    // defaults: sand bought at 15 sells at 12 on credit
    await sv.trading.saveAndPost(sell('1', '2026-02-02'));

    await sv.accounting.setSetting(Policy.belowCost, '0');
    await refused(
      () => sv.trading.saveAndPost(sell('1', '2026-02-02')),
      'أقل من كلفته',
    );
    await sv.accounting.setSetting(Policy.belowCost, '1');

    await sv.accounting.setSetting(Policy.creditSales, '0');
    await refused(
      () => sv.trading.saveAndPost(sell('1', '2026-02-02')),
      'الآجل',
    );
    await sv.trading.saveAndPost(sell('1', '2026-02-02', paid: '12'));

    await sv.accounting.setSetting(Policy.futureDates, '0');
    await refused(
      () => sv.trading.saveAndPost(sell('1', '2099-01-01', paid: '12')),
      'لاحق',
    );
  });

  test('a discount over the ceiling is refused', () async {
    await sv.accounting.setSetting(Policy.maxDiscount, '10');
    InvoiceInput sale(String off) => InvoiceInput(
      docType: 'sale',
      date: '2026-02-02',
      currency: 'USD',
      rate: r1,
      contactId: cust,
      cashboxId: usdBox,
      discount: d(off),
      items: [
        ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('100')),
      ],
    );
    await refused(() => sv.trading.saveAndPost(sale('11')), 'المسموح');
    await sv.trading.saveAndPost(sale('10'));
  });
}
