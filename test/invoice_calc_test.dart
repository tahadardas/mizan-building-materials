import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/invoice_calc.dart';

void main() {
  test('repeated lines of a product are summed against the stock', () {
    expect(expectedStock(docType: 'sale', current: 8, lineQtyBase: [6, 4]), -2);
  });
  test('correcting a posted document does not deduct it twice', () {
    // 10 bought, 4 sold (6 left); the sale is corrected to 5
    expect(
      expectedStock(docType: 'sale', current: 6, original: 4, lineQtyBase: [5]),
      5,
    );
    expect(
      expectedStock(
        docType: 'purchase',
        current: 6,
        original: 10,
        lineQtyBase: [12],
      ),
      8,
    );
  });
  test('billing earlier receipts adds only what was not received', () {
    int after(int received) => expectedStock(
      docType: 'purchase',
      current: 30,
      lineQtyBase: [20],
      alreadyReceived: received,
    );
    expect(after(20), 30);
    expect(after(12), 38);
    expect(after(25), 30);
  });
  test('goods 370, discount 20, transport 10, paid 100', () {
    final t = InvoiceTotals.of(
      docType: 'sale',
      lineTotals: [370],
      discount: 20,
      transportMode: 'separate',
      transport: 10,
      paid: 100,
    );
    expect((t.total, t.remaining), (360, 260));
  });
  test('the carrier is never added to what the supplier is owed', () {
    final t = InvoiceTotals.of(
      docType: 'purchase',
      lineTotals: [100],
      paid: 40,
      freightMode: 'external',
      freight: 30,
      freightPaid: 10,
    );
    expect((t.total, t.remaining, t.carrierRemaining), (100, 60, 20));
    expect(t.materialCost, 130);
  });
}
