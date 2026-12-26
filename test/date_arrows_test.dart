// Arrows move dates, and an edit window says in red that it is one.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/widgets/fields.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';
import 'fast_entry_test.dart' show open;
import 'ui_audit_test.dart' show close;
import 'voucher_print_test.dart' show receipt;

void main() {
  testWidgets('up and down move days, right and left move months', (t) async {
    final ctl = TextEditingController(text: '2026-01-31');
    var changes = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DateF(ctl, 'التاريخ', onChanged: () => changes++)),
      ),
    );
    await t.tap(find.byType(TextField));
    await t.pump();
    Future<String> press(LogicalKeyboardKey k) async {
      await t.pump();
      await t.sendKeyEvent(k);
      await t.pump();
      return ctl.text;
    }

    expect(await press(LogicalKeyboardKey.arrowUp), '2026-02-01');
    expect(await press(LogicalKeyboardKey.arrowDown), '2026-01-31');
    // a shorter month keeps to its last day
    expect(await press(LogicalKeyboardKey.arrowRight), '2026-02-28');
    expect(await press(LogicalKeyboardKey.arrowLeft), '2026-01-28');
    expect(changes, 4);

    // a date half typed is left to the typist
    ctl.text = '2026-0';
    expect(await press(LogicalKeyboardKey.arrowUp), '2026-0');
  });

  testWidgets('an edit window says so in red, a new one does not', (t) async {
    await open(t, (c) async {
      final id = await receipt();
      if (!c.mounted) return false;
      return showVoucherDialog(c, 'receipt', editId: id);
    });
    expect(find.byType(EditBanner), findsOneWidget);
    await close(t);

    await open(t, (c) => showVoucherDialog(c, 'receipt'));
    expect(find.byType(EditBanner), findsNothing);
    await close(t);
  });
}
