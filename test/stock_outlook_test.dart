// The balances screen: cost with freight, the average selling price and what
// the stock on hand would earn at it.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/stock_outlook.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/statements.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  Future<Map<String, Object?>> row() async {
    final rows = await db.q(
      'SELECT b.product_id id,b.qty,b.value_base value FROM stock_balances b WHERE b.product_id=?',
      [sand],
    );
    return (await withSaleOutlook(db, rows)).single;
  }

  test('own-truck freight is part of the cost, profit follows the sales', () async {
    await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-01',
        currency: 'USD',
        rate: r1,
        contactId: supp,
        freightMode: 'own',
        freightAmount: d('60'),
        items: [
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('10'),
            unitPrice: d('8'),
          ),
        ],
      ),
    );
    expect((await row())['value'], d('140'));
    expect((await row()).containsKey('profit'), isFalse);

    await sv.trading.saveAndPost(sell('2', '2026-02-05'));

    final r = await row();
    expect(r['value'], d('112'));
    expect(r['sale_avg'], d('12'));
    // 8 left at 12 against a cost of 14
    expect(r['sale_value'], d('96'));
    expect(r['profit'], d('-16'));
  });

  test('the statements show the stock apart from the profit', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '8', contact: supp),
    );
    await sv.trading.saveAndPost(sell('2', '2026-02-05'));

    final r = await incomeStatement(
      sv,
      RParams(from: '2026-01-01', to: '2026-12-31'),
    );
    String at(String name) {
      final row = r.rows.firstWhere((x) => x[0] == name);
      return row[1].isEmpty ? row[2] : row[1];
    }

    expect(at('صافي الربح (الخسارة)'), '8.00');
    expect(at('كلفة المخزون'), '64.00');
    expect(at('قيمته لو بيع بالسعر الوسطي'), '96.00');
    expect(at('صافي الربح لو بيع المخزون كله'), '40.00');
  });
}
