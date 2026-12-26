// Manual benchmark (not part of the suite): flutter test test_perf/perf_test.dart
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/core/services.dart';

import '../test/core_test.dart' hide main;

void main() {
  test('timings with realistic volume', () async {
    await setup();
    await sv.accounting.setSetting('allow_negative_stock', '1');
    await sv.trading.saveAndPost(purchase(sand, m3, '5', '8', paid: '40'));
    final dir = await Directory.systemTemp.createTemp('mzperf');
    await db.q("VACUUM INTO '${dir.path}/p.db'");
    await db.close();
    // a real file, as in the application
    db = await AppDatabase.open(File('${dir.path}/p.db'));
    final uid = sv.session!;
    sv = Services(db, dir)..session = uid;
    String seq(int n) =>
        'WITH RECURSIVE s(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM s WHERE i<$n)';
    final unit = await id('SELECT base_unit_id FROM products WHERE id=?', [
      sand,
    ]);
    await db.transaction(() async {
      await db.customStatement(
        "${seq(1000)} INSERT INTO products(code,name,base_unit_id,active) SELECT 'P'||i,'مادة '||i,$unit,1 FROM s",
      );
      await db.customStatement(
        "${seq(5000)} INSERT INTO contacts(code,name,is_customer,is_supplier) SELECT 'K'||i,'طرف '||i,1,0 FROM s",
      );
      await db.customStatement(
        "${seq(20000)} INSERT INTO invoices(doc_type,number,fiscal_year,date,status,contact_id,currency_code,rate,subtotal,total,paid,remaining,created_by,created_at) "
        "SELECT 'sale',1000+i,2025,date('2025-01-01','+'||(i%360)||' day'),'posted',(SELECT id FROM contacts WHERE code='K'||(1+i%5000)),'USD',$r1,100000,100000,0,100000,${uid.userId},'x' FROM s",
      );
      await db.customStatement(
        "${seq(100000)} INSERT INTO inventory_movements(product_id,date,type,qty_base,unit_cost_base,value_base,source_type,source_id,user_id,ts) "
        "SELECT (SELECT id FROM products WHERE code='P'||(1+i%1000)),date('2025-01-01','+'||(i%360)||' day'),'purchase',10000,10000,10000,'seed',i,${uid.userId},'x' FROM s",
      );
    });
    Future<void> time(String name, Future<Object?> Function() f) async {
      final w = Stopwatch()..start();
      await f();
      print('PERF $name: ${w.elapsedMilliseconds} ms');
    }

    await time(
      'search products',
      () => db.q(
        "SELECT p.id,p.name,COALESCE(b.qty,0) q FROM products p LEFT JOIN stock_balances b ON b.product_id=p.id WHERE (p.name LIKE ? OR p.code LIKE ?) ORDER BY p.code LIMIT 201",
        ['%99%', '%99%'],
      ),
    );
    await time(
      'search parties',
      () => db.q(
        'SELECT id,name FROM contacts WHERE name LIKE ? ORDER BY name LIMIT 201',
        ['%499%'],
      ),
    );
    await time(
      'invoice list screen',
      () => db.q(
        "SELECT v.id,v.number,c.name FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id WHERE v.doc_type=? AND v.date BETWEEN ? AND ? AND (COALESCE(c.name,'نقدي') LIKE ? OR CAST(v.number AS TEXT) LIKE ?) ORDER BY v.date DESC, v.id DESC LIMIT 201",
        ['sale', '2025-01-01', '2025-12-31', '%%', '%%'],
      ),
    );
    await time(
      'product movements page',
      () => db.q(
        'SELECT date,type,qty_base FROM inventory_movements WHERE product_id=? ORDER BY id DESC LIMIT 201',
        [sand],
      ),
    );
    await time(
      'save sale invoice',
      () => sv.trading.saveAndPost(
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: Fx.parse('1', Fx.qScale),
            unitPrice: d('10'),
          ),
        ], paid: '10'),
      ),
    );
    // repeated to report percentiles; a failed save fails the benchmark
    final times = <int>[];
    for (var i = 0; i < 30; i++) {
      final w = Stopwatch()..start();
      await sv.trading.saveAndPost(
        sale([
          ItemInput(
            productId: sand,
            unitId: m3,
            qty: d('1'),
            unitPrice: d('10'),
          ),
        ], paid: '10'),
      );
      times.add(w.elapsedMilliseconds);
    }
    times.sort();
    print(
      'PERF save x30: P50 ${times[14]} ms, P95 ${times[28]} ms, max ${times.last} ms',
    );
    await time(
      'party statement',
      () => db.q(
        'SELECT e.date,l.debit_orig,l.credit_orig FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.contact_id=? AND l.currency_code=? ORDER BY e.date,e.id',
        [cust, 'USD'],
      ),
    );
    await time('startup open + structural check', () async {
      final other = await AppDatabase.open(File('${dir.path}/p.db'));
      final problems = await other.structuralProblems();
      await other.close();
      expect(problems, isEmpty);
      return null;
    });
    await time(
      'profit by product (year)',
      () => sv.profit.byProduct(from: '2025-01-01', to: '2025-12-31'),
    );
    await time('open balances', () => sv.accounting.openBalances('2025-12-31'));
    await db.close();
    await dir.delete(recursive: true).catchError((_) => dir);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
