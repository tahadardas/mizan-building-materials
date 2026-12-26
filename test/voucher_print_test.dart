// The printed receipt / payment voucher.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';
import 'package:mizan/features/treasury/voucher_doc.dart';
import 'core_test.dart' hide main;
import 'fast_entry_test.dart' show open, field;
import 'ui_audit_test.dart' show settle, close;

Future<int> receipt() => sv.treasury.create(
  VoucherInput(
    type: 'receipt',
    date: '2026-02-01',
    cashboxId: usdBox,
    amount: d('125.50'),
    contactId: cust,
    prepayment: true,
    description: 'دفعة على الحساب',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a receipt prints its number, party, box, amount and signers', () async {
    await setup();
    final doc = await voucherDoc(sv, await receipt());
    expect(doc.title, startsWith('سند قبض رقم 2026-'));
    expect(doc.info.join(' '), contains('الزبون:'));
    expect(doc.info.join(' '), contains('الصندوق:'));
    expect(doc.rows.single, ['1', 'دفعة على الحساب', '125.50']);
    expect(doc.totals!.last, contains('125.50'));
    expect(doc.signatures, ['الدافع', 'أمين الصندوق', 'المدير']);
    expect((await ExportService.pdf(doc)).length, greaterThan(1000));
  });

  testWidgets('a saved voucher offers printing', (t) async {
    var id = 0;
    await open(t, (c) async {
      id = await receipt();
      if (!c.mounted) return false;
      return showVoucherDialog(c, 'receipt', editId: id);
    });
    await t.tap(find.text('طباعة (Ctrl+P)'));
    await settle(t);
    expect(find.textContaining('سند قبض رقم'), findsOneWidget);
    await close(t);
  });

  testWidgets('a new voucher can be saved and printed at once', (t) async {
    await open(t, (c) => showVoucherDialog(c, 'capital'));
    await t.enterText(field('المبلغ (USD)'), '40');
    await t.enterText(field('البيان'), 'دفعة رأس مال');
    await t.tap(find.text('حفظ وطباعة'));
    await settle(t);
    expect(find.textContaining(' رقم '), findsOneWidget);
    await close(t);
  });
}
