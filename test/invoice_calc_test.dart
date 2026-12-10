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
}
