// What makes a paper official: a code on it that can be read and checked.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/printing/issue_service.dart';
import 'package:mizan/core/printing/template.dart';
import 'package:mizan/core/printing/template_builtins.dart';
import 'package:mizan/features/sales/invoice_doc.dart';

import 'core_test.dart' hide main;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every built-in template can carry the code', () {
    for (final b in builtinTemplates) {
      expect(officialProblem(b.build()), isNull, reason: b.name);
    }
    final t = builtinTemplates.first.build();
    final qr = t.elements.firstWhere((e) => e.type == ElementType.qr);
    qr.x = t.width;
    expect(officialProblem(t), contains('خارج'));
    qr.x = 0;
    qr.hidden = true;
    expect(officialProblem(t), contains('QR'));
  });

  test('a rename is not an edit; another product is', () async {
    await setup();
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '10', paid: '1000'));
    final id = await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('2'), unitPrice: d('15')),
      ], paid: '30'),
    );
    expect(await sv.issues.sealPosted(id), isTrue);
    final doc = await invoiceDoc(sv, id);
    final qr = (await sv.issues.seal(doc.seal!))['document.qr']!;

    await db.upd("UPDATE products SET name='رمل مغسول' WHERE id=?", [sand]);
    await db.upd("UPDATE contacts SET name='اسم جديد' WHERE id=?", [cust]);
    expect((await sv.issues.verify(qr)).status, VerifyStatus.valid);
    final again = await sv.issues.seal((await invoiceDoc(sv, id)).seal!);
    expect(again['document.qr'], qr);

    await db.upd('UPDATE invoice_items SET product_id=? WHERE invoice_id=?', [
      gravel,
      id,
    ]);
    expect((await sv.issues.verify(qr)).status, VerifyStatus.superseded);

    // the purchase 2026-1, the sale 2026-1 and a statement 2026-1: all offered
    final number = doc.seal!.number;
    await sv.issues.seal((
      type: 'statement',
      ref: 'x',
      number: number,
      year: doc.seal!.year,
      body: {
        'party': 'اسم جديد',
        'cur': 'USD',
        'from': '2026-01-01',
        'to': '2026-12-31',
        'headers': <String>[],
        'rows': <List<String>>[],
        'closing': '0',
      },
    ));
    final found = await sv.issues.matches(number);
    expect(found.map((m) => m.type).toSet(), {'purchase', 'sale', 'statement'});
  });
}
