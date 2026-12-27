// Settling with the partners at the end of a month: the profit is credited to
// their current accounts by an entry, what is paid is a voucher, and what is
// left stays on the account.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/core/accounting/partner_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/reports/statements.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show pumpShell, settle, close;

InvoiceInput sell(String qty, String date) => InvoiceInput(
  docType: 'sale',
  date: date,
  currency: 'USD',
  rate: r1,
  contactId: cust,
  cashboxId: usdBox,
  paid: d(qty) * 12,
  items: [
    ItemInput(productId: sand, unitId: m3, qty: d(qty), unitPrice: d('12')),
  ],
);

void main() {
  late String a, b;
  Future<void> trade(String soldOn) async {
    a = await sv.partners.save(
      const Partner(code: '', name: 'أحمد', share: 600000),
    );
    b = await sv.partners.save(
      const Partner(code: '', name: 'خالد', share: 400000),
    );
    await sv.trading.saveAndPost(
      purchase(sand, m3, '100', '5', paid: '500', contact: supp),
    );
    await sv.trading.saveAndPost(sell('40', soldOn));
  }

  Future<void> start() async {
    await setup();
    await trade('2026-02-02');
  }

  Future<void> pay(String partner, String amount) => sv.treasury.create(
    VoucherInput(
      type: 'drawing',
      date: '2026-03-01',
      cashboxId: usdBox,
      amount: d(amount),
      rate: r1,
      partnerCode: partner,
    ),
  );

  test('approve the month, pay a part, the rest stays owed', () async {
    await start();
    var m = await sv.partners.month('2026-02');
    expect(m.statement.netProfit, d('280'));
    expect(m.approved, isEmpty);
    final cash = m.cashBase;

    await sv.partners.distribute('2026-02');
    await pay(a, '100');
    m = await sv.partners.month('2026-02');
    expect(m.approved, {a: d('168'), b: d('112')});
    expect(m.owed, {a: d('68'), b: d('112')});
    expect(m.cashBase, cash - d('100'));
    // the entry is not money the partner put in
    expect(m.statement.partners.first.added, 0);
    expect(m.statement.netProfit, d('280'));

    final sheet = await balancesAt(sv, '2026-12-31');
    expect(sheet.totalAssets, sheet.totalClaims);
    final bad = (await sv.integrity.run()).where((x) => !x.ok);
    expect(bad.map((x) => '${x.title}: ${x.details}'), isEmpty);
  });

  test('a deleted distribution leaves the partners as before it', () async {
    await start();
    await sv.partners.distribute('2026-02');
    await sv.partners.undistribute('2026-02', reason: 'تصحيح');
    final m = await sv.partners.month('2026-02');
    expect(m.approved, isEmpty);
    expect(m.owed.values.every((v) => v == 0), isTrue);
  });

  test('approving again replaces the entry, never doubles it', () async {
    await start();
    await sv.partners.distribute('2026-02');
    await sv.trading.saveAndPost(sell('10', '2026-02-20'));
    var m = await sv.partners.month('2026-02');
    expect(m.statement.netProfit, d('350'));
    expect(m.changed, isTrue);

    await sv.partners.distribute('2026-02');
    m = await sv.partners.month('2026-02');
    expect(m.changed, isFalse);
    expect(m.approved, {a: d('210'), b: d('140')});
    expect(m.owed, m.approved);
    expect(
      await id(
        "SELECT COUNT(*) FROM journal_entries WHERE source_type='profit_share'",
      ),
      1,
    );
  });

  testWidgets('the month screen approves and pays with a voucher', (t) async {
    final c = await pumpShell(t);
    await t.runAsync(
      () => trade(DateTime.now().toIso8601String().substring(0, 10)),
    );
    c.read(navProvider.notifier).go(6, 2);
    await settle(t);
    expect(find.textContaining('280.00'), findsWidgets);
    await t.tap(find.text('اعتماد توزيع الشهر'));
    await settle(t);
    expect(find.text('إعادة اعتماد التوزيع'), findsOneWidget);
    await t.tap(find.text('دفع').first);
    await settle(t);
    await t.tap(find.text('تسجيل السند'));
    await settle(t);
    expect(find.textContaining('سند مسحوبات'), findsWidgets);
    await t.runAsync(() async {
      final m = await sv.partners.month(
        DateTime.now().toIso8601String().substring(0, 7),
      );
      expect(m.owed[a], 0);
      expect(m.owed[b], d('112'));
    });
    await close(t);
  });
}
