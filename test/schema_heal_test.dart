import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/database/app_database.dart';

void main() {
  test('open heals missing columns of an older database', () async {
    final dir = await Directory.systemTemp.createTemp('mzheal');
    final f = File('${dir.path}/m.db');
    var d = await AppDatabase.open(f);
    await d.q('SELECT 1');
    await d.customStatement('ALTER TABLE contacts DROP COLUMN currency_code');
    await d.customStatement(
      'ALTER TABLE equipment_trips DROP COLUMN stock_state',
    );
    await d.close();
    d = await AppDatabase.open(f);
    await d.q('SELECT currency_code FROM contacts');
    await d.q('SELECT stock_state FROM equipment_trips');
    await d.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test(
    'C05-C08 B10: V4 database with negative stock + unbilled trip upgrades to V5 keeping data',
    () async {
      final dir = await Directory.systemTemp.createTemp('mzmig');
      final f = File('${dir.path}/m.db');
      var d = await AppDatabase.open(f);
      await d.q('SELECT 1');
      // build a V4-shaped database with real rows
      await d.customStatement("INSERT INTO units(name) VALUES('م3')");
      await d.customStatement(
        "INSERT INTO products(code,name,base_unit_id) VALUES('P1','رمل',1)",
      );
      await d.customStatement(
        "INSERT INTO currencies(code,name,symbol,is_base) VALUES('USD','دولار','\$',1) ON CONFLICT DO NOTHING",
      );
      await d.customStatement(
        "INSERT INTO invoices(doc_type,number,fiscal_year,date,status,currency_code,created_at) VALUES('sale',1,2026,'2026-02-01','posted','USD','x')",
      );
      await d.customStatement(
        "INSERT INTO invoice_items(invoice_id,product_id,unit_id,qty,factor,qty_base,unit_price,line_total) VALUES(1,1,1,100000,10000,100000,90000,900000)",
      );
      await d.customStatement(
        "INSERT INTO negative_stock_layers(product_id,source_invoice_id,source_invoice_item_id,sale_date,original_negative_qty,remaining_negative_qty,provisional_unit_cost,provisional_total_cost,remaining_provisional_cost,status,created_at) VALUES(1,1,1,'2026-02-01',100000,50000,50000,500000,250000,'partial','x')",
      );
      await d.customStatement('DROP TABLE negative_stock_settlements');
      await d.customStatement(
        'CREATE TABLE negative_stock_settlements (id INTEGER PRIMARY KEY AUTOINCREMENT, layer_id INTEGER NOT NULL REFERENCES negative_stock_layers(id), in_source_type TEXT NOT NULL, in_source_id INTEGER NOT NULL, qty INTEGER NOT NULL CHECK(qty > 0), provisional_cost INTEGER NOT NULL, actual_cost INTEGER NOT NULL, cost_diff INTEGER NOT NULL, journal_entry_id INTEGER, settled_at TEXT NOT NULL, user_id INTEGER, UNIQUE(layer_id, in_source_type, in_source_id))',
      );
      await d.customStatement(
        "INSERT INTO negative_stock_settlements(layer_id,in_source_type,in_source_id,qty,provisional_cost,actual_cost,cost_diff,settled_at) VALUES(1,'invoice',7,50000,250000,300000,50000,'x')",
      );
      await d.customStatement(
        "INSERT INTO equipment(code,name) VALUES('E1','تريلا')",
      );
      await d.customStatement(
        "INSERT INTO equipment_trips(equipment_id,date,kind,product_id,qty_actual,stock_state) VALUES(1,'2026-02-02','inbound',1,100000,'received')",
      );
      await d.customStatement('DROP TABLE goods_receipts');
      await d.customStatement('DROP TABLE receipt_billings');
      await d.customStatement('DROP TABLE cost_adjustments');
      await d.customStatement('DROP TABLE layer_returns');
      await d.customStatement('PRAGMA user_version = 4');
      await d.close();
      d = await AppDatabase.open(f);
      final st = await d.q1('SELECT * FROM negative_stock_settlements');
      expect(st!['qty'], 50000); // legacy row kept
      expect(st['cost_diff'], 50000);
      expect(st['in_item_id'], 0);
      await d.q('SELECT 1 FROM goods_receipts');
      await d.q('SELECT 1 FROM cost_adjustments');
      expect((await d.q("SELECT 1 FROM accounts WHERE code='2150'")).length, 1);
      final ex = await d.q('SELECT kind FROM migration_exceptions');
      expect(ex.map((e) => e['kind']), contains('legacy_trip_zero_cost'));
      expect((await d.q('PRAGMA integrity_check')).first.values.first, 'ok');
      expect(await d.q('PRAGMA foreign_key_check'), isEmpty);
      expect(
        Directory(
          '${dir.path}/backups',
        ).listSync().any((e) => e.path.contains('pre-upgrade-v4')),
        isTrue,
      );
      await d.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    },
  );

  test(
    'E04 C09: V5 database with a zero-cost legacy trip is adopted as a settleable receipt',
    () async {
      final dir = await Directory.systemTemp.createTemp('mzv6');
      final f = File('${dir.path}/m.db');
      var d = await AppDatabase.open(f);
      await d.q('SELECT 1');
      await d.customStatement("INSERT INTO units(name) VALUES('م3')");
      await d.customStatement(
        "INSERT INTO products(code,name,base_unit_id) VALUES('P1','رمل',1)",
      );
      await d.customStatement(
        "INSERT INTO equipment(code,name) VALUES('E1','تريلا')",
      );
      await d.customStatement(
        "INSERT INTO equipment_trips(equipment_id,date,kind,product_id,qty_actual,stock_state) VALUES(1,'2026-02-02','inbound',1,100000,'received')",
      );
      await d.customStatement(
        "INSERT INTO inventory_movements(product_id,date,type,qty_base,unit_cost_base,value_base,source_type,source_id,ts) VALUES(1,'2026-02-02','purchase',100000,0,0,'trip',1,'x')",
      );
      await d.customStatement(
        "INSERT INTO stock_balances(product_id,qty,value_base) VALUES(1,100000,0)",
      );
      await d.customStatement(
        'ALTER TABLE inventory_movements DROP COLUMN source_item_id',
      );
      await d.customStatement(
        'ALTER TABLE inventory_movements DROP COLUMN cost_basis',
      );
      // an old file has neither the column nor its index
      await d.customStatement('DROP INDEX idx_im_reverses');
      await d.customStatement(
        'ALTER TABLE inventory_movements DROP COLUMN reverses_id',
      );
      await d.customStatement('PRAGMA user_version = 5');
      await d.close();
      d = await AppDatabase.open(f);
      final gr = await d.q1('SELECT * FROM goods_receipts');
      expect(gr, isNotNull);
      expect(gr!['trip_id'], 1);
      expect(gr['qty_received'], 100000);
      expect(gr['status'], 'unbilled');
      // quantity untouched: no reversal / re-entry
      expect(
        (await d.q1('SELECT COUNT(*) n FROM inventory_movements'))!['n'],
        1,
      );
      final ex = await d.q(
        "SELECT status FROM migration_exceptions WHERE kind='legacy_trip_zero_cost'",
      );
      expect(ex.every((e) => e['status'] == 'resolved'), isTrue);
      await d.q(
        'SELECT source_item_id,cost_basis,reverses_id FROM inventory_movements',
      );
      expect((await d.q('PRAGMA integrity_check')).first.values.first, 'ok');
      expect(await d.q('PRAGMA foreign_key_check'), isEmpty);
      await d.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    },
  );
}
