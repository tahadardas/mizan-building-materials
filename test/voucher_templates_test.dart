// Ready-made vouchers: save the current fields under a name, pick it next time.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/templates.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';
import 'core_test.dart' hide main;
import 'fast_entry_test.dart' show open, field;
import 'ui_audit_test.dart' show settle, close;

void main() {
  test('a template is kept, replaced by name and removed', () async {
    await setup();
    final t = Templates.vouchers(sv.accounting);
    await t.save('مازوت التريلا', {'type': 'expense', 'desc': 'قديم'});
    await t.save('مازوت التريلا', {'type': 'expense', 'desc': 'مازوت'});
    expect((await t.list()).single['desc'], 'مازوت');
    await t.remove('مازوت التريلا');
    expect(await t.list(), isEmpty);
  });

  testWidgets('saving a template and picking it fills the voucher', (t) async {
    await open(t, (c) => showVoucherDialog(c, 'expense'));
    await t.enterText(field('البيان'), 'مازوت التريلا');
    await t.tap(find.text('حفظ كنمط'));
    await settle(t);
    await t.enterText(field('اسم النمط'), 'مازوت');
    await t.tap(find.text('حفظ النمط'));
    await settle(t);

    await t.enterText(field('البيان'), 'شيء آخر');
    await t.tap(find.widgetWithText(InputChip, 'مازوت'));
    await settle(t);
    expect(
      t.widget<TextField>(field('البيان')).controller!.text,
      'مازوت التريلا',
    );
    await close(t);
  });
}
