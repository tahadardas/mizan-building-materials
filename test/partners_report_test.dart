// The partners' report: one column per partner, one way from sales to what
// each is still owed, and the money that is not part of the profit named apart.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/partner_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/statements.dart';
import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('each partner reads down one column', () async {
    final a = await sv.partners.save(
      const Partner(code: '', name: 'أحمد', share: 600000),
    );
    await sv.partners.save(
      const Partner(code: '', name: 'خالد', share: 400000),
    );
    await sv.trading.saveAndPost(
      purchase(sand, m3, '100', '5', paid: '500', contact: supp),
    );
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'sale',
        date: '2026-02-02',
        currency: 'USD',
        rate: r1,
        contactId: cust,
        cashboxId: usdBox,
        paid: d('480'),
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('40'),
            unitPrice: d('12'),
          ),
        ],
      ),
    );
    Future<void> out(
      String type,
      String amount, {
      int? expense,
      String? partner,
    }) => sv.treasury.create(
      VoucherInput(
        type: type,
        date: '2026-02-03',
        cashboxId: usdBox,
        amount: d(amount),
        rate: r1,
        expenseTypeId: expense,
        partnerCode: partner,
      ),
    );
    final types = await db.q('SELECT id,name FROM expense_types');
    int type(String start) =>
        types.firstWhere((t) => '${t['name']}'.startsWith(start))['id'] as int;
    await out('expense', '50', expense: type('مصاريف عامة'));
    await out('expense', '10', expense: type('ضريبة'));
    await out('drawing', '25', partner: a);
    await out('drawing', '8');

    final r = await partnersReport(
      sv,
      RParams(from: '2026-01-01', to: '2026-12-31'),
    );
    expect(r.headers.length, 4);
    expect(r.headers[2], contains('أحمد'));
    expect(r.headers[3], contains('خالد'));
    List<String> row(String start) =>
        r.rows.firstWhere((x) => x.first.startsWith(start)).skip(1).toList();
    expect(row('صافي الربح'), ['220.00', '', '']);
    expect(row('ربح كل شريك'), ['220.00', '133.00', '87.00']);
    expect(row('يُطرح: مسحوباته'), ['25.00', '25.00', '0.00']);
    expect(row('الباقي له'), ['195.00', '108.00', '87.00']);
    expect(row('مسحوبات غير منسوبة'), ['8.00', '', '']);
    expect(row('بضاعة في المخزن'), ['300.00', '', '']);
  });
}
