import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'seed.dart';

part 'app_database.g.dart';

typedef DRow = Map<String, Object?>;

@DriftDatabase(include: {'schema.drift'})
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e, {this.file});
  final File? file;

  static const currentVersion = 3;

  static Future<AppDatabase> open(File f) async {
    await f.parent.create(recursive: true);
    final exec = NativeDatabase.createInBackground(
      f,
      setup: (raw) {
        raw.execute('PRAGMA journal_mode = WAL;');
        raw.execute('PRAGMA synchronous = NORMAL;');
        raw.execute('PRAGMA busy_timeout = 5000;');
      },
    );
    return AppDatabase(exec, file: f);
  }

  factory AppDatabase.memory() => AppDatabase(NativeDatabase.memory());

  @override
  int get schemaVersion => currentVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await seedFoundation(this);
    },
    onUpgrade: (m, from, to) async {
      // Safety copy before any upgrade (consistent snapshot, WAL-safe).
      if (file != null) {
        final dir = Directory(p.join(file!.parent.path, 'backups'));
        await dir.create(recursive: true);
        final out = p.join(
          dir.path,
          'pre-upgrade-v$from-${DateTime.now().millisecondsSinceEpoch}.db',
        );
        await customStatement("VACUUM INTO '${out.replaceAll("'", "''")}'");
      }
      if (from < 2) {
        await customStatement(
          "CREATE TABLE IF NOT EXISTS custody_txns (id INTEGER PRIMARY KEY AUTOINCREMENT, number INTEGER NOT NULL, fiscal_year INTEGER NOT NULL, date TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('issue','expense','return','reimburse')), employee_id INTEGER NOT NULL REFERENCES employees(id), cashbox_id INTEGER REFERENCES cashboxes(id), currency_code TEXT NOT NULL REFERENCES currencies(code), amount INTEGER NOT NULL CHECK(amount > 0), rate INTEGER NOT NULL DEFAULT 10000000000 CHECK(rate > 0), expense_type_id INTEGER REFERENCES expense_types(id), equipment_id INTEGER, status TEXT NOT NULL DEFAULT 'posted' CHECK(status IN ('posted','cancelled')), description TEXT, created_by INTEGER, created_at TEXT NOT NULL, cancelled_at TEXT, UNIQUE(fiscal_year, number))",
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_custody_emp ON custody_txns(employee_id, date)',
        );
        await customStatement(
          "INSERT OR IGNORE INTO accounts(code,name,type,is_system) VALUES('1310','عهد الموظفين','asset',1)",
        );
      }
      if (from < 3) {
        Future<void> addCol(String t, String c, String def) async {
          final cols = await customSelect('PRAGMA table_info($t)').get();
          if (!cols.any((r) => r.data['name'] == c)) {
            await customStatement('ALTER TABLE $t ADD COLUMN $c $def');
          }
        }

        await addCol('users', 'failed_attempts', 'INTEGER NOT NULL DEFAULT 0');
        await addCol('users', 'locked_until', 'TEXT');
        await addCol(
          'product_units',
          'factor_confirmed',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await addCol('product_units', 'active', 'INTEGER NOT NULL DEFAULT 1');
        await addCol(
          'invoice_items',
          'alloc_discount',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await addCol(
          'invoice_items',
          'cost_value',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await addCol('invoices', 'request_hash', 'TEXT');
        await addCol('invoices', 'corrects_id', 'INTEGER');
        await addCol('invoices', 'corrected_by_id', 'INTEGER');
        await addCol('cash_closings', 'reason', 'TEXT');
        await addCol('cash_closings', 'adjustment_voucher_id', 'INTEGER');
        await addCol('equipment_rentals', 'request_key', 'TEXT');
        await addCol('equipment_rentals', 'request_hash', 'TEXT');
        await addCol('custody_txns', 'request_key', 'TEXT');
        await addCol('custody_txns', 'request_hash', 'TEXT');
        await addCol('vouchers', 'request_hash', 'TEXT');
        await addCol(
          'contacts',
          'currency_code',
          'TEXT REFERENCES currencies(code)',
        );
        await addCol(
          'equipment_trips',
          'stock_state',
          "TEXT NOT NULL DEFAULT 'none'",
        );
        await addCol('employees', 'off_days', "TEXT NOT NULL DEFAULT '5'");
        await customStatement(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_rent_reqkey ON equipment_rentals(request_key) WHERE request_key IS NOT NULL',
        );
        await customStatement(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_custody_reqkey ON custody_txns(request_key) WHERE request_key IS NOT NULL',
        );
        // Conversion factors already in use stay confirmed (history untouched).
        await customStatement('UPDATE product_units SET factor_confirmed=1');
        // Legacy items: derive allocated discount and actual cost value.
        await customStatement(
          "UPDATE invoice_items SET cost_value=COALESCE((SELECT ABS(SUM(m.value_base)) FROM inventory_movements m WHERE m.source_type='invoice' AND m.source_id=invoice_items.invoice_id AND m.product_id=invoice_items.product_id),0) WHERE cost_value=0 AND invoice_id IN (SELECT id FROM invoices WHERE doc_type IN ('sale','sale_return'))",
        );
        await customStatement(
          "UPDATE invoice_items SET alloc_discount=COALESCE((SELECT CASE WHEN v.subtotal>0 THEN CAST(ROUND(v.discount*1.0*invoice_items.line_total/v.subtotal) AS INTEGER) ELSE 0 END FROM invoices v WHERE v.id=invoice_items.invoice_id),0) WHERE alloc_discount=0",
        );
        // Granular treasury / custody permissions: managers get all, others the minimum.
        const gran = [
          'treasury.receipt',
          'treasury.payment',
          'treasury.expense',
          'treasury.advance',
          'treasury.wage',
          'treasury.transfer',
          'treasury.exchange',
          'treasury.adjustment',
          'treasury.close',
          'treasury.capital',
          'treasury.drawing',
          'custody.issue',
          'custody.settle',
        ];
        for (final g in gran) {
          await customStatement(
            "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT id,'$g' FROM roles WHERE name='المدير'",
          );
          if (g != 'treasury.capital' && g != 'treasury.drawing') {
            await customStatement(
              "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT id,'$g' FROM roles WHERE name='المحاسب'",
            );
          }
        }
        await customStatement(
          "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT role_id,'treasury.receipt' FROM role_permissions WHERE permission='treasury:add'",
        );
        await customStatement(
          "DELETE FROM role_permissions WHERE permission='treasury:add' AND role_id IN (SELECT id FROM roles WHERE name='البائع')",
        );
      }
    },
    beforeOpen: (d) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  static Variable _v(Object? o) {
    if (o == null) return const Variable<Object>(null);
    if (o is bool) return Variable.withInt(o ? 1 : 0);
    if (o is int) return Variable.withInt(o);
    if (o is String) return Variable.withString(o);
    throw ArgumentError('Unsupported SQL arg ${o.runtimeType}');
  }

  /// Parameterized SELECT.
  Future<List<DRow>> q(String sql, [List<Object?> args = const []]) async {
    final r = await customSelect(sql, variables: args.map(_v).toList()).get();
    return r.map((e) => e.data).toList();
  }

  Future<DRow?> q1(String sql, [List<Object?> args = const []]) async {
    final r = await q(sql, args);
    return r.isEmpty ? null : r.first;
  }

  Future<int> scalarInt(String sql, [List<Object?> args = const []]) async {
    final r = await q1(sql, args);
    if (r == null || r.isEmpty) return 0;
    return (r.values.first as int?) ?? 0;
  }

  /// Parameterized write. Returns last insert id for INSERTs.
  Future<int> ins(String sql, [List<Object?> args = const []]) =>
      customInsert(sql, variables: args.map(_v).toList());

  Future<int> upd(String sql, [List<Object?> args = const []]) => customUpdate(
    sql,
    variables: args.map(_v).toList(),
    updateKind: UpdateKind.update,
  );

  /// Consistent online backup using VACUUM INTO (safe with WAL).
  Future<void> backupTo(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
    await customStatement("VACUUM INTO '${path.replaceAll("'", "''")}'");
  }
}
