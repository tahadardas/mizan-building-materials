// Regressions for the findings of the 1.3.4 visual audit.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/shell.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/partner_service.dart';
import 'package:mizan/core/widgets/common.dart';
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/features/settings/audit_view.dart';
import 'core_test.dart' hide main;

Future<ProviderContainer> pumpShell(WidgetTester t) async {
  t.view.physicalSize = const Size(1366, 768);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.runAsync(setup);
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
        home: const Shell(),
      ),
    ),
  );
  await settle(t);
  return c;
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 10));
}

void main() {
  test('the audit log shows amounts and names, never stored integers', () {
    final s = humanize('{"type":"sale","no":"2026-1","total":1050000}');
    expect(s, contains('النوع: فاتورة مبيعات'));
    expect(s, contains('الرقم: 2026-1'));
    expect(s, contains('الإجمالي: 105.00'));
    expect(s, isNot(contains('1050000')));
    expect(humanize('{"rate":1000000}'), contains('0.0001'));
    expect(
      humanize('{"status":"half","ot":20000,"draft":true}'),
      allOf(
        contains('نصف يوم'),
        contains('ساعات إضافية: 2'),
        contains('مسودة'),
      ),
    );
  });

  test('a hyphen after an Arabic letter is not read as a minus sign', () {
    expect(bidi('ش-2026-1'), 'ش-\u20662026-1\u2069');
    expect(bidi('-1,250'), '\u2066-1,250\u2069');
    expect(bidi('الرصيد -5'), 'الرصيد \u2066-5\u2069');
  });

  testWidgets('screens start at the top; tab content clears the tab line', (
    t,
  ) async {
    final c = await pumpShell(t);
    expect(t.getTopLeft(find.textContaining('لوحة القيادة')).dy, lessThan(90));
    c.read(navProvider.notifier).go(Sec.treasury, 3);
    await settle(t);
    // measured from the edge that clips, not from the tab bar
    final line = t.getTopLeft(find.byType(TabBarView)).dy;
    final field = t.getTopLeft(find.byType(TextField).first).dy;
    expect(field - line, greaterThanOrEqualTo(8));
    await close(t);
  });

  testWidgets('closing a half-filled card asks first; required is shown', (
    t,
  ) async {
    final c = await pumpShell(t);
    c.read(navProvider.notifier).go(Sec.accounts, 0);
    await settle(t);
    await t.tap(find.textContaining('إضافة طرف'));
    await settle(t);
    // saving without the name says so at the field
    await t.tap(find.text('حفظ (Ctrl+S)'));
    await settle(t);
    expect(find.text('أدخل الاسم'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'الاسم (مطلوب)'), 'سامر');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    expect(find.textContaining('تعديلات غير محفوظة'), findsOneWidget);
    await t.tap(find.text('رجوع'));
    await settle(t);
    expect(find.text('إضافة طرف'), findsOneWidget);
    await close(t);
  });

  testWidgets('an amount is never cut short in a narrow column', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: DataGrid(
              cols: const [
                Col('a', 'a', flex: 3),
                Col('b', 'b', flex: 3),
                Col('n', 'n', type: CT.money),
              ],
              rows: const [
                {'a': 'x', 'b': 'y', 'n': 125000000000},
              ],
            ),
          ),
        ),
      ),
    );
    final p = t.renderObject<RenderParagraph>(find.text('12,500,000.00'));
    expect(p.didExceedMaxLines, isFalse);
  });

  testWidgets('accounting: chart, ledger, partners and report fit 1366x768', (
    t,
  ) async {
    final c = await pumpShell(t);
    await t.runAsync(
      () => sv.partners.save(
        const Partner(code: '', name: 'أحمد', share: 500000),
      ),
    );
    c.read(navProvider.notifier).go(Sec.accounting, 0);
    await settle(t);
    await t.tap(find.text('الموجودات'));
    await settle(t);
    expect(find.textContaining('رصيد سابق'), findsOneWidget);
    c.read(navProvider.notifier).go(Sec.accounting, 1);
    await settle(t);
    expect(find.text('أحمد'), findsOneWidget);
    await t.tap(find.text('شريك جديد'));
    await settle(t);
    expect(find.text('نسبته من الأرباح %'), findsOneWidget);
    await t.tap(find.text('إلغاء'));
    await settle(t);
    c.read(navProvider.notifier).go(Sec.accounting, 3);
    await settle(t);
    expect(find.textContaining('صافي الربح'), findsWidgets);
    c.read(navProvider.notifier).go(Sec.accounting, 4);
    await settle(t);
    expect(t.takeException(), isNull);
    await close(t);
  });

  testWidgets('an empty list says why and what to do next', (t) async {
    final c = await pumpShell(t);
    c.read(navProvider.notifier).go(Sec.sales);
    await settle(t);
    expect(find.textContaining('لا فواتير بين'), findsOneWidget);
    await t.tap(find.text('المرتجعات'));
    await settle(t);
    expect(find.textContaining('افتح الفاتورة الأصلية'), findsOneWidget);
    await close(t);
  });
}
