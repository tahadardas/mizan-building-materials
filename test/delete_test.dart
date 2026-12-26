// Deleting a voucher or an invoice: the balances go back, nothing of it stays
// in the lists or the ledger, and it is recorded in the recycle bin.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/settings/recycle_bin.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show pumpShell, settle, close;

Future<void> sound() async {
  final bad = (await sv.integrity.run()).where((x) => !x.ok);
  expect(bad.map((x) => '${x.title}: ${x.details}'), isEmpty);
}

Future<int> bal(String code) => id(
  "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='$code'",
);

Future<void> gone(String source, String table, int doc) async {
  expect(
    await id(
      "SELECT COUNT(*) FROM journal_entries WHERE source_type='$source' AND source_id=$doc",
    ),
    0,
  );
  expect(await id('SELECT COUNT(*) FROM $table WHERE id=$doc AND number>0'), 0);
  expect(
    await id(
      "SELECT COUNT(*) FROM audit_logs WHERE act='delete' AND entity='$source' AND entity_id='$doc'",
    ),
    1,
  );
}

InvoiceInput sell(String qty, String date) => InvoiceInput(
  docType: 'sale',
  date: date,
  currency: 'USD',
  rate: r1,
  contactId: cust,
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('12')),
  ],
);

void main() {
  group('books', () {
    setUp(setupDeleting);
    tearDown(() => db.close());

    Future<int> buy() => sv.trading.saveAndPost(
      purchase(sand, m3, '20', '5', paid: '40', contact: supp),
    );

    test('a voucher', () async {
      final cash = await bal('1010');
      final a = await sv.treasury.create(
        VoucherInput(
          type: 'drawing',
          date: '2026-02-03',
          cashboxId: usdBox,
          amount: d('25'),
          rate: r1,
        ),
      );
      await sv.treasury.delete(a);
      expect(await bal('1010'), cash);
      await gone('voucher', 'vouchers', a);
      await expectLater(sv.treasury.delete(a), throwsA(anything));
      await sound();
    });

    test('an old sale, later sales standing', () async {
      await buy();
      final a = await sv.trading.saveAndPost(sell('2', '2026-02-02'));
      await sv.trading.saveAndPost(sell('3', '2026-02-05'));
      await sv.trading.delete(a);
      expect(await stock(sand), d('17'));
      expect(await bal('1200'), d('36'));
      expect(await bal('5100'), d('15'));
      await gone('invoice', 'invoices', a);
      await sound();
    });

    test('a purchase nothing rests on, with its cash', () async {
      final cash = await bal('1010');
      final a = await buy();
      await sv.trading.delete(a);
      expect(await stock(sand), 0);
      expect(await bal('1010'), cash);
      expect(await bal('2100'), 0);
      await gone('invoice', 'invoices', a);
      await sound();
    });

    test('a purchase sold from: allowed while other stock covers it', () async {
      final a = await buy();
      await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'purchase',
          date: '2026-02-01',
          currency: 'USD',
          rate: r1,
          contactId: supp,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('10'),
              unitPrice: d('7'),
            ),
          ],
        ),
      );
      await sv.trading.saveAndPost(sell('4', '2026-02-05'));
      await sv.trading.delete(a);
      expect(await stock(sand), d('6'));
      expect(await bal('5100'), d('28'));
      await gone('invoice', 'invoices', a);
      await sound();
    });

    test('a purchase whose goods are all gone is refused untouched', () async {
      final a = await buy();
      await sv.trading.saveAndPost(sell('4', '2026-02-05'));
      await expectLater(
        sv.trading.delete(a),
        throwsA(predicate((e) => '$e'.contains('لا يمكن حذف'))),
      );
      expect(await stock(sand), d('16'));
      await sound();
    });

    test('a return, and what was deleted is in the bin', () async {
      await buy();
      final a = await sv.trading.saveAndPost(sell('2', '2026-02-02'));
      final line = await id('SELECT id FROM invoice_items WHERE invoice_id=$a');
      final back = await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale_return',
          date: '2026-02-03',
          currency: 'USD',
          rate: r1,
          contactId: cust,
          originalInvoiceId: a,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('1'),
              unitPrice: d('12'),
              originalItemId: line,
            ),
          ],
        ),
      );
      await expectLater(sv.trading.delete(a), throwsA(anything));
      await sv.trading.delete(back);
      await sv.trading.delete(a);
      expect(await stock(sand), d('20'));
      expect(await bal('1200'), 0);
      final bin = await deletedDocuments(sv);
      // oldest first: the return was deleted before its sale
      expect(bin.map((r) => r['kind']), ['مرتجع مبيعات', 'فاتورة مبيعات']);
      expect(bin.last['amount'], '24.00 USD');
      await sound();
    });
  });

  testWidgets('a purchase row deletes, and shows up in the bin', (t) async {
    final c = await pumpShell(t);
    await t.runAsync(
      () => sv.accounting.setSetting('allow_delete_posted', '1'),
    );
    final today = DateTime.now().toIso8601String().substring(0, 10);
    await t.runAsync(
      () => sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'purchase',
          date: today,
          currency: 'USD',
          rate: r1,
          contactId: supp,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('20'),
              unitPrice: d('5'),
            ),
          ],
        ),
      ),
    );
    c.read(navProvider.notifier).go(Sec.purchases);
    await settle(t);
    await t.tap(find.text('\u2066$today\u2069'), buttons: kSecondaryButton);
    await settle(t);
    await t.tap(find.text('حذف'));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'حذف'));
    await settle(t);
    expect(find.textContaining('لا فواتير بين'), findsOneWidget);
    await t.runAsync(() async {
      expect(await stock(sand), 0);
      expect((await deletedDocuments(sv)).length, 1);
    });
    expect(t.takeException(), isNull);
    await close(t);
  });
}
