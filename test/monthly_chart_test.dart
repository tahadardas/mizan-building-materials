// Sales and net profit by month, from the books.
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/dashboard/monthly_chart.dart';
import 'core_test.dart' hide main;

Future<void> trade() async {
  await setup();
  await sv.trading.saveAndPost(
    purchase(sand, m3, '50', '8', contact: supp), // 2026-02-01
  );
  await sv.trading.saveAndPost(
    sale([
      ItemInput(productId: sand, unitId: m3, qty: d('10'), unitPrice: d('15')),
    ], contact: cust), // 2026-02-02
  );
}

void main() {
  test('twelve months ending with this one', () async {
    await trade();
    final m = await monthlyFigures(sv, '2026-05-20');
    expect(m.length, 12);
    expect(m.first.month, '2025-06');
    expect(m.last.month, '2026-05');
    final feb = m.firstWhere((x) => x.month == '2026-02');
    expect(feb.sales, d('150'));
    expect(feb.profit, d('70'));
    expect(m.last.sales, 0);
    await db.close();
  });

  Widget host(List<MonthFigures> m, {bool profit = true}) => MaterialApp(
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: SingleChildScrollView(
          child: MonthlyChart(months: m, base: 'USD', showProfit: profit),
        ),
      ),
    ),
  );

  final some = [
    for (var i = 1; i <= 12; i++)
      MonthFigures(
        '2026-${'$i'.padLeft(2, '0')}',
        i == 2 ? d('150') : 0,
        i == 2 ? -d('70') : 0,
      ),
  ];

  testWidgets('chart, legend and the numbers behind it', (tester) async {
    await tester.pumpWidget(host(some));
    await tester.pumpAndSettle();
    expect(find.byType(BarChart), findsOneWidget);
    expect(find.text('المبيعات'), findsWidgets);
    expect(find.text('صافي الربح'), findsWidgets);
    // only months with movement are listed, with exact amounts
    expect(find.text('2026-02'), findsOneWidget);
    expect(find.text('150.00'), findsOneWidget);
    expect(find.textContaining('70.00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profit is left out for who may not see it', (tester) async {
    await tester.pumpWidget(host(some, profit: false));
    await tester.pumpAndSettle();
    expect(find.text('صافي الربح'), findsNothing);
    expect(find.textContaining('70.00'), findsNothing);
  });

  testWidgets('nothing sold yet says so', (tester) async {
    await tester.pumpWidget(
      host([for (final m in some) MonthFigures(m.month, 0, 0)]),
    );
    expect(find.byType(BarChart), findsNothing);
    expect(find.textContaining('تظهر الرسوم'), findsOneWidget);
  });
}
