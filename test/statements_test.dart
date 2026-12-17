// Year-end statements: income statement, balance sheet and the tax return.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/widgets/common.dart' show fmtMoney;
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/statements.dart';
import 'core_test.dart' hide main;

Future<RData> run(String id) => [...reportDefs, ...reportDefs2]
    .firstWhere((r) => r.id == id)
    .build(sv, RParams(from: '2026-01-01', to: '2026-12-31'));

/// The amount (last column) of the line labelled [label].
String line(RData r, String label) => r.rows
    .firstWhere(
      (x) => x.contains(label),
      orElse: () => throw StateError('no "$label" in ${r.rows}'),
    )
    .last;

int syp(String v) => Fx.parse(v, Fx.mScale);

void main() {
  setUp(() async {
    await setup();
    await sv.trading.saveAndPost(
      purchase(sand, m3, '50', '8', contact: supp), // 2026-02-01
    );
    await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
        ),
      ], contact: cust), // 2026-02-02
    );
  });
  tearDown(() => db.close());

  test('income statement: gross then net profit', () async {
    final r = await run('pnl');
    expect(line(r, 'مجمل الربح'), fmtMoney(d('70'), 'USD'));
    expect(line(r, 'صافي الربح (الخسارة)'), fmtMoney(d('70'), 'USD'));
  });

  test('balance sheet: assets equal liabilities and equity', () async {
    final r = await run('balance_sheet');
    expect(line(r, 'مجموع الموجودات'), fmtMoney(d('10470'), 'USD'));
    expect(
      line(r, 'مجموع المطاليب وحقوق الملكية'),
      fmtMoney(d('10470'), 'USD'),
    );
    // a line inside a section stands in the partial column
    expect(
      r.rows.firstWhere((x) => x.first == 'ربح السنة الحالية')[1],
      fmtMoney(d('70'), 'USD'),
    );
  });

  test('tax in force: rising bands above the exempt amount', () {
    final t = computeTax(const TaxBasis.person(), syp('200000'), {});
    expect(t.exempt, syp('30000'));
    expect(t.tax, syp('21000')); // 70,000 × 10% + 100,000 × 14%
    expect(computeTax(const TaxBasis.person(), syp('20000'), {}).tax, 0);
  });

  test('draft law: one rate above 600,000, and its adjustments', () {
    final t = computeTax(const TaxBasis.draft(), syp('1000000'), {});
    expect(t.tax, syp('60000')); // (1,000,000 − 600,000) × 15%
    final a = computeTax(const TaxBasis.draft(), syp('1000000'), {
      'disallowed': syp('100000'),
      'losses': syp('50000'),
      'spouse': Fx.mScale,
      'surcharge': syp('10'), // percent
      'prepaid': syp('1000'),
    });
    // 1,100,000 − 50,000 − 600,000 − 60,000 = 390,000
    expect(a.taxable, syp('390000'));
    expect(a.tax, syp('58500'));
    expect(a.due, syp('63350')); // + 10% surcharge − 1,000 paid
  });

  test('a company pays one rate on the whole profit', () {
    final t = computeTax(const TaxBasis.company(), syp('200000'), {});
    expect(t.tax, syp('40000'));
  });

  test('the return converts the year at its own rate', () async {
    await sv.accounting.setSetting('tax.2026.rate', '100');
    final r = await run('tax_return');
    expect(line(r, 'صافي الربح المحاسبي'), fmtMoney(d('7000'), 'SYP'));
    expect(line(r, 'الضريبة المستحقة للدفع'), fmtMoney(0, 'SYP'));
    expect(line(r, 'مجموع الموجودات'), fmtMoney(d('1047000'), 'SYP'));
  });

  test('without a rate the return says so instead of guessing', () async {
    final r = await run('tax_return');
    expect(r.rows, isEmpty);
    expect(r.note, contains('سعر'));
  });
}
