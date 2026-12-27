// The statements whose figures are worked out inside a screen: customer,
// supplier, worker and custody, read off the screen itself and checked by hand.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/app/view_memory.dart';
import 'package:mizan/core/accounting/custody_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/widgets/export_bar.dart';
import 'package:mizan/core/widgets/fields.dart';
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/features/contacts/accounts_screen.dart';
import 'package:mizan/features/employees/workers_screen.dart';
import 'package:mizan/features/treasury/custody_tab.dart';

import 'core_test.dart' hide main;
import 'load_scenario.dart';
import 'phase_01_fixture.dart';
import 'support.dart';

/// The amount in whole units, as it is written by hand.
num _n(Object? v) => v == null ? 0 : (v as int) / 10000;

Future<ProviderContainer> _open(WidgetTester t, Widget screen) async {
  t.view.physicalSize = const Size(1600, 1000);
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
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (x, ch) =>
            Directionality(textDirection: TextDirection.rtl, child: ch!),
        home: Scaffold(body: screen),
      ),
    ),
  );
  await settleUi(t);
  return c;
}

Future<void> _close(WidgetTester t) async {
  expect(t.takeException(), isNull);
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 10));
  await t.runAsync(() => db.close());
}

DataGrid _grid(WidgetTester t, [int i = 0]) =>
    t.widgetList<DataGrid>(find.byType(DataGrid)).elementAt(i);

/// Money rows of the party statement: (date, debit, credit, running, side).
List<(String, num, num, num, String)> _lines(WidgetTester t) => [
  for (final r in _grid(t).rows)
    if (r['_sub'] != true)
      ('${r['date']}', _n(r['d']), _n(r['c']), _n(r['run']), '${r['side']}'),
];

(num, num, num, String) _sum(WidgetTester t) {
  final f = _grid(t).footer!;
  return (_n(f['d']), _n(f['c']), _n(f['run']), '${f['side']}');
}

Future<void> _pick(WidgetTester t, String label, Object value) async {
  final dd = t
      .widgetList<DD>(find.byType(DD))
      .firstWhere((w) => w.label == label);
  dd.onChanged(value);
  await settleUi(t);
}

Future<void> _from(WidgetTester t, String date) async {
  final f = t
      .widgetList<DateF>(find.byType(DateF))
      .firstWhere((w) => w.label == 'من');
  f.ctl.text = date;
  f.onChanged!();
  await settleUi(t);
}

Future<void> _to(WidgetTester t, String date) async {
  final f = t
      .widgetList<DateF>(find.byType(DateF))
      .firstWhere((w) => w.label == 'إلى');
  f.ctl.text = date;
  f.onChanged!();
  await settleUi(t);
}

