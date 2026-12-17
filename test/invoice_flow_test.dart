import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'core_test.dart' hide main;

late WidgetTester _t;

Future<void> settle() async {
  for (var i = 0; i < 6; i++) {
    await _t.runAsync(() => Future.delayed(const Duration(milliseconds: 120)));
    await _t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> open(
  WidgetTester tester, {
  int? editId,
  bool correct = false,
}) async {
  _t = tester;
  final c = ProviderContainer(
    overrides: [servicesProvider.overrideWithValue(sv)],
  );
  c.read(sessionProvider.notifier).set(sv.session);
  await tester.pumpWidget(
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
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showInvoiceDialog(
                ctx,
                'sale',
                editId: editId,
                correct: correct,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await settle();
}

Future<void> close() async {
  await _t.pumpWidget(const SizedBox());
  await _t.pump(const Duration(seconds: 10));
}

String focusedLabel() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<TextField>()
        ?.decoration
        ?.labelText ??
    '';

Future<void> key(LogicalKeyboardKey k, {bool control = false}) async {
  if (control) await _t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await _t.sendKeyEvent(k);
  if (control) await _t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await settle();
}

InvoiceInput sale(int lines) => InvoiceInput(
  docType: 'sale',
  date: '2026-02-01',
  currency: 'USD',
  rate: r1,
  contactId: cust,
  cashboxId: usdBox,
  items: [
    for (var i = 0; i < lines; i++)
      ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('2')),
  ],
);

void screen(WidgetTester t) {
  t.view.physicalSize = const Size(1366, 768);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

void main() {
  testWidgets('saving an incomplete line moves the keyboard to it', (t) async {
    screen(t);
    await t.runAsync(setup);
    await open(t);
    await t.enterText(find.widgetWithText(TextField, 'المادة'), 'رمل');
    await settle();
    await t.testTextInput.receiveAction(TextInputAction.next);
    await settle();
    await t.enterText(find.widgetWithText(TextField, 'السعر'), '15');
    await settle();
    await key(LogicalKeyboardKey.keyS, control: true);
    expect(focusedLabel(), 'الكمية');
    await close();
  });

  testWidgets('a long invoice: Insert shows and focuses the new line', (
    t,
  ) async {
    screen(t);
    await t.runAsync(setup);
    final inv = await t.runAsync(() => sv.trading.saveDraft(sale(50)));
    await open(t, editId: inv);
    await key(LogicalKeyboardKey.insert);
    expect(focusedLabel(), 'المادة');
    final f = FocusManager.instance.primaryFocus!;
    expect(f.rect.top, lessThan(768));
    expect(f.rect.top, greaterThan(0));
    final sw = Stopwatch()..start();
    await t.enterText(find.widgetWithText(TextField, 'الخصم'), '1');
    await t.pump();
    debugPrint(
      'PERF 51-line invoice, one keystroke frame: ${sw.elapsedMilliseconds} ms',
    );
    await close();
  });

  testWidgets('Esc closes the suggestion list before the invoice', (t) async {
    screen(t);
    await t.runAsync(setup);
    await open(t);
    await t.enterText(find.widgetWithText(TextField, 'المادة'), 'ر');
    await settle();
    expect(find.textContaining('الرمل'), findsWidgets);
    final before = find.textContaining('الرمل').evaluate().length;
    await key(LogicalKeyboardKey.escape);
    expect(find.textContaining('الرمل').evaluate().length, lessThan(before));
    expect(find.textContaining('غير محفوظة'), findsNothing);
    expect(find.text('إغلاق (Esc)'), findsOneWidget);
    await close();
  });

  testWidgets('correcting a posted invoice: status shown, no draft button', (
    t,
  ) async {
    screen(t);
    await t.runAsync(setup);
    final inv = await t.runAsync(() async {
      await sv.trading.saveAndPost(
        purchase(sand, m3, '10', '1', contact: supp),
      );
      return sv.trading.saveAndPost(sale(1));
    });
    await open(t, editId: inv, correct: true);
    expect(find.text('حفظ كمسودة'), findsNothing);
    expect(find.text('مرحّلة'), findsOneWidget);
    expect(find.byTooltip('جديد (Ctrl+N)'), findsOneWidget);
    expect(find.byTooltip('طباعة المحفوظ'), findsOneWidget);
    await key(LogicalKeyboardKey.keyN, control: true);
    expect(find.textContaining('فاتورة مبيعات جديد'), findsOneWidget);
    await close();
  });
}
