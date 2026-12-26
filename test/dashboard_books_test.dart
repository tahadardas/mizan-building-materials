// What the dashboard says about the books.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/widgets/common.dart' show monthStart;
import 'package:mizan/features/dashboard/dashboard_screen.dart';
import 'core_test.dart' hide main;

Future<void> expense(String date, String amount) async => sv.treasury.create(
  VoucherInput(
    type: 'expense',
    date: date,
    cashboxId: usdBox,
    amount: d(amount),
    expenseTypeId: await id('SELECT MIN(id) FROM expense_types'),
  ),
);

Future<void> show(WidgetTester tester) async {
  final c = ProviderContainer(
    overrides: [servicesProvider.overrideWithValue(sv)],
  );
  c.read(sessionProvider.notifier).set(sv.session);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: DashboardScreen(),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  Finder text(String s) => find.textContaining(s, findRichText: true);

  testWidgets('this month\'s profit leaves out next month', (tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await setup();
      await expense(monthStart(), '70');
      final now = DateTime.now();
      await expense(
        DateTime(now.year, now.month + 1).toIso8601String().substring(0, 10),
        '513',
      );
    });
    await show(tester);
    expect(text('-70.00'), findsWidgets);
    expect(text('583.00'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a material whose stock disagrees with its negative sales '
      'is announced', (tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await setup();
      // what an older version could leave behind after cancelling a sale
      await db.ins(
        'INSERT INTO stock_balances(product_id,qty,value_base) VALUES(?,?,?)',
        [sand, -d('3'), -d('15')],
      );
    });
    await show(tester);
    expect(text('سلامة النظام'), findsWidgets);
    expect(text('الرمل'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
