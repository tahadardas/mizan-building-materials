// Upgrades databases built from the ACTUAL schema.drift of V3..V6 (taken from
// git history into test/fixtures), filled with business data.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  for (final v in [3, 4, 5, 6]) {
    test('real V$v schema with data upgrades safely to V7', () async {
      final dir = await Directory.systemTemp.createTemp('mzold$v');
      final f = File('${dir.path}/m.db');
      final raw = sqlite3.open(f.path);
      for (final stmt in File(
        'test/fixtures/schema_v$v.sql',
      ).readAsStringSync().split(RegExp(r';\s*\r?\n'))) {
        if (stmt.trim().isNotEmpty) raw.execute(stmt);
      }
      bool has(String t) => raw.select(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",
        [t],
      ).isNotEmpty;
      void ins(String t, Map<String, Object?> values) {
        if (!has(t)) return;
        final row = {...values};
        for (final c in raw.select('PRAGMA table_info($t)')) {
          final n = c['name'] as String;
          if (c['notnull'] == 1 &&
              c['dflt_value'] == null &&
              c['pk'] == 0 &&
              !row.containsKey(n)) {
            row[n] = (c['type'] as String).contains('INT') ? 1 : 'x';
          }
        }
        raw.execute(
          'INSERT INTO $t(${row.keys.join(',')}) VALUES(${List.filled(row.length, '?').join(',')})',
          row.values.toList(),
        );
      }

      ins('currencies', {
        'code': 'USD',
        'name': 'دولار',
        'symbol': r'$',
        'is_base': 1,
      });
      ins('currencies', {'code': 'SYP', 'name': 'ليرة', 'symbol': 'ل.س'});
      ins('roles', {'id': 1, 'name': 'المدير'});
      ins('users', {
        'id': 1,
        'username': 'admin',
        'full_name': 'م',
        'password_hash': 'x',
        'role_id': 1,
      });
      ins('units', {'id': 1, 'name': 'متر مكعب'});
      ins('products', {
        'id': 1,
        'code': 'P1',
        'name': 'رمل',
        'base_unit_id': 1,
      });
      ins('contacts', {'id': 1, 'code': 'C1', 'name': 'زبون قديم'});
      ins('contacts', {
        'id': 2,
        'code': 'S1',
        'name': 'مورد قديم',
        'is_customer': 0,
        'is_supplier': 1,
      });
      ins('cashboxes', {
        'id': 1,
        'name': 'صندوق الدولار',
        'currency_code': 'USD',
      });
      var a = 0;
      for (final (code, type) in [
        ('1010', 'asset'),
        ('1100', 'asset'),
        ('1200', 'asset'),
        ('2100', 'liability'),
        ('3000', 'equity'),
        ('4100', 'revenue'),
        ('5100', 'expense'),
      ]) {
        ins('accounts', {'id': ++a, 'code': code, 'name': code, 'type': type});
      }
      var entry = 0;
      void journal(
        String src,
        int id,
        List<(int, int, int, int?, int?)> lines,
      ) {
        ins('journal_entries', {
          'id': ++entry,
          'entry_no': entry,
          'date': '2026-01-05',
          'source_type': src,
          'source_id': id,
          'ts': 'x',
        });
        for (final (acct, dr, cr, contact, box) in lines) {
          ins('journal_lines', {
            'entry_id': entry,
            'account_id': acct,
            'debit_base': dr,
            'credit_base': cr,
            'currency_code': 'USD',
            'debit_orig': dr,
            'credit_orig': cr,
            'contact_id': contact,
            'cashbox_id': box,
          });
        }
      }

      void invoice(int id, String type, int contact, int total, int paid) =>
          ins('invoices', {
            'id': id,
            'doc_type': type,
            'number': id,
            'fiscal_year': 2026,
            'date': '2026-01-05',
            'status': 'posted',
            'contact_id': contact,
            'currency_code': 'USD',
            'total': total,
            'subtotal': total,
            'paid': paid,
            'remaining': total - paid,
            'created_at': 'x',
          });
      void item(int id, int inv, int qty, int price, int total) =>
          ins('invoice_items', {
            'id': id,
            'invoice_id': inv,
            'product_id': 1,
            'unit_id': 1,
            'qty': qty,
            'factor': 10000,
            'qty_base': qty,
            'unit_price': price,
            'line_total': total,
          });
      void move(String type, int qty, int value, int src) =>
          ins('inventory_movements', {
            'product_id': 1,
            'date': '2026-01-05',
            'type': type,
            'qty_base': qty,
            'value_base': value,
            'source_type': 'invoice',
            'source_id': src,
            'ts': 'x',
          });

      // buy 10 for 50 on credit, sell 12 for 108 on credit (2 negative at 5),
      // then the customer returns 1
      invoice(1, 'purchase', 2, 500000, 0);
      item(1, 1, 100000, 50000, 500000);
      move('purchase', 100000, 500000, 1);
      journal('invoice', 1, [
        (2, 500000, 0, null, null),
        (4, 0, 500000, 2, null),
      ]);
      invoice(2, 'sale', 1, 1080000, 0);
      item(2, 2, 120000, 90000, 1080000);
      move('sale', -120000, -600000, 2);
      journal('invoice', 2, [
        (3, 1080000, 0, 1, null),
        (6, 0, 1080000, null, null),
        (7, 600000, 0, null, null),
        (2, 0, 600000, null, null),
      ]);
      invoice(3, 'sale_return', 1, 90000, 0);
      item(3, 3, 10000, 90000, 90000);
      move('sale_return', 10000, 50000, 3);
      journal('invoice', 3, [
        (6, 90000, 0, null, null),
        (3, 0, 90000, 1, null),
        (2, 50000, 0, null, null),
        (7, 0, 50000, null, null),
      ]);
      ins('stock_balances', {
        'product_id': 1,
        'qty': -10000,
        'value_base': -50000,
      });
      ins('negative_stock_layers', {
        'product_id': 1,
        'source_invoice_id': 2,
        'source_invoice_item_id': 2,
        'sale_date': '2026-01-05',
        'original_negative_qty': 20000,
        'remaining_negative_qty': 10000,
        'provisional_unit_cost': 50000,
        'remaining_provisional_cost': 50000,
        'status': 'partial',
      });
      // capital into the cash box
      journal('manual', 1, [
        (1, 1000000, 0, null, 1),
        (5, 0, 1000000, null, null),
      ]);
      // payroll and custody records
      ins('employees', {
        'id': 1,
        'code': 'E1',
        'name': 'عامل',
        'currency_code': 'USD',
      });
      ins('payroll_entries', {
        'number': 1,
        'fiscal_year': 2026,
        'employee_id': 1,
        'start_date': '2026-01-01',
        'end_date': '2026-01-07',
        'pay_system': 'daily',
        'status': 'posted',
        'currency_code': 'USD',
        'created_at': 'x',
      });
      ins('custody_txns', {
        'number': 1,
        'fiscal_year': 2026,
        'date': '2026-01-05',
        'kind': 'issue',
        'employee_id': 1,
        'cashbox_id': 1,
        'currency_code': 'USD',
        'amount': 100,
        'created_at': 'x',
      });
      final before = {
        for (final t in [
          'invoices',
          'invoice_items',
          'inventory_movements',
          'journal_lines',
          'payroll_entries',
          'custody_txns',
          'negative_stock_layers',
        ])
          if (has(t)) t: raw.select('SELECT COUNT(*) c FROM $t').first['c'],
      };
      raw.execute('PRAGMA user_version = $v');
      raw.close();

      final db = await AppDatabase.open(f);
      expect((await db.q1('PRAGMA user_version'))!.values.first, AppDatabase.currentVersion);
      for (final e in before.entries) {
        expect(
          (await db.q1('SELECT COUNT(*) c FROM ${e.key}'))!['c'],
          e.value,
          reason: e.key,
        );
      }
      expect(await db.structuralProblems(), isEmpty);
      final bal = await db.q1(
        'SELECT SUM(debit_base)-SUM(credit_base) d FROM journal_lines',
      );
      expect(bal!['d'], 0);
      expect((await db.q1('SELECT qty,value_base FROM stock_balances'))!, {
        'qty': -10000,
        'value_base': -50000,
      });
      expect(
        (await db.q1("SELECT name FROM contacts WHERE code='C1'"))!['name'],
        'زبون قديم',
      );
      // new V7 objects are usable
      await db.q('SELECT account FROM cost_adjustments');
      await db.q('SELECT request_key FROM equipment_trips');
      await db.q('SELECT * FROM trip_allocations');
      expect(Directory('${dir.path}/backups').listSync(), isNotEmpty);
      await db.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
  }

  test('a broken reference is reported as structural damage', () async {
    final dir = await Directory.systemTemp.createTemp('mzbad');
    final f = File('${dir.path}/m.db');
    var db = await AppDatabase.open(f);
    expect(await db.structuralProblems(), isEmpty);
    await db.close();
    final raw = sqlite3.open(f.path);
    raw.execute('PRAGMA foreign_keys = OFF');
    raw.execute(
      "INSERT INTO product_units(product_id,unit_id,factor) VALUES(999,999,1)",
    );
    raw.close();
    db = await AppDatabase.open(f);
    expect(await db.structuralProblems(), isNotEmpty);
    await db.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
}
