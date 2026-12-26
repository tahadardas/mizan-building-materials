import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/money_ink.dart';

void main() {
  test('debit and outgoing are red, credit and incoming green', () {
    for (final (header, value) in const [
      ('مدين', '900,000'),
      ('ختامي مدين', '12.50'),
      ('صادر', '1,800'),
      ('له/عليه', 'عليه'),
      ('الرصيد', '900,000 SYP مدين'),
    ]) {
      expect(moneyInk(header, value), redInk, reason: '$header $value');
    }
    for (final (header, value) in const [
      ('دائن', '900,000'),
      ('وارد', '1,800'),
      ('له/عليه', 'له'),
      ('الرصيد', '12.50 دائن'),
    ]) {
      expect(moneyInk(header, value), greenInk, reason: '$header $value');
    }
    // zeros, words and columns with no direction stay plain
    expect(moneyInk('مدين', '0'), isNull);
    expect(moneyInk('البيان', 'سداد دين له'), isNull);
    expect(moneyInk('المدفوع', '500'), isNull);
  });
}
