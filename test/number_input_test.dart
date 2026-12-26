import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/widgets/fields.dart';

void main() {
  testWidgets('"1,5" never silently becomes 15', (tester) async {
    final c = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TF(c, 'رقم', num: true))),
    );
    Future<String> type(List<String> steps) async {
      await tester.enterText(find.byType(TextField), '');
      for (final s in steps) {
        await tester.enterText(find.byType(TextField), s);
      }
      return c.text;
    }

    // typed comma: shown at once as the decimal point
    expect(await type(['1', '1,', '1.5']), '1.5');
    // pasted ambiguous value: refused, the field keeps what it had
    expect(await type(['7', '1,5']), '7');
    expect(await type(['1,234.5']), '1,234.5');
    expect(await type(['١٢٣٤']), '1,234');
    expect(await type(['۱۲۳۴']), '1,234');
    expect(Fx.parse('۱٫۵', Fx.qScale), 15000);
    // two decimal points or an inner minus are refused, not "repaired"
    expect(await type(['1.2', '1.2.3']), '1.2');
    expect(await type(['12', '12-5']), '12');
    expect(await type(['7', '1.250.50']), '7');
    expect(await type(['7', '1,,250']), '7');
    expect(await type(['-', '-1250']), '-1,250');
  });
}
