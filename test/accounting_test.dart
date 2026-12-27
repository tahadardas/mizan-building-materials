import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/widgets/common.dart' show fmtMoney;
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'core_test.dart' hide main;

// an account with its sub-accounts of the chart
Future<int> bal(String code) async =>
    (await db.q1(
          'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE substr(a.code,1,4)=?',
          [code],
        ))!['b']
        as int;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  // ignore: unused_element
  Future<void> exch({
    required String syp,
    required String rate,
    String date = '2026-03-01',
  }) => sv.treasury.create(
    VoucherInput(
      type: 'exchange',
      date: date,
      cashboxId: sypBox,
      amount: d(syp),
      rate: Fx.parse(rate, Fx.rScale),
      toCashboxId: usdBox,
      toAmount: d('0'),
      toRate: r1,
    ),
  );

  test('exchange: USD out, SYP in at a loss / gain / none', () async {
    // 100 USD -> SYP worth 95 USD at today's rate: loss 5
    await sv.treasury.create(
      VoucherInput(
        type: 'exchange',
        date: '2026-03-01',
        cashboxId: usdBox,
        amount: d('100'),
        rate: r1,
        toCashboxId: sypBox,
        toAmount: d('950000'),
        toRate: Fx.parse('0.0001', Fx.rScale),
      ),
    );
    expect(await bal('5500'), d('5')); // debit balance = loss
    await expectBalanced();
    // 100 USD -> SYP worth 105: gain 5 (net 0 now)
    await sv.treasury.create(
      VoucherInput(
        type: 'exchange',
        date: '2026-03-02',
        cashboxId: usdBox,
        amount: d('100'),
        rate: r1,
        toCashboxId: sypBox,
        toAmount: d('1050000'),
        toRate: Fx.parse('0.0001', Fx.rScale),
      ),
    );
    expect(await bal('5500'), 0);
    // no difference
    await sv.treasury.create(
      VoucherInput(
        type: 'exchange',
        date: '2026-03-03',
        cashboxId: usdBox,
        amount: d('100'),
        rate: r1,
        toCashboxId: sypBox,
        toAmount: d('1000000'),
        toRate: Fx.parse('0.0001', Fx.rScale),
      ),
    );
    expect(await bal('5500'), 0);
    await expectBalanced();
  });

  test('exchange back: SYP out at book value, USD in', () async {
    await sv.treasury.create(
      VoucherInput(
        type: 'exchange',
        date: '2026-03-01',
        cashboxId: usdBox,
        amount: d('100'),
        rate: r1,
        toCashboxId: sypBox,
        toAmount: d('1000000'),
        toRate: Fx.parse('0.0001', Fx.rScale),
      ),
    );
    // sell all SYP back for 90 USD: book value of the SYP is 100 -> loss 10
    await sv.treasury.create(
      VoucherInput(
        type: 'exchange',
        date: '2026-03-02',
        cashboxId: sypBox,
        amount: d('1000000'),
        rate: Fx.parse('0.00009', Fx.rScale),
        toCashboxId: usdBox,
        toAmount: d('90'),
        toRate: r1,
      ),
    );
    expect(await bal('5500'), d('10'));
    // the SYP box is empty in BOTH original and base value
    final r = await db.q1(
      'SELECT COALESCE(SUM(debit_orig-credit_orig),0) o, COALESCE(SUM(debit_base-credit_base),0) b FROM journal_lines WHERE cashbox_id=?',
      [sypBox],
    );
    expect(r!['o'], 0);
    expect(r['b'], 0);
    await expectBalanced();
  });

  test(
    'cash closing uses the balance as of the closing date; no double closing',
    () async {
      await sv.treasury.create(
        VoucherInput(
          type: 'receipt',
          date: '2026-03-01',
          cashboxId: usdBox,
          amount: d('100'),
          rate: r1,
          contactId: cust,
          prepayment: true,
        ),
      );
      await sv.treasury.create(
        VoucherInput(
          type: 'expense',
          date: '2026-03-05',
          cashboxId: usdBox,
          amount: d('30'),
          rate: r1,
          expenseTypeId: await id('SELECT id FROM expense_types LIMIT 1'),
        ),
      );
      final before = await sv.accounting.cashboxBalance(
        usdBox,
        asOf: '2026-03-02',
      );
      final cid = await sv.treasury.closeCashbox(
        '2026-03-02',
        usdBox,
        before - d('5'),
        reason: 'عجز',
      );
      final c = await db.q1('SELECT * FROM cash_closings WHERE id=?', [cid]);
      expect(c!['book_balance'], before);
      expect(c['diff'], -d('5'));
      expect(c['adjustment_voucher_id'], isNotNull);
      await expectLater(
        () => sv.treasury.closeCashbox('2026-03-02', usdBox, before),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        () => sv.treasury.closeCashbox('2026-03-03', usdBox, before - d('1')),
        throwsA(isA<AppException>()),
      ); // reason required
      await sv.treasury.cancelClosing(cid, 'خطأ عد');
      await sv.treasury.closeCashbox(
        '2026-03-02',
        usdBox,
        before - d('5'),
        reason: 'عجز',
      );
      expect(
        await sv.accounting.cashboxBalance(usdBox, asOf: '2026-03-02'),
        before - d('5'),
      ); // adjustment counted once
      await expectBalanced();
    },
  );

  test(
    'voucher requestKey: same data returns same id, different data refused',
    () async {
      VoucherInput v(String amt) => VoucherInput(
        type: 'receipt',
        date: '2026-03-01',
        cashboxId: usdBox,
        amount: d(amt),
        rate: r1,
        contactId: cust,
        prepayment: true,
        requestKey: 'rk1',
      );
      final a = await sv.treasury.create(v('10'));
      expect(await sv.treasury.create(v('10')), a);
      await expectLater(
        () => sv.treasury.create(v('11')),
        throwsA(isA<AppException>()),
      );
      expect(
        await db.scalarInt(
          "SELECT COUNT(*) FROM vouchers WHERE request_key='rk1'",
        ),
        1,
      );
    },
  );

  test('batch voucher is atomic: one bad line saves nothing', () async {
    final et = await id('SELECT id FROM expense_types LIMIT 1');
    VoucherInput line(String amt, {String key = ''}) => VoucherInput(
      type: 'expense',
      date: '2026-03-01',
      cashboxId: usdBox,
      amount: d(amt),
      expenseTypeId: et,
      requestKey: key.isEmpty ? null : key,
    );
    await sv.treasury.openCashbox(usdBox, d('100'), r1, '2026-01-01');
    final before = await db.scalarInt('SELECT COUNT(*) FROM vouchers');
    await expectLater(
      () => sv.treasury.createBatch([line('5'), line('0')]),
      throwsA(isA<AppException>()),
    );
    expect(await db.scalarInt('SELECT COUNT(*) FROM vouchers'), before);
    final ids = await sv.treasury.createBatch([
      line('5', key: 'bk-0'),
      line('7', key: 'bk-1'),
    ]);
    expect(ids.length, 2);
    await expectBalanced();
  });

  Future<int> boxBook(int box) async =>
      (await db.q1(
            'SELECT COALESCE(SUM(debit_base-credit_base),0) b FROM journal_lines WHERE cashbox_id=?',
            [box],
          ))!['b']
          as int;

  test(
    'B01 B06: paying out a whole foreign box books the carrying value, diff to 5500',
    () async {
      await sv.treasury.create(
        VoucherInput(
          type: 'capital',
          date: '2026-03-01',
          cashboxId: sypBox,
          amount: d('1000000'),
          rate: Fx.parse('0.0001', Fx.rScale),
        ),
      );
      expect(await boxBook(sypBox), d('100'));
      final et = await id('SELECT id FROM expense_types LIMIT 1');
      await sv.treasury.create(
        VoucherInput(
          type: 'expense',
          date: '2026-03-05',
          cashboxId: sypBox,
          amount: d('1000000'),
          rate: Fx.parse('0.00008', Fx.rScale),
          expenseTypeId: et,
        ),
      );
      expect(await sv.accounting.cashboxBalance(sypBox), 0);
      expect(await boxBook(sypBox), 0);
      expect(await bal('5500'), d('20'));
      expect(await bal('5400'), d('80'));
      await expectBalanced();
    },
  );

  test('B04: same-currency transfer moves book value, no gain/loss', () async {
    final box2 = await db.ins(
      "INSERT INTO cashboxes(name,currency_code,opening_balance) VALUES('صندوق ليرة 2','SYP',0)",
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'capital',
        date: '2026-03-01',
        cashboxId: sypBox,
        amount: d('1000000'),
        rate: Fx.parse('0.0001', Fx.rScale),
      ),
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'transfer',
        date: '2026-03-02',
        cashboxId: sypBox,
        amount: d('400000'),
        rate: Fx.parse('0.00005', Fx.rScale),
        toCashboxId: box2,
      ),
    );
    expect(await boxBook(sypBox), d('60'));
    expect(await boxBook(box2), d('40'));
    expect(await bal('5500'), 0);
    await expectBalanced();
  });

  test(
    'A.B08 B07: cancel a back-dated closing and re-close it: adjustment counted once',
    () async {
      await sv.treasury.create(
        VoucherInput(
          type: 'capital',
          date: '2026-03-01',
          cashboxId: usdBox,
          amount: d('100'),
        ),
      );
      final c1 = await sv.treasury.closeCashbox(
        '2026-03-02',
        usdBox,
        d('10100') - d('1') + d('1') - d('0'),
        reason: 'فرق',
      );
      final bookBefore = await sv.accounting.cashboxBalance(
        usdBox,
        asOf: '2026-03-02',
      );
      await sv.treasury.cancelClosing(c1, 'خطأ');
      final restored = await sv.accounting.cashboxBalance(
        usdBox,
        asOf: '2026-03-02',
      );
      expect(restored, d('10100'));
      expect(bookBefore, d('10100'));
      final c2 = await sv.treasury.closeCashbox(
        '2026-03-02',
        usdBox,
        d('10050'),
        reason: 'فرق',
      );
      expect(c2, c1);
      final row = (await db.q1('SELECT * FROM cash_closings WHERE id=?', [
        c2,
      ]))!;
      expect(row['book_balance'], d('10100'));
      expect(row['diff'], -d('50'));
      expect(
        await sv.accounting.cashboxBalance(usdBox, asOf: '2026-03-02'),
        d('10050'),
      );
      // the linked adjustment voucher cannot be cancelled on its own
      await expectLater(
        () => sv.treasury.cancel(row['adjustment_voucher_id'] as int, 'x'),
        throwsA(isA<AppException>()),
      );
      await expectBalanced();
    },
  );

  // ---- V1.3.1 C06: cash carrying value and no negative cash ----
  Future<int> acct(String c) async =>
      (await db.q1(
            'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
            [c],
          ))!['b']
          as int;

  test(
    'C01/C14 C06: full SYP box spent at a lower rate → book 0, fx loss 20',
    () async {
      await sv.treasury.create(
        VoucherInput(
          type: 'capital',
          date: '2026-02-01',
          cashboxId: sypBox,
          amount: d('1000000'),
          rate: Fx.parse('0.0001', Fx.rScale),
        ),
      );
      expect(await acct('1010'), d('100') + d('10000'));
      await sv.treasury.create(
        VoucherInput(
          type: 'drawing',
          date: '2026-02-05',
          cashboxId: sypBox,
          amount: d('1000000'),
          rate: Fx.parse('0.00008', Fx.rScale),
        ),
      );
      expect(await cash(sypBox), 0);
      final book = await db.q1(
        "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1010' AND l.cashbox_id=?",
        [sypBox],
      );
      expect(book!['b'], 0, reason: 'no book value may remain in an empty box');
      expect(await acct('5500'), d('20'));
      await expectBalanced();
    },
  );

  test(
    'C02 C06: spending more than the box holds is refused (also with override)',
    () async {
      await sv.accounting.setSetting('strict_limits', '1');
      await sv.treasury.create(
        VoucherInput(
          type: 'capital',
          date: '2026-02-01',
          cashboxId: sypBox,
          amount: d('1000'),
          rate: Fx.parse('0.0001', Fx.rScale),
        ),
      );
      await expectLater(
        () => sv.treasury.create(
          VoucherInput(
            type: 'drawing',
            date: '2026-02-02',
            cashboxId: sypBox,
            amount: d('1001'),
            rate: Fx.parse('0.0001', Fx.rScale),
          ),
        ),
        throwsA(isA<AppException>()),
      );
      // back-dated payment must not overdraw the box as of that date
      await expectLater(
        () => sv.treasury.create(
          VoucherInput(
            type: 'drawing',
            date: '2026-01-15',
            cashboxId: sypBox,
            amount: d('10'),
            rate: Fx.parse('0.0001', Fx.rScale),
          ),
        ),
        throwsA(isA<AppException>()),
      );
      expect(await cash(sypBox), d('1000'));
    },
  );

  test(
    'D05/D09 C08: sales report ties to the ledger and survives a later cancellation',
    () async {
      await sv.trading.saveAndPost(purchase(sand, m3, '100', '8', paid: '800'));
      final s1 = await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: '2026-02-05',
          currency: 'USD',
          cashboxId: usdBox,
          paid: d('108'),
          discount: d('12'),
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('10'),
              unitPrice: d('12'),
            ),
          ],
        ),
      );
      final def = reportDefs.firstWhere((r) => r.id == 'sales_monthly');
      RData res = await def.build(
        sv,
        RParams(from: '2026-02-01', to: '2026-02-28'),
      );
      expect(res.totals!.last, fmtMoney(d('108'), null));
      // ledger: revenue 4100 (credit) equals the net sales in the report
      expect(await acct('4100'), -d('108'));
      // cancel in March: February still shows the invoice, March shows the reversal
      await sv.trading.cancel(s1, 'x', reverseDate: '2026-03-10');
      res = await def.build(sv, RParams(from: '2026-02-01', to: '2026-02-28'));
      expect(res.totals!.last, fmtMoney(d('108'), null));
      res = await def.build(sv, RParams(from: '2026-03-01', to: '2026-03-31'));
      expect(res.totals!.last, fmtMoney(-d('108'), null));
      final all = await def.build(
        sv,
        RParams(from: '2026-02-01', to: '2026-03-31'),
      );
      // over both months each keeps its own leg and the total is nothing
      expect(all.rows.length, 2);
      expect(all.totals!.last, fmtMoney(0, null));
      expect(await acct('4100'), 0);
    },
  );

  test(
    'C09 period close: negative stock without a layer is a hard stop',
    () async {
      await db.upd(
        'INSERT INTO stock_balances(product_id,qty,value_base) VALUES(?,?,0) ON CONFLICT(product_id) DO UPDATE SET qty=excluded.qty',
        [sand, -d('3')],
      );
      await expectLater(
        () => sv.accounting.closePeriod('2026-03-01'),
        throwsA(isA<AppException>()),
      );
      expect(await sv.accounting.setting('closed_through'), '');
    },
  );

  test('C08: a rental cancelled later stays in its own period', () async {
    final eq = await id("SELECT id FROM equipment WHERE name='التركس'");
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final r = await sv.equipment.addRental(
      equipmentId: eq,
      date: '2026-02-03',
      contactId: cust,
      hours: d('2'),
      hourRate: d('20'),
      currency: 'USD',
      rate: r1,
    );
    // its period is closed, so the reversal is dated today
    await sv.accounting.setSetting('closed_through', '2026-02-28');
    await sv.equipment.cancelRental(r, 'x');
    final def = [
      ...reportDefs,
      ...reportDefs2,
    ].firstWhere((x) => x.id == 'rental_hours');
    final feb = await def.build(
      sv,
      RParams(from: '2026-02-01', to: '2026-02-28'),
    );
    expect(feb.rows.length, 1);
    final rev = await def.build(sv, RParams(from: today, to: today));
    expect(rev.rows.single[8], fmtMoney(-d('40'), 'USD'));
    final all = await def.build(sv, RParams(from: '2026-02-01', to: today));
    expect(all.rows, isEmpty);
  });

  Future<int> usd(String type, String amt, String date, {String? note}) =>
      sv.treasury.create(
        VoucherInput(
          type: type,
          date: date,
          cashboxId: usdBox,
          amount: d(amt),
          description: note,
        ),
      );
  Future<void> drain() async {
    await sv.treasury.create(
      VoucherInput(
        type: 'drawing',
        date: '2026-02-01',
        cashboxId: usdBox,
        amount: await cash(usdBox),
      ),
    );
  }

  test('D04: a receipt whose cash was spent cannot be cancelled', () async {
    await sv.accounting.setSetting('strict_limits', '1');
    await drain();
    final r = await usd('capital', '100', '2026-02-02');
    await usd('drawing', '100', '2026-02-03');
    await expectLater(
      () => sv.treasury.cancel(r, 'x'),
      throwsA(isA<AppException>()),
    );
    expect(await cash(usdBox), 0);
    final v = await db.q1('SELECT status FROM vouchers WHERE id=?', [r]);
    expect(v!['status'], 'posted');
    expect(
      await db.scalarInt(
        "SELECT COUNT(*) FROM journal_entries WHERE kind='reversal'",
      ),
      0,
    );
  });

  test(
    'D04b: editing that receipt keeps working when the end state holds',
    () async {
      await sv.accounting.setSetting('strict_limits', '1');
      await drain();
      final r = await usd('capital', '100', '2026-02-02');
      await usd('drawing', '100', '2026-02-03');
      VoucherInput v(String amt) => VoucherInput(
        type: 'capital',
        date: '2026-02-02',
        cashboxId: usdBox,
        amount: d(amt),
      );
      await expectLater(
        () => sv.treasury.replace(r, v('60'), reason: 'تصحيح'),
        throwsA(isA<AppException>()),
      );
      expect(await cash(usdBox), 0);
    },
  );

  test('D05: a back-dated payment may not overdraw a day in between', () async {
    await sv.accounting.setSetting('strict_limits', '1');
    await drain();
    await usd('capital', '100', '2026-03-01');
    await usd('drawing', '100', '2026-03-02');
    await usd('capital', '100', '2026-03-03');
    await expectLater(
      () => usd('drawing', '50', '2026-03-01'),
      throwsA(isA<AppException>()),
    );
    expect(await cash(usdBox), d('100'));
  });

  test('D06: waste adjustments stay out of product profit (5100)', () async {
    await sv.trading.saveAndPost(purchase(sand, m3, '1', '5', paid: '5'));
    await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('9')),
      ], paid: '9'),
    );
    final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
    final t = await sv.equipment.addTrip(
      equipmentId: tr,
      date: '2026-02-03',
      kind: 'inbound',
      productId: sand,
      qtyActual: d('10'),
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: '2026-02-04',
        currency: 'USD',
        cashboxId: usdBox,
        paid: d('80'),
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('4'),
            unitPrice: d('20'),
          ),
        ],
      ),
    );
    await sv.inventory.postCount('2026-02-05', {
      sand: (actual: d('4'), reason: 'تلف أو هدر'),
    });
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-10',
        currency: 'USD',
        contactId: supp,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('10'),
            unitPrice: d('8'),
          ),
        ],
        tripIds: [t],
      ),
    );
    final rows = await sv.profit.byProduct(
      from: '2026-02-04',
      to: '2026-02-28',
    );
    expect(rows.single['cost'], d('32'));
    expect(await bal('5100'), d('37')); // 5 (first sale) + 32
    expect(await bal('5600'), d('16'));
  });

  test(
    'D07: detail report nets discounts and returns like the grouped one',
    () async {
      await sv.trading.saveAndPost(purchase(sand, m3, '100', '8', paid: '800'));
      final s1 = await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: '2026-02-05',
          currency: 'USD',
          cashboxId: usdBox,
          paid: d('108'),
          discount: d('12'),
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('10'),
              unitPrice: d('12'),
            ),
          ],
        ),
      );
      RDef def(String i) => reportDefs.firstWhere((r) => r.id == i);
      final feb = RParams(from: '2026-02-01', to: '2026-02-28');
      var res = await def('sales_daily').build(sv, feb);
      expect(
        res.totals![res.headers.indexOf('الصافي')],
        fmtMoney(d('108'), 'USD'),
      );
      await sv.trading.cancel(s1, 'x', reverseDate: '2026-03-10');
      res = await def('sales_daily').build(sv, feb);
      expect(res.rows.length, 1);
      res = await def(
        'sales_daily',
      ).build(sv, RParams(from: '2026-03-01', to: '2026-03-31'));
      expect(res.rows.single.first, '2026-03-10');
      expect(
        res.totals![res.headers.indexOf('الصافي')],
        fmtMoney(-d('108'), 'USD'),
      );
    },
  );

  test(
    'cash movements report: opening once, running balance, closing',
    () async {
      await drain();
      await usd('capital', '100', '2026-03-01');
      await usd('drawing', '30', '2026-03-05');
      await usd('capital', '50', '2026-03-09');
      final def = reportDefs2.firstWhere((r) => r.id == 'cash_moves');
      final r = await def.build(
        sv,
        RParams(from: '2026-03-05', to: '2026-03-31', cur: 'USD'),
      );
      final run = r.headers.indexOf('الرصيد');
      expect(r.rows.map((x) => x[run]).toList(), [
        fmtMoney(d('70'), 'USD'),
        fmtMoney(d('120'), 'USD'),
      ]);
      expect(r.note, contains('أول المدة ${fmtMoney(d('100'), 'USD')}'));
      expect(r.note, contains('ختامي ${fmtMoney(d('120'), 'USD')}'));
    },
  );

  test('a search never changes a cash balance', () async {
    await drain();
    await usd('capital', '1000', '2026-03-01');
    await usd('drawing', '200', '2026-03-10', note: 'مازوت');
    await usd('drawing', '300', '2026-03-11', note: 'أجور');
    final def = reportDefs2.firstWhere((r) => r.id == 'cash_moves');
    final r = await def.build(
      sv,
      RParams(from: '2026-03-05', to: '2026-03-31', cur: 'USD', q: 'مازوت'),
    );
    final run = r.headers.indexOf('الرصيد');
    expect(r.rows.single[run], fmtMoney(d('800'), 'USD'));
    expect(r.note, contains('أول المدة ${fmtMoney(d('1000'), 'USD')}'));
    expect(r.note, contains('صادر ${fmtMoney(d('500'), 'USD')}'));
    expect(r.note, contains('ختامي ${fmtMoney(d('500'), 'USD')}'));
    expect(
      r.note,
      contains(
        'المطابق للبحث: وارد ${fmtMoney(0, 'USD')} • صادر ${fmtMoney(d('200'), 'USD')}',
      ),
    );
  });

  test('D08: closing sees what was open AT the closing date', () async {
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await sv.trading.saveAndPost(purchase(sand, m3, '1', '5', paid: '5'));
    InvoiceInput s(String q, String date) => InvoiceInput(
      docType: 'sale',
      date: date,
      currency: 'USD',
      cashboxId: usdBox,
      paid: d(q) * 9,
      items: [
        ItemInput(productId: sand, unitId: m3, qty: d(q), unitPrice: d('9')),
      ],
    );
    await sv.trading.saveAndPost(s('3', '2026-03-01'));
    final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
    final t = await sv.equipment.addTrip(
      equipmentId: tr,
      date: '2026-03-02',
      kind: 'inbound',
      productId: gravel,
      qtyActual: d('4'),
      estUnitCost: d('5'),
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-03-05',
        currency: 'USD',
        contactId: supp,
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('5'),
            unitPrice: d('6'),
          ),
          ItemInput(
            productId: gravel,
            unitId: m3,
            qty: d('4'),
            unitPrice: d('6'),
          ),
        ],
        tripIds: [t],
      ),
    );
    final o = await sv.accounting.openBalances('2026-03-03');
    expect(o.negProducts, 1);
    expect(o.negQty, d('2'));
    expect(o.negCost, d('10'));
    expect(o.unbilled, 1);
    expect(o.unbilledValue, d('20'));
    await expectLater(
      () => sv.accounting.closePeriod('2026-03-03'),
      throwsA(isA<OpenBalancesException>()),
    );
    await sv.accounting.closePeriod('2026-03-03', acknowledgeOpen: true);
    final now = await sv.accounting.openBalances('2026-03-05');
    expect(now.negProducts, 0);
    expect(now.unbilled, 0);
  });

  test('D10: an exception is resolved only when its check passes', () async {
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS migration_exceptions (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref TEXT, detail TEXT, created_at TEXT NOT NULL, status TEXT NOT NULL DEFAULT \'open\', resolution TEXT, resolved_by INTEGER, resolved_at TEXT)',
    );
    await sv.treasury.create(
      VoucherInput(
        type: 'capital',
        date: '2026-02-01',
        cashboxId: usdBox,
        amount: d('1'),
      ),
    );
    final no =
        (await db.q1(
              "SELECT fiscal_year||'-'||number n FROM vouchers ORDER BY id DESC",
            ))!['n']
            as String;
    final e = await db.ins(
      "INSERT INTO migration_exceptions(kind,ref,detail,created_at) VALUES('negative_without_layer','product:$sand','x','2026-01-01')",
    );
    await db.upd(
      'INSERT INTO stock_balances(product_id,qty,value_base) VALUES(?,?,0) ON CONFLICT(product_id) DO UPDATE SET qty=excluded.qty',
      [sand, -d('3')],
    );
    await expectLater(
      () => sv.integrity.resolveException(e, 'تم', docRef: no),
      throwsA(isA<AppException>()),
    );
    await sv.integrity.reviewException(e, 'قيد المتابعة');
    expect((await sv.integrity.openExceptions()).single['status'], 'reviewed');
    await db.upd('UPDATE stock_balances SET qty=0 WHERE product_id=?', [sand]);
    await expectLater(
      () => sv.integrity.resolveException(e, 'تم'),
      throwsA(isA<AppException>()),
    );
    await expectLater(
      () => sv.integrity.resolveException(e, 'تم', docRef: '2026-999'),
      throwsA(isA<AppException>()),
    );
    await sv.integrity.resolveException(e, 'تم', docRef: no);
    expect(await sv.integrity.openExceptions(), isEmpty);
  });

  test('D10: a legacy invoice that replaced trips cannot be cancelled', () async {
    final inv = await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '8', paid: '80'),
    );
    final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
    final t = await sv.equipment.addTrip(
      equipmentId: tr,
      date: '2026-02-03',
      kind: 'inbound',
      productId: sand,
      qtyActual: d('10'),
    );
    await db.upd(
      "UPDATE equipment_trips SET stock_state='replaced', purchase_invoice_id=? WHERE id=?",
      [inv, t],
    );
    await expectLater(
      () => sv.trading.cancel(inv, 'x'),
      throwsA(isA<AppException>()),
    );
    final st = await db.q1('SELECT status FROM invoices WHERE id=?', [inv]);
    expect(st!['status'], 'posted');
  });

  test('a retried trip or equipment expense is saved once', () async {
    final tr = await id("SELECT id FROM equipment WHERE name='التريلا'");
    Future<int> trip(String q) => sv.equipment.addTrip(
      equipmentId: tr,
      date: '2026-02-03',
      kind: 'inbound',
      productId: sand,
      qtyActual: d(q),
      estUnitCost: d('5'),
      requestKey: 't-1',
    );
    expect(await trip('10'), await trip('10'));
    await expectLater(() => trip('11'), throwsA(isA<AppException>()));
    Future<int> fuel() => sv.equipment.addExpense(
      equipmentId: tr,
      date: '2026-02-03',
      kind: 'fuel',
      amount: d('5'),
      currency: 'USD',
      rate: r1,
      payment: 'credit',
      contactId: supp,
      requestKey: 'x-1',
    );
    expect(await fuel(), await fuel());
    expect(await db.scalarInt('SELECT COUNT(*) FROM equipment_trips'), 1);
    expect(await db.scalarInt('SELECT COUNT(*) FROM equipment_expenses'), 1);
  });

  test(
    'E03: the box may not dip below zero between two entries of a day',
    () async {
      await sv.accounting.setSetting('strict_limits', '1');
      await drain();
      await usd('capital', '100', '2026-03-01');
      await usd('drawing', '100', '2026-03-02');
      await usd('capital', '100', '2026-03-02');
      // end of every day is >= 50, but the box would be -50 after the drawing
      await expectLater(
        () => usd('drawing', '50', '2026-03-01'),
        throwsA(isA<AppException>()),
      );
      expect(await cash(usdBox), d('100'));
    },
  );
}
