// A message closed by hand must not break the next one: it once did, and the
// save that raised the next message never finished.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/widgets/common.dart';

void main() {
  testWidgets('saving again after closing the error message ends', (t) async {
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    Future<bool> save() =>
        guard(ctx, () async => throw AppException('الرصيد غير كافٍ'));
    await save();
    await t.pump();
    await t.tap(find.byIcon(Icons.close));
    await t.pump();
    expect(await save(), isFalse);
    await t.pump();
    expect(find.text('الرصيد غير كافٍ'), findsOneWidget);
    await t.pump(const Duration(seconds: 7));
  });
}
