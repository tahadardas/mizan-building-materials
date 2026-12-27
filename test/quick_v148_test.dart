// The focused pack of 1.4.8. Every expected figure is worked out by hand.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/product_service.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/backup/backup_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/features/treasury/treasury_screen.dart';
import 'package:mizan/features/reports/report_defs.dart';

import 'core_test.dart' hide main;
import 'load_scenario.dart';

Future<int?> priceOf(int product, int unit, String cur, String kind) async =>
    (await db.q1(
          'SELECT price FROM product_prices WHERE product_id=? AND unit_id=? AND currency_code=? AND kind=?',
          [product, unit, cur, kind],
        ))?['price']
        as int?;

/// The card saving a change of name only: what it loaded earlier is not sent.
Future<void> renameCard(int id, String name, List<PriceChange> prices) async {
  final p = (await db.q1('SELECT * FROM products WHERE id=?', [id]))!;
  final units = await db.q(
    'SELECT * FROM product_units WHERE product_id=? AND active=1',
    [id],
  );
  await sv.products.save(
    id: id,
    code: p['code'] as String,
    name: name,
    baseUnitId: p['base_unit_id'] as int,
    units: [
      for (final u in units)
        PUnit(
          u['unit_id'] as int,
          u['factor'] as int,
          u['can_buy'] == 1,
          u['can_sell'] == 1,
          confirmed: u['factor_confirmed'] == 1,
        ),
    ],
    prices: prices,
  );
}

