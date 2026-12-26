// What a list shows is what its search, filters and totals work on.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/widgets/common.dart' show today;
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/core/widgets/grid_model.dart' show ColFilter, Op;
import 'package:mizan/core/widgets/paged.dart';

import 'core_test.dart' hide main;
import 'support.dart';
import 'ui_audit_test.dart' show close, pumpShell, settle;

GridModel get model => GridStore.session['invoices:sale']!;

/// The totals line under the list, without direction marks.
String totals(WidgetTester t) => t
    .widgetList<Text>(find.byType(Text))
    .map((w) => (w.data ?? '').replaceAll(RegExp('[\u2066-\u2069]'), ''))
    .where((s) => s.startsWith('USD') || s.startsWith('بحسب التصفية'))
    .join('\n');

void main() {
  setUp(resetGlobals);

  testWidgets('cash customer is found, and totals follow the column filter', (
    t,
  ) async {
    await pumpShell(t);
    await t.runAsync(() async {
      await sv.trading.saveAndPost(
        purchase(sand, m3, '1000', '1', paid: '1000'),
      );
      for (final qty in ['375', '75']) {
        await sv.trading.saveAndPost(
          sale([
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d(qty),
              unitPrice: d('10000'),
            ),
          ], paid: '${qty}0000'),
        );
      }
    });
    await t.tap(find.text('المبيعات').first);
    await settle(t);
    for (final (i, date) in [(1, '2000-01-01'), (2, '2100-01-01')]) {
      await t.enterText(find.byType(TextField).at(i), date);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await settle(t);
    }
    expect(totals(t), contains('4,500,000.00'));

    // the list says «نقدي», so searching for it must find them
    await t.enterText(find.byType(TextField).first, 'نقدي');
    await t.pump(const Duration(seconds: 1));
    await settle(t);
    expect(totals(t), contains('4,500,000.00'));
    expect(find.textContaining('3,750,000'), findsWidgets);

    model.filters['total'] = const ColFilter(Op.gt, a: '1000000');
    await t.enterText(find.byType(TextField).first, '');
    await t.pump(const Duration(seconds: 1));
    await settle(t);
    expect(totals(t), contains('3,750,000.00'));
    expect(totals(t), isNot(contains('4,500,000.00')));

    // the column filters read the words and the numbers as shown
    for (final (key, value, count) in [
      ('party', 'نقدي', 2),
      ('number', '-1', 1),
      ('status', 'posted', 2),
    ]) {
      model.filters
        ..clear()
        ..[key] = key == 'status'
            ? ColFilter(Op.anyOf, any: {value})
            : ColFilter(Op.contains, a: value);
      await t.enterText(find.byType(TextField).first, ' ');
      await t.pump(const Duration(seconds: 1));
      await t.enterText(find.byType(TextField).first, '');
      await t.pump(const Duration(seconds: 1));
      await settle(t);
      expect(totals(t), contains('$count فاتورة'), reason: key);
    }
    await close(t);
  });

  testWidgets('voucher totals follow the column filter', (t) async {
    await pumpShell(t);
    await t.runAsync(() async {
      for (final (type, amount) in [('receipt', '900'), ('payment', '40')]) {
        await sv.treasury.create(
          VoucherInput(
            type: type,
            date: today(),
            cashboxId: usdBox,
            amount: d(amount),
            contactId: type == 'receipt' ? cust : supp,
          ),
        );
      }
    });
    await t.tap(find.text('الصندوق').first);
    await settle(t);
    await t.tap(find.text('السندات').first);
    await settle(t);
    String line() => t
        .widgetList<Text>(find.byType(Text))
        .map((w) => (w.data ?? '').replaceAll(RegExp('[\u2066-\u2069]'), ''))
        .where((s) => s.startsWith('USD:'))
        .join('\n');
    expect(line(), contains('2 سند'));
    final grid = t.element(find.byType(DataGrid).first);
    final host = grid.findAncestorWidgetOfExactType<GridHost>()!;
    host.model.filters['amount'] = const ColFilter(Op.gt, a: '100');
    host.changed({
      'amount': (kind: ColKind.number, scale: 1, sortBy: ['amount']),
    });
    await settle(t);
    expect(line(), contains('1 سند'));
    expect(line(), contains('قبض 900.00'));
    expect(line(), contains('صرف 0.00'));
    await close(t);
  });

  testWidgets('every column of a paged list is one its query gives', (t) async {
    await pumpShell(t);
    final seen = <String>{};

    Future<void> check() async {
      for (final box in t.widgetList<PagedBox>(find.byType(PagedBox))) {
        final grid = find.descendant(
          of: find.byWidget(box),
          matching: find.byType(DataGrid),
        );
        if (grid.evaluate().isEmpty || !seen.add(box.sql)) continue;
        for (final c in t.widget<DataGrid>(grid.first).cols) {
          await t.runAsync(
            () => db.q(
              'SELECT g."${c.key}" FROM (${box.sql}) AS g LIMIT 0',
              box.args,
            ),
          );
        }
      }
    }

    for (final screen in [
      'المواد',
      'الزبائن والموردون',
      'الصندوق',
      'العمال',
      'الآليات',
      'الإعدادات',
    ]) {
      await t.tap(find.text(screen).first);
      await settle(t);
      await check();
      final tabs = t.widgetList<Tab>(find.byType(Tab)).toList();
      for (final tab in tabs) {
        final found = find.byWidget(tab);
        if (found.evaluate().isEmpty) continue;
        await t.tap(found.first, warnIfMissed: false);
        await settle(t);
        await check();
      }
    }
    debugPrint('paged lists checked: ${seen.length}');
    expect(seen.length, greaterThan(8));
    await close(t);
  });
}
