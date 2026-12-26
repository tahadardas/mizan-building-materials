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
  Future<void> Function()? seed,
}) async {
  t.view.physicalSize = const Size(1366, 768);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    await setup();
    // stock on hand, so a sale asks for no cost estimate
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '5', contact: supp));
    await seed?.call();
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

  testWidgets('save and new keeps the box, the rate and the account', (
    t,
  ) async {
    await open(
      t,
      (c) => showVoucherDialog(c, 'receipt'),
      // a second pound box: the first one of the list is not what was used
      seed: () => db.ins(
        "INSERT INTO cashboxes(name,currency_code) VALUES('صندوق المحل','SYP')",
      ),
    );
    await t.tap(find.byType(DropdownButtonFormField<Object?>).at(1));
    await settle(t);
    await t.tap(find.textContaining('صندوق المحل').last);
    await settle(t);
    await t.enterText(field('سعر الصرف'), '12345');
    final name =
        (await rows(
              t,
              "SELECT name FROM contacts WHERE id=$cust",
            )).first['name']
            as String;
    await pick(t, field('الزبون'), name);
    await t.ensureVisible(find.textContaining('دفعة مقدمة على حساب'));
    await t.tap(find.textContaining('دفعة مقدمة على حساب'));
    // a pound debt, paid in pounds
    await t.tap(
      find.ancestor(
        of: find.text('عملة الدين المسدّد'),
        matching: find.byType(DropdownButtonFormField<Object?>),
      ),
    );
    await settle(t);
    await t.tap(find.text('SYP').last);
    await settle(t);
    await t.enterText(field('المبلغ'), '50000');
    await t.enterText(field('البيان'), 'دفعة أولى');
    await settle(t);
    await chord(t, shift: true);
    // only the amount and the statement are typed again
    String text(String f) => t.widget<TextField>(field(f)).controller!.text;
    expect(text('المبلغ'), '');
    expect(text('البيان'), '');
    expect(text('سعر الصرف').replaceAll(',', ''), '12345');
    expect(text('الزبون'), name);
    await t.enterText(field('المبلغ'), '25000');
    await t.enterText(field('البيان'), 'دفعة ثانية');
    await settle(t);
    await chord(t);
    final v = await rows(
      t,
      "SELECT c.name box, v.rate, v.contact_id FROM vouchers v JOIN cashboxes c ON c.id=v.cashbox_id WHERE v.request_key LIKE 'v-%' ORDER BY v.id",
    );
    expect(v, hasLength(2));
    expect(v.last, v.first);
    expect(v.last['box'], 'صندوق المحل');
    await close(t);
  });

  testWidgets('save and new keeps the currency, rate and box of a sale', (
    t,
  ) async {
    await open(
      t,
      (c) => showInvoiceDialog(c, 'sale'),
      seed: () => db.ins(
        "INSERT INTO cashboxes(name,currency_code) VALUES('صندوق المحل','SYP')",
      ),
    );
    Future<void> choose(String label, String item) async {
      await t.tap(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(DropdownButtonFormField<Object?>),
        ),
      );
      await settle(t);
      await t.tap(find.textContaining(item).last);
      await settle(t);
    }

    await choose('العملة', 'SYP');
    await t.enterText(field('سعر الصرف'), '12345');
    await choose('الصندوق', 'صندوق المحل');
    await saleLine(t);
    await chord(t, shift: true);
    expect(await rows(t, posted), hasLength(1));
    expect(
      t
          .widget<TextField>(field('سعر الصرف'))
          .controller!
          .text
          .replaceAll(',', ''),
      '12345',
    );
    await saleLine(t);
    await chord(t);
    final r = await rows(
      t,
      "SELECT i.currency_code, i.rate, c.name box FROM invoices i LEFT JOIN cashboxes c ON c.id=i.cashbox_id WHERE i.doc_type='sale' ORDER BY i.id",
    );
    expect(r, hasLength(2));
    expect(r.last, r.first);
    expect(r.last['box'], 'صندوق المحل');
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

  testWidgets('F4 brings the field above down, machine included', (t) async {
    await open(t, showBatchVoucherDialog);
    Finder input(String key) => find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(TextField),
    );
    await t.enterText(input('batch-amount-0'), '25');
    await t.enterText(input('batch-desc-0'), 'زيت');
    await settle(t);
    for (final field in ['amount', 'desc']) {
      await t.tap(input('batch-$field-1'));
      await settle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f4);
      await settle(t);
    }
    String text(String key) =>
        t.widget<TextField>(input(key)).controller!.text;
    expect(text('batch-amount-1'), '25');
    expect(text('batch-desc-1'), 'زيت');
    expect(input('batch-equipment-0'), findsOneWidget);
    await close(t);
  });
}
