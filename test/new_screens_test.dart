// Every new tab and form opens without an error.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/widgets/attachments_dialog.dart';
import 'package:mizan/features/equipment/depreciation_tab.dart';
import 'package:mizan/features/treasury/cheques_tab.dart';
import 'fast_entry_test.dart' show open;
import 'ui_audit_test.dart' show settle, close;

Future<void> tab(WidgetTester t, Widget w, String button, String title) async {
  await open(
    t,
    (c) => showDialog<void>(
      context: c,
      builder: (_) =>
          Dialog(child: SizedBox(width: 1100, height: 600, child: w)),
    ),
  );
  await t.tap(find.text(button));
  await settle(t);
  expect(find.text(title), findsWidgets);
  expect(t.takeException(), isNull);
  await close(t);
}

void main() {
  testWidgets('cheques: the form of a received cheque', (t) async {
    await tab(t, const ChequesTab(), 'شيك من زبون', 'تاريخ الاستحقاق');
  });

  testWidgets('cheques: the form of our own cheque', (t) async {
    await tab(t, const ChequesTab(), 'شيك لمورد', 'تاريخ الاستحقاق');
  });

  testWidgets('depreciation: the schedule form', (t) async {
    await tab(
      t,
      const DepreciationTab(),
      'جدول إهلاك لآلية',
      'العمر الإنتاجي بالسنوات',
    );
  });

  testWidgets('attachments of a document', (t) async {
    await open(
      t,
      (c) => showAttachments(
        c,
        kind: 'voucher:receipt',
        ref: '2026-1',
        title: 'السند 2026-1',
        canChange: true,
      ),
    );
    expect(find.text('لا مرفقات بعد'), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  });
}
