// Entry by keyboard only: cash sales, the batch voucher and "save and new".
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'package:mizan/features/treasury/batch_voucher_dialog.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show settle, close;

Finder field(String start) => find.byWidgetPredicate(
  (w) => w is TextField && (w.decoration?.labelText ?? '').startsWith(start),
);

Future<void> open(
  WidgetTester t,
  Future<Object?> Function(BuildContext) dialog, {
  bool withCustomer = false,
}) async {
  t.view.physicalSize = const Size(1366, 768);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    await setup();
    // stock on hand, so a sale asks for no cost estimate
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '5', contact: supp));
  });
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
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => dialog(ctx),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await settle(t);
}

Future<void> chord(WidgetTester t, {bool shift = false}) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyEvent(LogicalKeyboardKey.keyS);
  if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await settle(t);
}

Future<void> pick(WidgetTester t, Finder f, String text) async {
  await t.tap(f);
  await t.enterText(f, text);
  await settle(t);
  await t.testTextInput.receiveAction(TextInputAction.next);
  await settle(t);
}

Future<List<Map<String, Object?>>> rows(WidgetTester t, String sql) async =>
    (await t.runAsync(() => sv.db.q(sql)))!;

Future<void> saleLine(WidgetTester t) async {
  await pick(t, field('المادة'), 'الرمل');
  await t.enterText(field('الكمية'), '3');
  await t.enterText(field('السعر'), '15');
  await settle(t);
}

const saved =
    "SELECT id FROM vouchers WHERE request_key LIKE 'v-%' OR request_key LIKE 'b-%'";
const posted =
    "SELECT paid, total, contact_id FROM invoices WHERE status='posted' AND doc_type='sale'";

void main() {
  testWidgets('a sale with no customer is cash without typing it', (t) async {
    await open(t, (c) => showInvoiceDialog(c, 'sale'));
    await saleLine(t);
    await chord(t);
    final r = await rows(t, posted);
    expect(r, hasLength(1));
    expect(r.first['paid'], r.first['total']);
    expect(r.first['contact_id'], isNull);
    await close(t);
  });

  testWidgets('a sale to a customer with nothing typed stays on credit', (
    t,
  ) async {
    await open(t, (c) => showInvoiceDialog(c, 'sale'));
    final name =
        (await rows(
              t,
              "SELECT name FROM contacts WHERE id=$cust",
            )).first['name']
            as String;
    await pick(t, field('الزبون'), name);
    await saleLine(t);
    await chord(t);
    final r = await rows(t, posted);
    expect(r.single['paid'], 0);
    await close(t);
  });

  testWidgets('a typed zero is not turned into cash', (t) async {
    await open(t, (c) => showInvoiceDialog(c, 'sale'));
    await saleLine(t);
    await t.enterText(field('المقبوض'), '0');
    await settle(t);
    await chord(t);
    expect(await rows(t, posted), isEmpty);
    await close(t);
  });

  testWidgets('save and new keeps the date and starts an empty sale', (
    t,
  ) async {
    await open(t, (c) => showInvoiceDialog(c, 'sale'));
    await t.enterText(field('التاريخ'), '2026-12-30');
    await saleLine(t);
    await chord(t, shift: true);
    expect(await rows(t, posted), hasLength(1));
    expect(find.textContaining('فاتورة مبيعات جديدة'), findsOneWidget);
    expect(
      t.widget<TextField>(field('التاريخ')).controller!.text,
      '2026-12-30',
    );
    expect(t.widget<TextField>(field('الكمية')).controller!.text, '');
    await close(t);
  });

  testWidgets('save and new keeps the voucher type and date', (t) async {
    await open(t, (c) => showVoucherDialog(c, 'capital'));
    await t.enterText(field('التاريخ'), '2026-12-30');
    await t.enterText(field('المبلغ'), '100');
    await settle(t);
    await chord(t, shift: true);
    expect(await rows(t, saved), hasLength(1));
    expect(find.text('إضافة رأس مال'), findsWidgets);
    expect(
      t.widget<TextField>(field('التاريخ')).controller!.text,
      '2026-12-30',
    );
    expect(t.widget<TextField>(field('المبلغ')).controller!.text, '');
    await close(t);
  });

  testWidgets('the batch voucher is entered and saved by keyboard', (t) async {
    await open(t, showBatchVoucherDialog);
    final types = await rows(
      t,
      'SELECT name FROM expense_types WHERE active=1 ORDER BY id LIMIT 1',
    );
    final name = types.first['name'] as String;
    final account = find.byKey(const ValueKey('batch-account-0'));
    final amounts = find.byKey(const ValueKey('batch-amount-0'));
    final note = find.byKey(const ValueKey('batch-desc-0'));
    Finder input(Finder f) =>
        find.descendant(of: f, matching: find.byType(TextField));
    await pick(t, input(account), name);
    await t.enterText(input(amounts), '25');
    await settle(t);
    // Enter on the last line's statement moves to a fresh line
    for (var i = 1; i < 3; i++) {
      await t.tap(input(find.byKey(ValueKey('batch-desc-$i'))));
      await settle(t);
    }
    await t.testTextInput.receiveAction(TextInputAction.next);
    await settle(t);
    final added = find.byKey(const ValueKey('batch-account-3'));
    expect(added, findsOneWidget);
    expect(
      t.widget<TextField>(input(added)).focusNode!.hasPrimaryFocus,
      isTrue,
    );
    expect(note, findsOneWidget);
    await chord(t);
    expect(await rows(t, saved), hasLength(1));
    await close(t);
  });
}
