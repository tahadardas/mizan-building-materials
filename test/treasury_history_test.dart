// Cancelling, back-dating and closing must leave the money as it really was.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';

import 'cheques_test.dart' show owing, received, debt;
import 'core_test.dart';

Future<int> receipt(String date, String amount, {int? rate}) =>
    sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: date,
        cashboxId: usdBox,
        contactId: cust,
        amount: d(amount),
        rate: rate ?? r1,
      ),
    );

Future<String> reversedOn(int voucher) async =>
    (await db.q1(
          "SELECT date FROM journal_entries WHERE source_type='voucher' AND source_id=? AND kind='reversal'",
          [voucher],
        ))!['date']
        as String;

final refused = throwsA(isA<AppException>());

void main() {
  setUp(setupDeleting);
  tearDown(() => db.close());

  test('a cancellation is dated today, a correction on its document', () async {
    await owing();
    final v = await receipt('2026-02-03', '50');
    await sv.treasury.cancel(v, 'x');
    expect(
      await reversedOn(v),
      DateTime.now().toIso8601String().substring(0, 10),
    );
    final w = await receipt('2026-02-03', '50');
    await sv.treasury.cancel(w, 'x', reverseDate: '2026-02-03');
    expect(await reversedOn(w), '2026-02-03');
  });

  test('a debt is not settled twice by back-dating', () async {
    await sv.accounting.setSetting('strict_limits', '1');
    await owing(); // 150
    await receipt('2026-02-10', '150');
    await expectLater(receipt('2026-02-05', '150'), refused);
    expect(await debt(), 0);
  });

  test('goods not paid for are not refunded in cash', () async {
    final s = await owing();
    final item = await id('SELECT id FROM invoice_items WHERE invoice_id=?', [
      s,
    ]);
    InvoiceInput back(String paid) => InvoiceInput(
      docType: 'sale_return',
      date: '2026-02-04',
      currency: 'USD',
      contactId: cust,
      originalInvoiceId: s,
      cashboxId: usdBox,
      paid: d(paid),
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('2'),
          unitPrice: d('15'),
          originalItemId: item,
        ),
      ],
    );
    await expectLater(sv.trading.saveAndPost(back('30')), refused);
    await sv.trading.saveAndPost(back('0'));
    expect(await debt(), d('120'));
  });

  test('openings stay out of a closed period', () async {
    await sv.accounting.setSetting('closed_through', '2026-01-31');
    await expectLater(
      sv.treasury.openContact(cust, {
        'USD': (rate: r1, receivable: d('10'), payable: 0),
      }, '2026-01-15'),
      refused,
    );
  });

  test('a cleared cheque is not pulled apart from the treasury', () async {
    await owing();
    final q = await received();
    await sv.cheques.clear(q, usdBox, '2026-03-01');
    final row = (await db.q1('SELECT * FROM cheques WHERE id=?', [q]))!;
    await expectLater(
      sv.treasury.cancel(row['voucher_id'] as int, 'x'),
      refused,
    );
    // taking back the collection makes it a waiting cheque again
    await sv.treasury.cancel(row['settle_voucher_id'] as int, 'x');
    expect((await sv.cheques.list()).single['state'], 'pending');
    await expectBalanced();
  });

  test('a cheque does not bounce before it was received', () async {
    await owing();
    final q = await received();
    await expectLater(sv.cheques.bounce(q, '2026-02-01'), refused);
  });

  test('a closed day of a cash box stays as counted', () async {
    await owing();
    final v = await receipt('2026-02-03', '50');
    await sv.treasury.closeCashbox('2026-02-05', usdBox, await cash(usdBox));
    await expectLater(receipt('2026-02-04', '10'), refused);
    // back-dating into the counted day is refused; cancelling today is not
    await expectLater(
      sv.treasury.cancel(v, 'x', reverseDate: '2026-02-03'),
      refused,
    );
    await expectLater(sv.treasury.delete(v), refused);
    await receipt('2026-02-06', '10');
    await sv.accounting.setSetting('allow_closed_day', '1');
    await receipt('2026-02-04', '10');
    await sv.treasury.cancel(v, 'x');
  });
}
