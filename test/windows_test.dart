// Several windows at once inside the program.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/shell.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/widgets/windows.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';
import 'core_test.dart' hide main;
import 'fast_entry_test.dart' show field, chord, rows, saved;
import 'ui_audit_test.dart' show settle, close;
import 'voucher_print_test.dart' show receipt;

late BuildContext screen;
late ProviderContainer container;
var behind = 0;

Future<void> start(WidgetTester t, {Widget? home}) async {
  t.view.physicalSize = const Size(1600, 900);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  behind = 0;
  await t.runAsync(setup);
  container = ProviderContainer(
    overrides: [servicesProvider.overrideWithValue(sv)],
  );
  container.read(sessionProvider.notifier).set(sv.session);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(),
        navigatorObservers: [Windows.i.observer],
        builder: (x, ch) => Directionality(
          textDirection: TextDirection.rtl,
          child: WindowLayer(child: ch!),
        ),
        home:
            home ??
            Scaffold(
              body: Builder(
                builder: (ctx) {
                  screen = ctx;
                  return Align(
                    alignment: Alignment.topLeft,
                    child: TextButton(
                      onPressed: () => behind++,
                      child: const Text('behind'),
                    ),
                  );
                },
              ),
            ),
      ),
    ),
  );
  await settle(t);
}

Future<void> open(WidgetTester t, Future<Object?> Function() f) async {
  f();
  await settle(t);
}

Finder within(Type dialog, Finder f) =>
    find.descendant(of: find.byType(dialog), matching: f);

String text(WidgetTester t, Finder f) =>
    t.widget<TextField>(f).controller!.text;

void main() {
  testWidgets('a voucher opens beside an invoice and the screen stays usable', (
    t,
  ) async {
    await start(t);
    await open(t, () => showInvoiceDialog(screen, 'sale'));
    await open(t, () => showVoucherDialog(screen, 'capital'));
    expect(find.byType(InvoiceDialog), findsOneWidget);
    expect(find.byType(VoucherDialog), findsOneWidget);
    await t.tap(find.text('behind'));
    expect(behind, 1);
    await close(t);
  });

  testWidgets('saving one window leaves the other and its input', (t) async {
    await start(t);
    await open(t, () => showInvoiceDialog(screen, 'sale'));
    await t.enterText(within(InvoiceDialog, field('الكمية')), '7');
    bool? result;
    showVoucherDialog(screen, 'capital').then((v) => result = v);
    await settle(t);
    await t.enterText(within(VoucherDialog, field('المبلغ')), '25');
    await chord(t);
    expect(find.byType(VoucherDialog), findsNothing);
    expect(result, true);
    expect(await rows(t, saved), hasLength(1));
    expect(text(t, within(InvoiceDialog, field('الكمية'))), '7');
    await close(t);
  });

  testWidgets('a saved document is never open twice', (t) async {
    await start(t);
    final id = (await t.runAsync(receipt))!;
    await open(t, () => showVoucherDialog(screen, 'receipt', editId: id));
    await open(t, () => showVoucherDialog(screen, 'receipt', editId: id));
    expect(find.byType(VoucherDialog), findsOneWidget);
    await close(t);
  });

  testWidgets('closing unsaved input asks, in that window only', (t) async {
    await start(t);
    await open(t, () => showInvoiceDialog(screen, 'sale'));
    await open(t, () => showVoucherDialog(screen, 'capital'));
    await t.enterText(within(VoucherDialog, field('المبلغ')), '25');
    await t.tap(find.byKey(const ValueKey('win-close-2')));
    await settle(t);
    expect(find.textContaining('توجد تعديلات غير محفوظة'), findsOneWidget);
    await t.tap(find.text('تأكيد'));
    await settle(t);
    expect(find.byType(VoucherDialog), findsNothing);
    expect(find.byType(InvoiceDialog), findsOneWidget);
    await close(t);
  });

  testWidgets('a minimised window keeps what was typed', (t) async {
    await start(t);
    await open(t, () => showVoucherDialog(screen, 'capital'));
    await t.enterText(field('المبلغ'), '25');
    await t.tap(find.byKey(const ValueKey('win-min-1')));
    await settle(t);
    expect(field('المبلغ'), findsNothing);
    await t.tap(find.byKey(const ValueKey('task-1')));
    await settle(t);
    expect(text(t, field('المبلغ')), '25');
    await close(t);
  });

  testWidgets('signing out closes every window', (t) async {
    await start(t);
    await open(t, () => showVoucherDialog(screen, 'capital'));
    container.read(sessionProvider.notifier).set(null);
    await settle(t);
    expect(find.byType(VoucherDialog), findsNothing);
    await close(t);
  });

  testWidgets('from the main program: forms, a statement and the keys', (
    t,
  ) async {
    await start(t, home: const Shell());
    await t.tap(find.byTooltip('كشف الحساب أو التقارير في نافذة'));
    await settle(t);
    await t.tap(find.text('كشف حساب بنافذة'));
    await settle(t);
    await t.tap(find.text('نقلة'));
    await settle(t);
    expect(find.byKey(const ValueKey('win-close-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('win-close-2')), findsOneWidget);
    // F3 while the keyboard is inside a window opens a receipt beside it
    await t.sendKeyEvent(LogicalKeyboardKey.f3);
    await settle(t);
    expect(find.byType(VoucherDialog), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  });
}
