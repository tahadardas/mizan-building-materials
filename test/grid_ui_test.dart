// The table in the hand: sort, filter, hide a column, and it is remembered.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/core/widgets/paged.dart';

import 'support.dart';

const cols = [
  Col('الاسم', 'name'),
  Col('المبلغ', 'amount', type: CT.money, curKey: 'cur'),
];

Widget app(Widget body) => MaterialApp(
  theme: buildTheme(),
  home: Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(body: body),
  ),
);

/// The shown values of the name column, top to bottom.
List<String> names(WidgetTester t) => [
  for (final n in ['رمل', 'بحص', 'إسمنت'])
    if (find.textContaining(n).evaluate().isNotEmpty) n,
]..sort(
  (a, b) => t
      .getTopLeft(find.textContaining(a).first)
      .dy
      .compareTo(t.getTopLeft(find.textContaining(b).first).dy),
);

void main() {
  final saved = <String, String>{};
  setUp(() {
    saved.clear();
    GridStore.session.clear();
    GridStore.load = (k) async => saved[k] ?? '';
    GridStore.save = (k, v) async => saved[k] = v;
  });
  tearDown(resetGlobals);

  testWidgets('heading clicks sort by value; a filter narrows with totals', (
    t,
  ) async {
    const rows = <Map<String, Object?>>[
      {'id': 1, 'name': 'رمل', 'amount': 1000000, 'cur': 'USD'},
      {'id': 2, 'name': 'بحص', 'amount': 90000, 'cur': 'USD'},
      {'id': 3, 'name': 'إسمنت', 'amount': 200000000, 'cur': 'SYP'},
    ];
    await t.pumpWidget(app(const DataGrid(cols: cols, rows: rows)));
    await settleUi(t);
    Future<void> heading() async {
      await t.tap(find.text('المبلغ'));
      await t.pump(const Duration(milliseconds: 400));
      await settleUi(t);
    }

    await heading();
    expect(names(t), ['بحص', 'رمل', 'إسمنت']);
    await heading();
    expect(names(t), ['إسمنت', 'رمل', 'بحص']);
    await heading();
    expect(names(t), ['رمل', 'بحص', 'إسمنت']);

    await t.tap(find.bySemanticsLabel('تصفية المبلغ'));
    await settleUi(t);
    await t.tap(find.text('يساوي'));
    await settleUi(t);
    await t.tap(find.text('أكبر من').last);
    await settleUi(t);
    await t.enterText(find.byType(TextField).last, '50');
    await t.tap(find.text('تطبيق'));
    await settleUi(t);
    expect(names(t), ['رمل', 'إسمنت']);
    // the currencies are summed apart
    expect(find.textContaining('100.00 USD'), findsWidgets);
    expect(find.textContaining('20,000 SYP'), findsWidgets);
    await t.tap(find.text('مسح الفلاتر'));
    await settleUi(t);
    expect(names(t), hasLength(3));
  });

  testWidgets('an opening line and a subtotal hold their places', (t) async {
    const rows = <Map<String, Object?>>[
      {'name': 'افتتاحي', 'amount': '5', '_strong': true, '_fixed': 'top'},
      {'name': 'رمل', 'amount': '1,000'},
      {'name': 'بحص', 'amount': '9'},
      {'name': 'المجموع', 'amount': '1,009', '_fixed': 'bottom'},
    ];
    await t.pumpWidget(
      app(
        const DataGrid(
          cols: [Col('الاسم', 'name'), Col('المبلغ', 'amount', type: CT.int_)],
          rows: rows,
        ),
      ),
    );
    await settleUi(t);
    await t.tap(find.text('المبلغ'));
    await t.pump(const Duration(milliseconds: 400));
    await settleUi(t);
    double y(String s) => t.getTopLeft(find.textContaining(s)).dy;
    expect(y('افتتاحي'), lessThan(y('بحص')));
    expect(y('بحص'), lessThan(y('رمل')));
    expect(y('رمل'), lessThan(y('المجموع')));
    expect(find.textContaining('2 سجل'), findsOneWidget);
  });

  testWidgets('a paged list is sorted over every page, by the database', (
    t,
  ) async {
    late AppDatabase db;
    await t.runAsync(() async {
      db = AppDatabase.memory();
      await db.q('SELECT 1');
      await db.customStatement('CREATE TABLE t(id INTEGER, name TEXT, n INT)');
      for (var i = 1; i <= 30; i++) {
        await db.customStatement("INSERT INTO t VALUES($i, 'صف$i', $i)");
      }
    });
    await t.pumpWidget(
      app(
        PagedBox(
          query: db.q,
          sql: 'SELECT id,name,n FROM t ORDER BY id',
          pageSize: 10,
          builder: (_, r) => DataGrid(
            cols: const [Col('الاسم', 'name'), Col('العدد', 'n', type: CT.int_)],
            rows: r,
          ),
        ),
      ),
    );
    await settleUi(t);
    for (var i = 0; i < 2; i++) {
      await t.tap(find.text('العدد'));
      await t.pump(const Duration(milliseconds: 400));
      await settleUi(t);
    }
    // the largest of all thirty leads, though it was on the third page
    expect(find.text('صف30'), findsOneWidget);
    expect(find.text('صف1'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(db.close);
  });
}