void main() {
  tearDown(resetGlobals);

  testWidgets('SCREEN-01 customer statement, both currencies', (t) async {
    await t.runAsync(() async {
      await setup();
      await springBooks();
    });
    final app = await _open(t, const StatementView());
    app.read(statementTargetProvider.notifier).set(cust);
    await settleUi(t);
    await _from(t, '2026-01-01');
    await _to(t, '2026-12-31');

    // 4 x 30, one back, 50 paid, rental 100 with 40 at once, cement 2 x 6
    expect(_lines(t), [
      ('2026-01-01', 0, 0, 0, ''),
      ('2026-03-02', 120, 0, 120, 'عليه'),
      ('2026-03-03', 0, 30, 90, 'عليه'),
      ('2026-03-05', 0, 50, 40, 'عليه'),
      ('2026-03-12', 100, 0, 140, 'عليه'),
      ('2026-03-12', 0, 40, 100, 'عليه'),
      ('2026-03-17', 12, 0, 112, 'عليه'),
    ]);
    expect(_sum(t), (232, 120, 112, 'عليه'));

    // a later start carries what came before: 120 - 30 = 90
    await _from(t, '2026-03-04');
    expect(_lines(t).first, ('2026-03-04', 0, 0, 90, 'عليه'));
    expect(_sum(t), (112, 90, 112, 'عليه'));

    // an earlier end stops there
    await _to(t, '2026-03-05');
    expect(_sum(t), (0, 50, 40, 'عليه'));

    // the same man in pounds: 25 x 150,000 less 2,000,000
    await _from(t, '2026-01-01');
    await _to(t, '2026-12-31');
    await _pick(t, 'العملة', 'SYP');
    expect(_lines(t).skip(1).toList(), [
      ('2026-02-02', 3750000, 0, 3750000, 'عليه'),
      ('2026-02-02', 0, 2000000, 1750000, 'عليه'),
    ]);
    expect(_sum(t), (3750000, 2000000, 1750000, 'عليه'));
    await _close(t);
  });

  testWidgets('SCREEN-02 supplier statement and its printed copy', (t) async {
    await t.runAsync(() async {
      await setup();
      await springBooks();
    });
    final app = await _open(t, const StatementView());
    app.read(statementTargetProvider.notifier).set(supp);
    await settleUi(t);
    await _from(t, '2026-01-01');
    await _to(t, '2026-12-31');

    // bought 10 x 20, one went back, 100 paid: we still owe 80
    expect(_lines(t).skip(1).toList(), [
      ('2026-03-01', 0, 200, 200, 'له'),
      ('2026-03-04', 20, 0, 180, 'له'),
      ('2026-03-06', 100, 0, 80, 'له'),
    ]);
    expect(_sum(t), (120, 200, 80, 'له'));

    final printed =
        t.widget<ExportBar>(find.byType(ExportBar)).doc() as TableDoc;
    expect(printed.totals!.sublist(3, 7), ['120.00', '200.00', '80.00', 'له']);
    expect(printed.fields['statement.closing'], '80.00 USD (له علينا)');

    // pounds: the load of 25 x 80,000, nothing paid; own freight and the
    // driver are not the supplier's money
    await _pick(t, 'العملة', 'SYP');
    expect(_sum(t), (0, 2000000, 2000000, 'له'));
    await _close(t);
  });

  testWidgets('SCREEN-03 a cancelled voucher, and a party on both sides', (
    t,
  ) async {
    await t.runAsync(() async {
      await setup();
      await springBooks();
      final receipt = await id(
        "SELECT id FROM vouchers WHERE voucher_type='receipt'",
      );
      await sv.treasury.cancel(receipt, 'خطأ في الإدخال');
      // the supplier buys 1 sand at 30 on account: customer 30, supplier 80
      await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: '2026-03-20',
          currency: 'USD',
          contactId: supp,
          cashboxId: usdBox,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('1'),
              unitPrice: d('30'),
            ),
          ],
        ),
      );
    });
    final app = await _open(t, const StatementView());
    app.read(statementTargetProvider.notifier).set(cust);
    await settleUi(t);
    await _from(t, '2026-01-01');
    await _to(t, '2099-12-31');

    // the 50 is owed again: 112 + 50, and the pair is not listed
    expect(_sum(t), (232, 70, 162, 'عليه'));
    app.read(viewMemoryProvider)['statements.undone'] = true;
    t.widget<UndoneChip>(find.byType(UndoneChip)).onChanged();
    await settleUi(t);
    expect(_sum(t), (282, 120, 162, 'عليه'));

    app.read(viewMemoryProvider)['statements.undone'] = false;
    app.read(statementTargetProvider.notifier).set(supp);
    await settleUi(t);
    // opens as the supplier he is: 80 owed to him, 30 owed by him beside it
    expect(_sum(t), (120, 200, 80, 'له'));
    expect(find.textContaining('ذمته كزبون 30.00'), findsOneWidget);
    await _pick(t, 'نوع الكشف', '1200');
    expect(_sum(t), (30, 0, 30, 'عليه'));
    await _pick(t, 'نوع الكشف', 'net');
    expect(_sum(t), (150, 200, 50, 'له'));
    await _close(t);
  });

  testWidgets('SCREEN-04 worker statement', (t) async {
    await t.runAsync(() async {
      await setup();
      await springBooks();
    });
    await _open(t, const WorkersScreen());
    await t.tap(find.text('كشف حساب عامل'));
    await settleUi(t);

    Future<void> choose(int emp) async {
      t.widget<Picker>(find.byType(Picker)).onChanged(Opt(emp, ''));
      await settleUi(t);
    }

    (num, num) side(String acc) {
      final rows = _grid(t).rows.where((r) => r['acc'] == acc);
      return (
        rows.fold<num>(0, (a, r) => a + _n(r['d'])),
        rows.fold<num>(0, (a, r) => a + _n(r['c'])),
      );
    }

    await choose(worker);
    // six days at 10, 15 of it the advance, 30 paid out: 15 still due
    expect(side('1300'), (15, 15));
    // the wage is credited net of the advance: 60 - 15, then 30 paid
    expect(side('2200'), (30, 45));
    expect(find.textContaining('مستحق 15.00   |   سلف 0.00'), findsOneWidget);

    final driver = (await t.runAsync(
      () => id("SELECT id FROM employees WHERE code='D1'"),
    ))!;
    await choose(driver);
    expect(side('2200'), (0, 150000));
    expect(find.textContaining('مستحق 150,000'), findsOneWidget);
    await _close(t);
  });

  testWidgets('SCREEN-05 custody balances and statement', (t) async {
    late int driver;
    await t.runAsync(() async {
      await setup();
      await springBooks();
      driver = await id("SELECT id FROM employees WHERE code='D1'");
      final type = await id('SELECT id FROM expense_types ORDER BY id LIMIT 1');
      Future<int> issue(int e, int box, String a, [int? rate]) =>
          sv.custody.issue(
            employeeId: e,
            cashboxId: box,
            amount: d(a),
            date: '2026-04-01',
            rate: rate ?? r1,
          );
      // the worker holds 200, spends 60, buys goods for 40, gives 50 back
      await issue(worker, usdBox, '200');
      await sv.custody.settle(
        employeeId: worker,
        currency: 'USD',
        date: '2026-04-02',
        expenses: [
          CustodyExpense(amount: d('60'), expenseTypeId: type),
          CustodyExpense.goods(
            amount: d('40'),
            productId: sand,
            unitId: m3,
            qty: d('2'),
          ),
        ],
        returnAmount: d('50'),
        returnCashboxId: usdBox,
      );
      // the driver holds 20, spends 35, is given 10 of the 15 back
      await issue(driver, usdBox, '20');
      await sv.custody.settle(
        employeeId: driver,
        currency: 'USD',
        date: '2026-04-03',
        expenses: [CustodyExpense(amount: d('35'), expenseTypeId: type)],
      );
      await sv.custody.reimburse(
        employeeId: driver,
        cashboxId: usdBox,
        amount: d('10'),
        date: '2026-04-04',
      );
      // one cancelled, and one in pounds that stays apart
      final wrong = await issue(worker, usdBox, '30');
      await sv.custody.cancel(wrong, 'خطأ في الإدخال');
      await issue(worker, sypBox, '100000', rate);
    });
    await _open(
      t,
      const Padding(padding: EdgeInsets.all(12), child: CustodyTab()),
    );

    List<Object?> row(int e, String cur) {
      final r = _grid(
        t,
      ).rows.singleWhere((x) => x['id'] == e && x['cur'] == cur);
      return [
        for (final k in ['issued', 'spent', 'returned', 'reimbursed', 'bal'])
          _n(r[k]),
      ];
    }

    expect(row(worker, 'USD'), [200, 100, 50, 0, 50]);
    expect(row(worker, 'SYP'), [100000, 0, 0, 0, 100000]);
    expect(row(driver, 'USD'), [20, 35, 0, 10, -5]);
    expect(_grid(t).rows, hasLength(3));

    // the worker's own statement: all his movements, the cancelled one marked
    _grid(t).onOpen!(_grid(t).rows.firstWhere((x) => x['id'] == worker));
    await settleUi(t);
    final moves = _grid(t, 1).rows;
    expect(moves.map((r) => r['employee_id']).toSet(), {worker});
    expect(moves.where((r) => r['status'] != 'posted'), hasLength(1));

    // the printed statement leaves the cancelled one out
    final printed =
        t.widgetList<ExportBar>(find.byType(ExportBar)).last.doc() as TableDoc;
    expect([for (final r in printed.rows) '${r[4]} ${r[5]}']..sort(), [
      '100,000 SYP',
      '200.00 USD',
      '40.00 USD',
      '50.00 USD',
      '60.00 USD',
    ]);
    await _close(t);
  });
}
