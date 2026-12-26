// The rental window can price digging by the cubic metre.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/features/equipment/equipment_dialogs.dart';
import 'core_test.dart' hide main;

void main() {
  testWidgets('length, width, height and price give volume and total', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(setup);
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Builder(
              builder: (ctx) => Scaffold(
                body: TextButton(
                  onPressed: () => showRentalDialog(ctx),
                  child: const Text('افتح'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    await tester.tap(find.text('افتح'));
    await settle();
    await tester.tap(find.text('بالساعة').first);
    await settle();
    await tester.tap(find.text('بالمتر المكعب (حفر جور)').last);
    await settle();
    Future<void> type(String label, String v) async {
      await tester.enterText(find.widgetWithText(TextField, label), v);
      await tester.pump();
    }

    await type('الطول (م)', '2');
    await type('العرض (م)', '1.5');
    await type('الارتفاع (م)', '3');
    await type('عدد الجور', '4');
    await type('سعر المتر المكعب', '3');
    await type('المبلغ المدفوع', '108');
    await settle();
    expect(find.textContaining('الحجم: 36'), findsOneWidget);
    expect(find.textContaining('الإجمالي: 108.00'), findsOneWidget);
    await tester.tap(find.textContaining('حفظ').last);
    await settle();
    final row = (await tester.runAsync(
      () => db.q1('SELECT * FROM equipment_rentals'),
    ))!;
    expect(row['hours'], d('36'));
    expect(row['hour_rate'], d('3'));
    expect(row['total'], d('108'));
    expect('${row['notes']}', contains('2 × 1.5 × 3 × 4 جورة'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
