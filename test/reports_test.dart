// Reports show what was entered, and an empty one says why.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/widgets/common.dart';
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/report_tools.dart';
import 'package:mizan/features/reports/reports_screen.dart';

import 'core_test.dart' hide main;
import 'support.dart';

/// One purchase, one sale and a trip, all dated today.
Future<void> seed() async {
  await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'purchase',
      date: today(),
      currency: 'USD',
      rate: r1,
      contactId: supp,
      cashboxId: usdBox,
      items: [
        ItemInput(productId: sand, unitId: m3, qty: d('50'), unitPrice: d('8')),
      ],
    ),
  );
  await sv.trading.saveAndPost(
    InvoiceInput(
      docType: 'sale',
      date: today(),
      currency: 'USD',
      rate: r1,
      contactId: cust,
      paid: d('20'),
      cashboxId: usdBox,
      items: [
        ItemInput(productId: sand, unitId: m3, qty: d('7'), unitPrice: d('15')),
      ],
    ),
  );
  await sv.equipment.addTrip(
    equipmentId: await id("SELECT id FROM equipment WHERE name LIKE '%تريلا%'"),
    date: today(),
    kind: 'inbound',
    productId: sand,
    quarry: 'مقلع النهر',
    driver: 'أبو أحمد',
    trips: 3,
    currency: 'USD',
  );
}

void main() {
  setUp(() async {
    await setup();
    await seed();
  });

  test('each report carries the figures of what was entered', () async {
    Future<String> cells(
      String report, {
      String q = '',
      String cur = '',
    }) async {
      final def = [
        ...reportDefs,
        ...reportDefs2,
      ].firstWhere((r) => r.id == report);
      final data = await def.build(
        sv,
        RParams(
          from: '${today().substring(0, 4)}-01-01',
          to: today(),
          q: q,
          cur: cur,
        ),
      );
      return [for (final r in data.rows) r.join('|')].join('\n');
    }

    for (final (report, expected) in [
      ('sales_daily', '105.00'),
      ('purch_daily', '400.00'),
      ('sales_customer', 'زبون'),
      ('purch_supplier', 'مورد'),
      ('open_customers', '85.00'),
      ('customers_bal', '85.00'),
      ('suppliers_bal', '400.00'),
      ('stock_balances', '43'),
      ('cash_moves', '20.00'),
      ('product_profit', '49.00'),
      ('trips_trailer', 'أبو أحمد'),
    ]) {
      expect(await cells(report), contains(expected), reason: report);
    }
    // the trip search finds the driver and the truck, and keeps to the currency
    expect(await cells('trips_trailer', q: 'أحمد'), contains('مقلع النهر'));
    expect(await cells('trips_trailer', q: 'تريلا'), contains('مقلع النهر'));
    expect(await cells('trips_trailer', cur: 'SYP'), isEmpty);
  });

  testWidgets('filters stay with their report, and emptiness is explained', (
    t,
  ) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildTheme(),
          builder: (x, ch) =>
              Directionality(textDirection: TextDirection.rtl, child: ch!),
          home: const Scaffold(body: ReportsScreen()),
        ),
      ),
    );
    await settleUi(t);
    await t.tap(find.text('المبيعات حسب الزبون').last);
    await settleUi(t);
    await t.enterText(find.widgetWithText(TextField, 'بحث / تصفية'), 'لا أحد');
    await t.pump(const Duration(milliseconds: 400));
    await settleUi(t);
    expect(find.text('لا نتائج مع هذه الفلاتر'), findsOneWidget);

    await t.tap(find.text('المشتريات حسب المورد').last);
    await settleUi(t);
    expect(find.text('لا أحد'), findsNothing);
    expect(find.text('لا نتائج مع هذه الفلاتر'), findsNothing);

    // back to the first one: its search is still there, and one tap clears it
    await t.tap(find.text('المبيعات حسب الزبون').last);
    await settleUi(t);
    await t.tap(find.text('مسح الفلاتر'));
    await settleUi(t);
    expect(find.textContaining('105.00'), findsWidgets);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });

  test('grouping adds up each group, never across currencies', () {
    final d = grouped(
      RData(
        ['الزبون', 'العملة', 'المبلغ'],
        [
          ['ب', 'USD', '1,000'],
          ['أ', 'USD', '5'],
          ['ب', 'USD', '2.5'],
          ['أ', 'SYP', '7'],
        ],
        numeric: {2},
        refs: ['r0', 'r1', 'r2', 'r3'],
      ),
      0,
    );
    expect(d.rows.map((r) => r.join('|')).toList(), [
      'الزبون: أ||',
      'أ|USD|5',
      'أ|SYP|7',
      'المجموع (2)||',
      'الزبون: ب||',
      'ب|USD|1,000',
      'ب|USD|2.5',
      'المجموع (2)||1,002.5',
    ]);
    expect(d.strong, {0, 3, 4, 7});
    expect(d.refs![1], 'r1');
  });

  test('the printed copy has the shown columns and rows only', () {
    final doc = TableDoc(
      title: 't',
      subtitle: '',
      info: const [],
      headers: ['a', 'b'],
      rows: [
        ['1', 'x'],
        ['2', 'y'],
      ],
      totals: ['3', ''],
      numeric: {0},
    );
    final shown = asShown(doc, (
      cols: const [Col('b', '1')],
      rows: const [
        {'0': '2', '1': 'y'},
      ],
      filtering: true,
    ));
    expect(shown.headers, ['b']);
    expect(shown.rows, [
      ['y'],
    ]);
    expect(shown.totals, isNull);
    expect(shown.numeric, isEmpty);
  });
}
