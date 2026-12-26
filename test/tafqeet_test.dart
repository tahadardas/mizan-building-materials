import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/tafqeet.dart';

void main() {
  test('numbers in words', () {
    expect(numberWords(0), 'صفر');
    expect(numberWords(25), 'خمسة وعشرون');
    expect(numberWords(100), 'مئة');
    expect(numberWords(2000), 'ألفان');
    expect(numberWords(3500), 'ثلاثة آلاف وخمسمئة');
    expect(numberWords(11000), 'أحد عشر ألفاً');
    expect(numberWords(100000), 'مئة ألف');
    expect(numberWords(1250000), 'مليون ومئتان وخمسون ألفاً');
  });

  test('an amount with cents', () {
    expect(
      amountWords(12 * Fx.mScale + Fx.mScale ~/ 2, 'USD'),
      'فقط اثنا عشر و50/100 دولار أمريكي لا غير',
    );
    expect(amountWords(7 * Fx.mScale, 'SYP'), 'فقط سبعة ليرة سورية لا غير');
  });
}