PriceChange change(int? was, int? price, {String kind = 'wholesale'}) =>
    (product: gravel, unit: m3, cur: 'SYP', kind: kind, was: was, price: price);

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('01 prices are never lost between the card and the price table', () async {
    await sv.products.savePrices([change(null, d('140000'))]);
    // the card is opened here; then the table raises the price
    await sv.products.savePrices([change(d('140000'), d('150000'))]);
    await renameCard(gravel, 'مخلوطة', const []);
    expect(await priceOf(gravel, m3, 'SYP', 'wholesale'), d('150000'));
    // a stale edit of the same price is refused, not silently written
    await expectLater(
      renameCard(gravel, 'مخلوطة', [change(d('140000'), d('145000'))]),
      throwsA(isA<PriceConflict>()),
    );
    expect(await priceOf(gravel, m3, 'SYP', 'wholesale'), d('150000'));
    // and the refused save changed nothing else either
    await expectLater(
      renameCard(gravel, 'اسم لا يُحفظ', [change(d('1'), d('2'))]),
      throwsA(isA<PriceConflict>()),
    );
    expect(await db.scalarInt("SELECT COUNT(*) FROM products WHERE name='اسم لا يُحفظ'"), 0);
    // zero is a price, empty is none, negative is refused
    await sv.products.savePrices([change(null, 0, kind: 'retail')]);
    expect(await priceOf(gravel, m3, 'SYP', 'retail'), 0);
    await sv.products.savePrices([change(0, null, kind: 'retail')]);
    expect(await priceOf(gravel, m3, 'SYP', 'retail'), isNull);
    expect(await priceOf(gravel, m3, 'SYP', 'wholesale'), d('150000'));
    await expectLater(
      sv.products.savePrices([change(null, -1, kind: 'retail')]),
      throwsA(anything),
    );
    final log = await db.q(
      "SELECT old_data,new_data FROM audit_logs WHERE entity='product_price' ORDER BY id",
    );
    expect('${log[1]['old_data']}', contains('${d('140000')}'));
    expect('${log[1]['new_data']}', contains('${d('150000')}'));
  });

  test('02 where each price came from survives saving and correcting', () async {
    await sv.trading.saveAndPost(purchase(gravel, m3, '100', '5', contact: supp));
    ItemInput line(String? source, String price) => ItemInput(
      productId: gravel,
      unitId: m3,
      qty: d('1'),
      unitPrice: d(price),
      priceSource: source,
    );
    Future<List<Object?>> sources(int id) async => [
      for (final r in await db.q(
        'SELECT price_source FROM invoice_items WHERE invoice_id=? ORDER BY id',
        [id],
      ))
        r['price_source'],
    ];
    final items = [line('wholesale', '9'), line('manual', '8'), line(null, '7')];
    final id = await sv.trading.saveAndPost(sale(items, contact: cust));
    expect(await sources(id), ['wholesale', 'manual', null]);
    final again = await sv.trading.correctPosted(
      id,
      sale(items, contact: cust),
      'ملاحظة',
    );
    expect(await sources(again), ['wholesale', 'manual', null]);
  });

  test('03 below cost is judged after the discount', () {
    // cost 118,240 a metre; 120,000 less 5% is 114,000
    final cost = d('118240'), price = d('120000');
    final total = d('3000000'), discount = d('150000');
    expect(netPriceBelow(price, total, 0, cost), isFalse);
    expect(netPriceBelow(price, total, discount, cost), isTrue);
  });

  test('04 a cancellation today leaves the past as it was', () async {
    await sv.trading.saveAndPost(purchase(gravel, m3, '10', '5', contact: supp));
    final id = await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: gravel, unitId: m3, qty: d('2'), unitPrice: d('9')),
      ], contact: cust),
    );
    Future<int> debt(String until) => db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.contact_id=? AND e.date<=?',
      [cust, until],
    );
    final day = (await db.q1('SELECT date FROM invoices WHERE id=?', [id]))!['date'] as String;
    await sv.trading.cancel(id, 'خطأ');
    final today = DateTime.now().toIso8601String().substring(0, 10);
    expect(await debt(day), d('18'));
    expect(await debt(today), 0);
    await expectLater(sv.trading.cancel(id, 'مرة ثانية'), throwsA(anything));
    await expectLater(sv.trading.delete(id), throwsA(anything));
  });

  /// A report's rows as text, its totals last.
  Future<List<String>> report(String id) async {
    final def = reportDefs.followedBy(reportDefs2).firstWhere((r) => r.id == id);
    final r = await def.build(
      sv,
      RParams(from: '2026-01-01', to: '2026-12-31'),
    );
    return [
      for (final row in r.rows) row.join('|'),
      if (r.totals != null) r.totals!.join('|'),
    ];
  }

  test('06 every figure of the load, worked out by hand', () async {
    await loadScenario();
    await sv.treasury.create(
      VoucherInput(
        type: 'receipt',
        date: '2026-02-03',
        cashboxId: sypBox,
        amount: d('1750000'),
        rate: rate,
        contactId: cust,
        debtCurrency: 'SYP',
        debtAmount: d('1750000'),
      ),
    );
    Future<void> has(String id, String line) async =>
        expect(await report(id), contains(contains(line)), reason: id);
    // bought 2,000,000 and hauled for 956,000: 2,956,000 = 295.60 dollars;
    // sold for 3,750,000 = 375.00; profit 794,000 = 79.40
    await has('sales_daily', '25||3,750,000|0|3,750,000|SYP');
    await has('sales_monthly', '2026-02|SYP|1|3,750,000|2,000,000|1,750,000|375.00');
    await has('purch_monthly', '2026-02|SYP|1|2,000,000|0|2,000,000|200.00');
    await has('product_profit', 'البحص|25|375.00|295.60|79.40|21.2');
    await has('product_moves', 'المجموع|متر مكعب|25|25|0');
    await has('suppliers_bal', 'مورد|SYP||2,000,000');
    expect(await report('customers_bal'), isEmpty);
    // boxes: 10,000,000 - 806,000 + 2,000,000 + 1,750,000
    await has('cash_moves', '1,750,000|0|12,944,000');
    await has('cash_in_out', 'صندوق الليرة|SYP|سند|11,750,000|806,000');
    await has('pnl', 'مجمل الربح||79.40');
    // the truck: charged 956,000, spent 806,000 of diesel and 150,000 of pay
    await has('equip_profit', 'تريلا المركز|95.60|95.60|0.00');
    await has('cash_flow', 'المقبوضات من الزبائن|375.00');
    await has('cash_flow', 'صافي النقد من الأنشطة التشغيلية|294.40');
    // assets 11,294.40 = owed 215.00 + capital 11,000 + profit 79.40
    await has('balance_sheet', 'مجموع الموجودات||11,294.40');
    await has('balance_sheet', '11,294.40');
    await has('journal', 'الإجمالي|12,236.80|12,236.80');
    await has('ledger', 'مجموع الحركة|12,236.80|12,236.80');
    await has('trial', 'الإجمالي (متوازن)|0.00|0.00|12,236.80|12,236.80|11,685.60|11,685.60');
    await has('driver_trips', '1||150,000|150,000');
    // changing the price list later moves nothing of the past
    final before = await report('product_profit');
    await sv.products.savePrices([change(null, d('999999'))]);
    expect(await report('product_profit'), before);
  });

  test('07 a filtered view totals its own rows, never across currencies', () {
    const cols = [
      Col('البيان', 'name'),
      Col('العملة', 'currency_code'),
      Col('المبلغ', 'amount'),
    ];
    final total = <String, Object?>{'name': 'الإجمالي', 'amount': '9,999'};
    final rows = <Map<String, Object?>>[
      {'name': 'أ', 'currency_code': 'USD', 'amount': '1,000.50'},
      {'name': 'ب', 'currency_code': 'USD', 'amount': '-0.25'},
    ];
    expect(filteredTotals(cols, total, rows)['amount'], '1,000.25');
    rows[1]['currency_code'] = 'SYP';
    expect(filteredTotals(cols, total, rows)['amount'], 'عملات مختلفة');
  });

  test('10 a V9 file upgrades, backs up and restores with the same books', () async {
    final dir = await Directory.systemTemp.createTemp('mizan148');
    final path = '${dir.path}/mizan.db';
    await loadScenario();
    await sv.products.savePrices([change(null, d('140000'))]);
    Future<List<Object?>> books(AppDatabase x) async => [
      for (final t in const [
        'products', 'product_prices', 'invoices', 'invoice_items', 'vouchers',
        'journal_entries', 'journal_lines', 'inventory_movements',
        'document_issues', 'attachments',
      ])
        await x.scalarInt('SELECT COUNT(*) FROM $t'),
      (await x.q(
        'SELECT account_id,cashbox_id,contact_id,SUM(debit_base-credit_base) v FROM journal_lines GROUP BY 1,2,3 ORDER BY 1,2,3',
      )).toString(),
      (await x.q('SELECT * FROM stock_balances ORDER BY product_id')).toString(),
    ];
    final before = await books(db);
    await db.customStatement("VACUUM INTO '${path.replaceAll("'", "''")}'");
    // make the copy what 1.4.7 left behind
    final old = sqlite3.open(path);
    old.execute('ALTER TABLE invoice_items DROP COLUMN price_source');
    old.execute('ALTER TABLE invoices DROP COLUMN balance_before');
    old.execute(
      "INSERT OR REPLACE INTO app_settings(skey,svalue) VALUES('allow_delete_posted','1')",
    );
    old.execute('PRAGMA user_version = 9');
    old.close();
    var up = await AppDatabase.open(File(path));
    expect(await books(up), before);
    expect(
      (await up.q1(
        "SELECT svalue FROM app_settings WHERE skey='allow_delete_posted'",
      ))!['svalue'],
      '0',
    );
    expect(
      Directory('${dir.path}/backups')
          .listSync()
          .where((f) => f.path.contains('pre-upgrade-v9')),
      hasLength(1),
    );
    final copy = '${dir.path}/copy.db';
    await up.backupTo(copy);
    await up.upd('DELETE FROM product_prices');
    await BackupService.restoreFile(File(path), copy, up.close);
    up = await AppDatabase.open(File(path));
    expect(await books(up), before);
    expect((await up.q1('PRAGMA integrity_check'))!.values.first, 'ok');
    expect(await up.q('PRAGMA foreign_key_check'), isEmpty);
    await up.close();
    await dir.delete(recursive: true);
  });

  test('08 a cancelled voucher leaves the statement, not the balance', () async {
    Future<int> capital(String day, String amount) => sv.treasury.create(
      VoucherInput(
        type: 'capital',
        date: day,
        cashboxId: usdBox,
        amount: d(amount),
        rate: r1,
      ),
    );
    await capital('2026-02-01', '100');
    final wrong = await capital('2026-02-02', '70');
    await capital('2026-02-03', '5');
    await sv.treasury.cancel(wrong, 'خطأ');
    Future<List<List<String>>> book({bool undone = false}) async {
      final def = reportDefs2.firstWhere((r) => r.id == 'cash_moves');
      return (await def.build(
        sv,
        RParams(from: '2026-01-01', to: '2030-12-31', undone: undone),
      )).rows;
    }

    final shown = await book(), all = await book(undone: true);
    expect(all, hasLength(shown.length + 2));
    expect(shown.where((r) => r.join().contains('عكس')), isEmpty);
    expect(shown.last.last, '10,105.00');
    expect(all.last.last, '10,105.00');
    // a period holding only the cancellation keeps it: it moved the balance
    final def = reportDefs2.firstWhere((r) => r.id == 'cash_moves');
    final late = await def.build(
      sv,
      RParams(from: '2026-03-01', to: '2030-12-31'),
    );
    expect(late.rows.where((r) => r.join().contains('عكس')), hasLength(1));
  });

  test('09 searching the cash box chooses rows, never changes a balance', () {
    final rows = <Map<String, Object?>>[
      {'date': '2026-12-01', 'description': 'رصيد سابق', 'din': 0, 'dout': 0, 'run': 100, 'cur': 'SYP'},
      {'date': '2026-12-25', 'source_type': 'voucher', 'description': 'سند مصروف 2026-29 مازوت من أبو الجود', 'din': 0, 'dout': 15000000000, 'run': 7, 'cur': 'SYP'},
      {'date': '2026-12-26', 'source_type': 'voucher', 'description': 'إضافة رأس مال', 'din': 20000000000, 'dout': 0, 'run': 9, 'cur': 'SYP'},
    ];
    expect(cashSearch(rows, ''), rows);
    // hamza forms, Arabic digits, several words, and an amount without commas
    expect(cashSearch(rows, 'ابو الجود مازوت'), [rows[1]]);
    expect(cashSearch(rows, '٢٩'), [rows[1]]);
    expect(cashSearch(rows, '2000000'), [rows[2]]);
    expect(cashSearch(rows, '1,500,000'), [rows[1]]);
    expect(cashSearch(rows, 'لا شيء'), isEmpty);
    final doc = cashStatementDoc('صندوق', 'a', 'b', [rows[1]], search: 'مازوت');
    expect(doc.strong, isEmpty);
    expect(doc.totals!.last, '');
    expect(doc.subtitle, contains('مازوت'));
  });

  test('11 an expense voucher can be erased; other vouchers only cancelled', () async {
    Future<int> voucher(String type, {int? expense}) => sv.treasury.create(
      VoucherInput(
        type: type,
        date: '2026-02-02',
        cashboxId: usdBox,
        amount: d('30'),
        rate: r1,
        expenseTypeId: expense,
      ),
    );
    Future<int> box() => id(
      'SELECT COALESCE(SUM(debit_orig-credit_orig),0) FROM journal_lines WHERE cashbox_id=$usdBox',
    );
    final before = await box();
    final kind = await id('SELECT id FROM expense_types ORDER BY id LIMIT 1');
    final live = await voucher('expense', expense: kind);
    final cancelled = await voucher('expense', expense: kind);
    await sv.treasury.cancel(cancelled, 'خطأ');
    for (final v in [live, cancelled]) {
      await sv.treasury.delete(v);
      expect(
        await id(
          "SELECT COUNT(*) FROM journal_entries WHERE source_type='voucher' AND source_id=$v",
        ),
        0,
      );
    }
    expect(await box(), before);
    final capital = await voucher('capital');
    await expectLater(sv.treasury.delete(capital), throwsA(anything));
    expect(await box(), before + d('30'));
  });
}
