import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  Future<int> bal(String c) async =>
      (await db.q1(
            'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
            [c],
          ))!['b']
          as int;

  Future<(int, int)> soldTen() async {
    await sv.trading.saveAndPost(purchase(sand, m3, '30', '5', paid: '150'));
    final inv = await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: '2026-02-02',
        currency: 'USD',
        cashboxId: usdBox,
        paid: d('90'),
        discount: d('10'),
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('10'),
            unitPrice: d('10'),
          ),
        ],
      ),
    );
    final item =
        (await db.q1('SELECT id FROM invoice_items WHERE invoice_id=?', [
              inv,
            ]))!['id']
            as int;
    return (inv, item);
  }

  InvoiceInput ret(
    int inv,
    int item,
    String qty, {
    String date = '2026-02-03',
    String paid = '0',
  }) => InvoiceInput(
    docType: 'sale_return',
    date: date,
    currency: 'USD',
    cashboxId: usdBox,
    paid: d(paid),
    originalInvoiceId: inv,
    items: [
      ItemInput(
        productId: sand,
        unitId: m3,
        qty: d(qty),
        unitPrice: d('10'),
        originalItemId: item,
      ),
    ],
  );

  test(
    'returns never exceed the original: several drafts, re-checked at posting',
    () async {
      final (inv, item) = await soldTen();
      final d1 = await sv.trading.saveDraft(ret(inv, item, '6', paid: '54'));
      final d2 = await sv.trading.saveDraft(
        ret(inv, item, '6', paid: '54'),
      ); // each draft alone is valid
      await sv.trading.postDraft(d1);
      await expectLater(
        () => sv.trading.postDraft(d2),
        throwsA(isA<AppException>()),
      );
      await sv.trading.saveAndPost(ret(inv, item, '4', paid: '36'));
      expect(await stock(sand), d('30'));
      // returned value + cost add up exactly to the original: revenue net of discount 90, cost 50
      final r = (await sv.profit.byProduct(
        from: '2026-01-01',
        to: '2026-12-31',
        productId: sand,
      ));
      expect(r.isEmpty || r.first['rev'] == 0, true);
      expect(await bal('5100'), 0);
      await expectBalanced();
    },
  );

  test('two lines returning the same original item in one document', () async {
    final (inv, item) = await soldTen();
    final two = InvoiceInput(
      docType: 'sale_return',
      date: '2026-02-03',
      currency: 'USD',
      cashboxId: usdBox,
      paid: d('0'),
      originalInvoiceId: inv,
      items: [
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('6'),
          unitPrice: d('10'),
          originalItemId: item,
        ),
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('6'),
          unitPrice: d('10'),
          originalItemId: item,
        ),
      ],
    );
    await expectLater(
      () => sv.trading.saveAndPost(two),
      throwsA(isA<AppException>()),
    );
  });

  test(
    'updateDraft keeps the number; correctPosted edits the same document',
    () async {
      await sv.trading.saveAndPost(purchase(sand, m3, '30', '5', paid: '150'));
      final draft = await sv.trading.saveDraft(
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('5'),
            unitPrice: d('9'),
          ),
        ], paid: '45'),
      );
      final no = (await db.q1('SELECT number FROM invoices WHERE id=?', [
        draft,
      ]))!['number'];
      final nid = await sv.trading.updateDraft(
        draft,
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('6'),
            unitPrice: d('9'),
          ),
        ], paid: '54'),
      );
      expect(
        (await db.q1('SELECT number,status,total FROM invoices WHERE id=?', [
          nid,
        ]))!['number'],
        no,
      );
      await sv.trading.postDraft(nid);
      expect(await stock(sand), d('24'));
      final fixedId = await sv.trading.correctPosted(
        nid,
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('8'),
            unitPrice: d('9'),
          ),
        ], paid: '72'),
        'خطأ كمية',
      );
      expect(await stock(sand), d('22'));
      // the edited invoice is the same document: same number, nothing
      // cancelled beside it
      expect(
        (await db.q1('SELECT number,status FROM invoices WHERE id=?', [
          fixedId,
        ]))!,
        {'number': no, 'status': 'posted'},
      );
      expect(
        (await db.q(
          "SELECT id FROM invoices WHERE doc_type='sale' AND number>0",
        )).length,
        1,
      );
      await expectBalanced();
    },
  );

  test('period close refuses drafts and is monotonic', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '30', '5', paid: '150'));
    final draft = await sv.trading.saveDraft(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('9')),
      ], paid: '9'),
    );
    await expectLater(
      () => sv.accounting.closePeriod('2026-12-31'),
      throwsA(isA<AppException>()),
    );
    await sv.trading.cancel(draft, 'x');
    await sv.accounting.closePeriod('2026-01-31');
    await expectLater(
      () => sv.accounting.closePeriod('2026-01-15'),
      throwsA(isA<AppException>()),
    );
  });

  test('C09/C10 B11: shareOut is exact, non-negative and deterministic', () {
    for (final (total, w) in [
      (100, [1, 1, 1]),
      (1, [5, 0, 0]),
      (7, [0, 0, 0]),
      (10, [3, 3, 3, 1]),
      (0, [4, 6]),
      (999999, [123, 456, 789, 1]),
    ]) {
      final r = TradingService.shareOut(total, w);
      expect(r.fold<int>(0, (a, b) => a + b), total, reason: '$total $w');
      expect(r.every((x) => x >= 0), isTrue, reason: '$total $w');
      expect(TradingService.shareOut(total, w), r);
    }
    // a zero-weight line never receives anything while others have weight
    expect(TradingService.shareOut(100, [0, 5, 5])[0], 0);
  });

  test(
    'D07/D08: same requestKey + different notes/allocMethod is rejected; identical retry is idempotent',
    () async {
      InvoiceInput mk({String? notes, String alloc = 'value'}) => InvoiceInput(
        docType: 'purchase',
        date: '2026-02-01',
        currency: 'USD',
        cashboxId: usdBox,
        paid: d('50'),
        notes: notes,
        allocMethod: alloc,
        requestKey: 'k-1',
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('10'),
            unitPrice: d('5'),
          ),
        ],
      );
      final a = await sv.trading.saveAndPost(mk());
      expect(await sv.trading.saveAndPost(mk()), a);
      await expectLater(
        () => sv.trading.saveAndPost(mk(notes: 'x')),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        () => sv.trading.saveAndPost(mk(alloc: 'qty')),
        throwsA(isA<AppException>()),
      );
      expect(
        await sv.db.scalarInt(
          "SELECT COUNT(*) FROM invoices WHERE doc_type='purchase'",
        ),
        1,
      );
    },
  );

  test(
    'D01-D04 C07: three partial returns of one item sum exactly to the original',
    () async {
      await sv.trading.saveAndPost(purchase(sand, m3, '30', '5', paid: '150'));
      final inv = await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: '2026-02-02',
          currency: 'USD',
          cashboxId: usdBox,
          paid: d('29'),
          contactId: cust,
          discount: d('1'),
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('3'),
              unitPrice: d('10'),
            ),
          ],
        ),
      );
      await sv.treasury.create(
        VoucherInput(
          type: 'capital',
          date: '2026-02-02',
          cashboxId: usdBox,
          amount: d('100'),
        ),
      );
      final item =
          (await db.q1('SELECT id FROM invoice_items WHERE invoice_id=?', [
                inv,
              ]))!['id']
              as int;
      InvoiceInput r(String paid) => InvoiceInput(
        docType: 'sale_return',
        date: '2026-02-03',
        currency: 'USD',
        cashboxId: usdBox,
        paid: d(paid),
        originalInvoiceId: inv,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('1'),
            unitPrice: d('10'),
            originalItemId: item,
          ),
        ],
      );
      final a = await sv.trading.saveDraft(r('0'));
      final b = await sv.trading.saveDraft(r('0'));
      final c = await sv.trading.saveDraft(r('0'));
      await sv.trading.postDraft(a);
      await sv.trading.postDraft(b);
      await sv.trading.postDraft(c);
      final sums = await db.q1(
        "SELECT SUM(ii.alloc_discount) d, SUM(ii.line_total) l FROM invoice_items ii JOIN invoices v ON v.id=ii.invoice_id WHERE ii.original_item_id=? AND v.status='posted'",
        [item],
      );
      expect(sums!['d'], d('1'));
      expect(sums['l'], d('30'));
      // a fourth return exceeds the original
      await expectLater(
        () => sv.trading.saveAndPost(r('0')),
        throwsA(isA<AppException>()),
      );
      await expectBalanced();
    },
  );
}
