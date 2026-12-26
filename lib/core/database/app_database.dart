import 'package:sqlite3/sqlite3.dart' show AllowedArgumentCount, Database;
import '../widgets/grid_model.dart' show fold;
import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import '../fixed.dart';
import 'seed.dart';

part 'app_database.g.dart';

typedef DRow = Map<String, Object?>;

@DriftDatabase(include: {'schema.drift'})
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e, {this.file});
  final File? file;

  static const currentVersion = 10;

  static Future<AppDatabase> open(File f) async {
    await f.parent.create(recursive: true);
    final exec = NativeDatabase.createInBackground(
      f,
      setup: (raw) {
        raw.execute('PRAGMA journal_mode = WAL;');
        raw.execute('PRAGMA synchronous = NORMAL;');
        raw.execute('PRAGMA busy_timeout = 5000;');
        _functions(raw);
      },
    );
    return AppDatabase(exec, file: f);
  }

  factory AppDatabase.memory() =>
      AppDatabase(NativeDatabase.memory(setup: _functions));

  /// SQL functions the lists search with.
  static void _functions(Database raw) {
    raw.createFunction(
      functionName: 'fold',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => args[0] == null ? '' : fold('${args[0]}'),
    );
    // an amount or quantity (1e4) as a number to search in: 1500, 12.5
    raw.createFunction(
      functionName: 'shown_num',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) {
        final v = args[0];
        return v is int ? Fx.qty(v) : '';
      },
    );
    raw.createFunction(
      functionName: 'shown_rate',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) {
        final v = args[0];
        return v is int ? Fx.fmt(v, Fx.rScale, trim: true) : '';
      },
    );
    // a screen's search box: has(name,'%احمد%') finds أحمد too
    raw.createFunction(
      functionName: 'has',
      argumentCount: const AllowedArgumentCount(2),
      deterministic: true,
      function: (args) {
        if (args[0] == null) return 0;
        var p = '${args[1] ?? ''}';
        if (p.startsWith('%')) p = p.substring(1);
        if (p.endsWith('%')) p = p.substring(0, p.length - 1);
        return fold('${args[0]}').contains(fold(p)) ? 1 : 0;
      },
    );
  }

  /// Structural damage that makes the file unsafe for business use (empty
  /// list = sound). Checked on every start, before anything may be written.
  Future<List<String>> structuralProblems() async {
    final out = <String>[];
    final ic = await customSelect('PRAGMA integrity_check').get();
    if (ic.isEmpty || ic.first.data.values.first != 'ok') {
      out.add('integrity_check: ${ic.firstOrNull?.data.values.first}');
    }
    // a table left behind by an upgrade that stopped half way
    final left = await customSelect(
      "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE '%!_old' ESCAPE '!'",
    ).get();
    for (final r in left) {
      out.add('ترقية سابقة لم تكتمل: الجدول ${r.data['name']}');
    }
    final fk = await customSelect('PRAGMA foreign_key_check').get();
    for (final r in fk.take(10)) {
      out.add(
        'foreign_key: ${r.data['table']} صف ${r.data['rowid']} - ${r.data['parent']}',
      );
    }
    return out;
  }

  @override
  int get schemaVersion => currentVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await seedFoundation(this);
    },
    onUpgrade: (m, from, to) async {
      // a file from a newer program is left exactly as it is
      if (from > currentVersion) {
        throw StateError(
          'قاعدة البيانات من إصدار أحدث (V$from). حدّث البرنامج؛ لم يُغيَّر شيء.',
        );
      }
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
      // all of the upgrade or none of it
      await transaction(() async {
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

          await addCol(
            'users',
            'failed_attempts',
            'INTEGER NOT NULL DEFAULT 0',
          );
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
          // Only the base unit (factor 1) is auto-confirmed; every other factor
          // needs the manager's approval before it is used in new documents.
          await customStatement(
            'UPDATE product_units SET factor_confirmed=1 WHERE factor=100000000',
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
        if (from < 4) {
          await _migrateV4();
        }
        if (from < 5) {
          await _migrateV5();
        }
        if (from < 6) {
          await _migrateV6();
        }
        if (from < 7) {
          await _migrateV7();
        }
        // V8 adds what _ensureColumns makes: wage history, the transport cost
        // account and the indexes of the party ledgers. V9 adds the tables of
        // print templates and of issued, signed documents; no row is changed.
        // V10 adds where a line's price came from and the party's balance when
        // the invoice was issued; old rows stay without either.
        if (from < 10) {
          await _ensureColumns();
          // deleting posted documents is no longer a choice the program offers
          await customStatement(
            "UPDATE app_settings SET svalue='0' WHERE skey='allow_delete_posted'",
          );
        }
      });
    },
    beforeOpen: (d) async {
      await _ensureColumns();
      await transaction(_ensureLevies);
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// Accounts and expense types for taxes and municipal fines. The types are
  /// created once: renaming or stopping them later is the user's choice.
  Future<void> _ensureLevies() async {
    await _ensureLevyTypes();
    await _ensureOutsideType();
    await _linkExpenseTypes();
  }

  /// Every expense type is an account of the chart: a sub-account of its
  /// category's account. What was posted before stays where it is.
  Future<void> _linkExpenseTypes() async {
    final row = await customSelect(
      "SELECT svalue FROM app_settings WHERE skey='levy_types'",
    ).getSingleOrNull();
    final map = <String, Object?>{
      if (row != null) ...jsonDecode(row.data['svalue'] as String) as Map,
    };
    final types = await customSelect(
      'SELECT id,name,category FROM expense_types ORDER BY id',
    ).get();
    var added = false;
    for (final t in types) {
      final id = '${t.data['id']}';
      if (map.containsKey(id)) continue;
      final parent =
          const {'labor': '5200', 'equipment': '5300'}[t.data['category']] ??
          '5400';
      final last = await customSelect(
        "SELECT MAX(CAST(code AS INTEGER)) m FROM accounts WHERE code LIKE '$parent%' AND length(code)=6",
      ).getSingle();
      final code =
          '${(last.data['m'] as int? ?? int.parse('${parent}00')) + 1}';
      await customStatement(
        "INSERT INTO accounts(code,name,type,is_system) VALUES(?,?,'expense',0)",
        [code, t.data['name']],
      );
      map[id] = code;
      added = true;
    }
    if (added) {
      await customStatement(
        "INSERT OR REPLACE INTO app_settings(skey,svalue) VALUES('levy_types',?)",
        [jsonEncode(map)],
      );
    }
  }

  /// Money paid for what an earlier management left behind: an expense type
  /// whose account is equity, so it leaves the box and never touches profit.
  Future<void> _ensureOutsideType() async {
    const name = 'مصروف إدارة سابقة (خارج الأرباح)';
    await customStatement(
      "INSERT OR IGNORE INTO accounts(code,name,type,is_system) VALUES('3500','مصاريف إدارة سابقة (خارج الأرباح)','equity',1)",
    );
    var type = await customSelect(
      "SELECT id FROM expense_types WHERE name='$name'",
    ).getSingleOrNull();
    if (type == null) {
      await customStatement(
        "INSERT INTO expense_types(name,category) VALUES('$name','general')",
      );
      type = await customSelect(
        "SELECT id FROM expense_types WHERE name='$name'",
      ).getSingle();
    }
    final row = await customSelect(
      "SELECT svalue FROM app_settings WHERE skey='levy_types'",
    ).getSingleOrNull();
    final map = <String, Object?>{
      if (row != null) ...jsonDecode(row.data['svalue'] as String) as Map,
    };
    if (map['${type.data['id']}'] == '3500') return;
    map['${type.data['id']}'] = '3500';
    await customStatement(
      "INSERT OR REPLACE INTO app_settings(skey,svalue) VALUES('levy_types',?)",
      [jsonEncode(map)],
    );
  }

  Future<void> _ensureLevyTypes() async {
    for (final e in const [
      ('5800', 'الضرائب والرسوم'),
      ('5810', 'المخالفات والغرامات'),
    ]) {
      await customStatement(
        "INSERT OR IGNORE INTO accounts(code,name,type,is_system) VALUES('${e.$1}','${e.$2}','expense',1)",
      );
    }
    final done = await customSelect(
      "SELECT 1 FROM app_settings WHERE skey='levy_types'",
    ).get();
    if (done.isNotEmpty) return;
    final map = <String>[];
    for (final e in const [
      ('ضريبة أو رسم', '5800'),
      ('مخالفة بلدية أو غرامة', '5810'),
    ]) {
      await customStatement(
        "INSERT OR IGNORE INTO expense_types(name,category) VALUES('${e.$1}','general')",
      );
      final r = await customSelect(
        "SELECT id FROM expense_types WHERE name='${e.$1}'",
      ).getSingle();
      map.add('"${r.data['id']}":"${e.$2}"');
    }
    await customStatement(
      "INSERT INTO app_settings(skey,svalue) VALUES('levy_types','{${map.join(',')}}')",
    );
  }

  /// Self-healing for columns added after a user's database was created
  /// (idempotent; runs on every open, never touches data).
  /// Print templates and their pictures, and what was issued and signed. An
  /// issued record's content never changes: a later edit is a new version.
  Future<void> _ensurePrintTables() async {
    for (final sql in const [
      'CREATE TABLE IF NOT EXISTS print_templates (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, kind TEXT NOT NULL, json TEXT NOT NULL, is_default INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, UNIQUE(kind, name))',
      'CREATE TABLE IF NOT EXISTS print_template_versions (id INTEGER PRIMARY KEY AUTOINCREMENT, template_id INTEGER NOT NULL REFERENCES print_templates(id) ON DELETE CASCADE, json TEXT NOT NULL, saved_at TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS print_assets (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, mime TEXT NOT NULL, data BLOB NOT NULL, created_at TEXT NOT NULL)',
      // the private key is sealed by Windows for this account; null for a key
      // that is only known to verify with
      'CREATE TABLE IF NOT EXISTS signing_keys (key_id TEXT PRIMARY KEY, issuer_id TEXT NOT NULL, public_key BLOB NOT NULL, private_sealed BLOB, created_at TEXT NOT NULL, retired_at TEXT)',
      'CREATE TABLE IF NOT EXISTS document_issues (id INTEGER PRIMARY KEY AUTOINCREMENT, uuid TEXT NOT NULL UNIQUE, doc_type TEXT NOT NULL, ref TEXT NOT NULL, number TEXT NOT NULL, fiscal_year INTEGER NOT NULL, version INTEGER NOT NULL, key_id TEXT NOT NULL REFERENCES signing_keys(key_id), payload TEXT NOT NULL, hash TEXT NOT NULL, signature BLOB NOT NULL, short_code TEXT NOT NULL, issued_at TEXT NOT NULL, issued_by INTEGER, superseded_by INTEGER, cancelled_at TEXT, print_count INTEGER NOT NULL DEFAULT 0, UNIQUE(doc_type, ref, version))',
      'CREATE INDEX IF NOT EXISTS idx_issue_code ON document_issues(short_code)',
      "CREATE TRIGGER IF NOT EXISTS issue_content_fixed BEFORE UPDATE OF uuid, doc_type, ref, number, fiscal_year, version, key_id, payload, hash, signature, short_code, issued_at ON document_issues BEGIN SELECT RAISE(ABORT, 'issued document is immutable'); END",
      "CREATE TRIGGER IF NOT EXISTS issue_kept BEFORE DELETE ON document_issues BEGIN SELECT RAISE(ABORT, 'issued document is immutable'); END",
    ]) {
      await customStatement(sql);
    }
  }

  Future<void> _ensureColumns() async {
    await _ensurePrintTables();
    // own transport charged into stock, against the truck's expenses
    await customStatement(
      "INSERT INTO accounts(code,name,type) SELECT '5390','أجرة نقل داخلي محمّلة على المخزون','expense' WHERE EXISTS(SELECT 1 FROM accounts) AND NOT EXISTS(SELECT 1 FROM accounts WHERE code='5390')",
    );
    // wages a worker had before a change, for periods that ended before it
    await customStatement(
      'CREATE TABLE IF NOT EXISTS wage_history (id INTEGER PRIMARY KEY AUTOINCREMENT, employee_id INTEGER NOT NULL, until TEXT NOT NULL, wage INTEGER NOT NULL)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS equipment_assets (id INTEGER PRIMARY KEY AUTOINCREMENT, equipment_id INTEGER NOT NULL REFERENCES equipment(id), cost INTEGER NOT NULL, salvage INTEGER NOT NULL DEFAULT 0, months INTEGER NOT NULL CHECK(months > 0), start TEXT NOT NULL, in_books INTEGER NOT NULL DEFAULT 1, active INTEGER NOT NULL DEFAULT 1)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS depreciation_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, asset_id INTEGER NOT NULL REFERENCES equipment_assets(id), month TEXT NOT NULL, date TEXT NOT NULL, amount INTEGER NOT NULL, UNIQUE(asset_id, month))',
    );
    await customStatement(
      "CREATE TABLE IF NOT EXISTS cheques (id INTEGER PRIMARY KEY AUTOINCREMENT, incoming INTEGER NOT NULL, number TEXT NOT NULL DEFAULT '', bank TEXT NOT NULL DEFAULT '', date TEXT NOT NULL, due TEXT NOT NULL, currency_code TEXT NOT NULL REFERENCES currencies(code), amount INTEGER NOT NULL CHECK(amount > 0), rate INTEGER NOT NULL, contact_id INTEGER NOT NULL REFERENCES contacts(id), status TEXT NOT NULL DEFAULT 'pending', voucher_id INTEGER, settle_voucher_id INTEGER)",
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS attachments (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref TEXT NOT NULL, name TEXT NOT NULL, data BLOB NOT NULL, size INTEGER NOT NULL, created_by INTEGER, created_at TEXT NOT NULL)',
    );
    // goods handed over against a sale
    await customStatement(
      "CREATE TABLE IF NOT EXISTS delivery_notes (id INTEGER PRIMARY KEY AUTOINCREMENT, number INTEGER NOT NULL, fiscal_year INTEGER NOT NULL, date TEXT NOT NULL, invoice_year INTEGER NOT NULL, invoice_number INTEGER NOT NULL, receiver TEXT NOT NULL DEFAULT '', driver TEXT NOT NULL DEFAULT '', vehicle TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'posted', created_by INTEGER, created_at TEXT NOT NULL)",
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS delivery_lines (id INTEGER PRIMARY KEY AUTOINCREMENT, note_id INTEGER NOT NULL REFERENCES delivery_notes(id), product_id INTEGER NOT NULL REFERENCES products(id), qty_base INTEGER NOT NULL CHECK(qty_base > 0))',
    );
    await customStatement(
      "CREATE TABLE IF NOT EXISTS migration_exceptions (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref TEXT, detail TEXT, created_at TEXT NOT NULL)",
    );
    const wanted = {
      'contacts': [
        ('currency_code', 'TEXT REFERENCES currencies(code)'),
        ('credit_limit', 'INTEGER'),
        ('credit_days', 'INTEGER'),
      ],
      // daily, weekly, monthly or per trip; pay_system only knows the first two
      'employees': [
        ('pay_mode', 'TEXT'),
        ('trip_rate', 'INTEGER NOT NULL DEFAULT 0'),
      ],
      // the worker who drove the center's truck for a purchase
      'invoices': [
        ('balance_before', 'INTEGER'),
        ('driver_id', 'INTEGER'),
        ('driver_trips', 'INTEGER NOT NULL DEFAULT 0'),
        ('driver_rate', 'INTEGER NOT NULL DEFAULT 0'),
        // pay depends on where the load went, and may not be in the
        // invoice's currency
        ('driver_area', 'TEXT'),
        ('driver_currency', 'TEXT'),
        ('driver_fx', 'INTEGER'),
      ],
      'equipment_trips': [
        ('stock_state', "TEXT NOT NULL DEFAULT 'none'"),
        ('request_key', 'TEXT'),
        ('request_hash', 'TEXT'),
      ],
      'migration_exceptions': [
        ('status', "TEXT NOT NULL DEFAULT 'open'"),
        ('resolution', 'TEXT'),
        ('resolved_by', 'INTEGER'),
        ('resolved_at', 'TEXT'),
      ],
      'equipment_rentals': [('discount', 'INTEGER NOT NULL DEFAULT 0')],
      'equipment_expenses': [
        ('request_key', 'TEXT'),
        ('request_hash', 'TEXT'),
        // an oil change or repair: what it was made of and who did it
        ('labor', 'INTEGER NOT NULL DEFAULT 0'),
        ('parts', 'INTEGER NOT NULL DEFAULT 0'),
        ('parts_note', 'TEXT'),
        ('workshop', 'TEXT'),
        ('done_by', 'TEXT'),
        ('bill_no', 'TEXT'),
      ],
      'cost_adjustments': [('account', "TEXT NOT NULL DEFAULT '5100'")],
      'invoice_items': [('price_source', 'TEXT')],
      'inventory_movements': [
        ('source_item_id', 'INTEGER'),
        ('cost_basis', 'TEXT'),
        ('reverses_id', 'INTEGER'),
      ],
    };
    for (final e in wanted.entries) {
      final cols = (await customSelect(
        'PRAGMA table_info(${e.key})',
      ).get()).map((r) => r.read<String>('name')).toSet();
      if (cols.isEmpty) continue;
      for (final c in e.value) {
        if (!cols.contains(c.$1)) {
          await customStatement(
            'ALTER TABLE ${e.key} ADD COLUMN ${c.$1} ${c.$2}',
          );
        }
      }
    }
    // after the columns: an old file gets some of the indexed ones just above
    for (final ix in const [
      // every lookup of a document's entry goes through this one
      ('idx_je_source', 'journal_entries(source_type, source_id)'),
      ('idx_ii_original', 'invoice_items(original_item_id)'),
      ('idx_im_reverses', 'inventory_movements(reverses_id)'),
      ('idx_jl_cashbox', 'journal_lines(account_id, cashbox_id)'),
      ('idx_jl_employee', 'journal_lines(account_id, employee_id)'),
      ('idx_jl_equipment', 'journal_lines(equipment_id)'),
      ('idx_vouchers_contact', 'vouchers(contact_id)'),
      ('idx_vouchers_employee', 'vouchers(employee_id)'),
    ]) {
      await customStatement('CREATE INDEX IF NOT EXISTS ${ix.$1} ON ${ix.$2}');
    }
    await customStatement(
      'UPDATE employees SET pay_mode=pay_system WHERE pay_mode IS NULL',
    );
  }

  /// V5: settlement identity per receipt item, GRNI (unbilled quarry
  /// receipts), cost adjustments as separate records.
  Future<void> _migrateV5() async {
    await customStatement(
      "CREATE TABLE IF NOT EXISTS migration_exceptions (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref TEXT, detail TEXT, created_at TEXT NOT NULL)",
    );
    final cols = await customSelect(
      'PRAGMA table_info(negative_stock_settlements)',
    ).get();
    if (cols.isNotEmpty && !cols.any((r) => r.data['name'] == 'in_item_id')) {
      await customStatement(
        'ALTER TABLE negative_stock_settlements RENAME TO nss_old',
      );
      await customStatement('DROP INDEX IF EXISTS idx_nss_src');
      await customStatement(
        "CREATE TABLE negative_stock_settlements (id INTEGER PRIMARY KEY AUTOINCREMENT, layer_id INTEGER NOT NULL REFERENCES negative_stock_layers(id), in_source_type TEXT NOT NULL, in_source_id INTEGER NOT NULL, in_item_id INTEGER NOT NULL DEFAULT 0, qty INTEGER NOT NULL CHECK(qty > 0), provisional_cost INTEGER NOT NULL, actual_cost INTEGER NOT NULL, cost_diff INTEGER NOT NULL, journal_entry_id INTEGER, settled_at TEXT NOT NULL, user_id INTEGER, UNIQUE(layer_id, in_source_type, in_source_id, in_item_id))",
      );
      await customStatement(
        'INSERT INTO negative_stock_settlements(id,layer_id,in_source_type,in_source_id,in_item_id,qty,provisional_cost,actual_cost,cost_diff,journal_entry_id,settled_at,user_id) SELECT id,layer_id,in_source_type,in_source_id,0,qty,provisional_cost,actual_cost,cost_diff,journal_entry_id,settled_at,user_id FROM nss_old',
      );
      await customStatement('DROP TABLE nss_old');
      await customStatement(
        'CREATE INDEX idx_nss_src ON negative_stock_settlements(in_source_type, in_source_id)',
      );
    }
    for (final sql in _v5Tables) {
      await customStatement(sql);
    }
    await customStatement(
      "INSERT OR IGNORE INTO accounts(code,name,type,is_system) VALUES('2150','مواد مستلمة غير مفوترة (GRNI)','liability',1)",
    );
    // Detection only (never invents history, never posts corrections).
    final now = DateTime.now().toIso8601String();
    await customStatement(
      "INSERT INTO migration_exceptions(kind,ref,detail,created_at) SELECT 'zero_qty_with_value','product:'||product_id,'رصيد صفري يحتفظ بقيمة '||value_base,? FROM stock_balances WHERE qty=0 AND value_base<>0",
      [now],
    );
    await customStatement(
      "INSERT INTO migration_exceptions(kind,ref,detail,created_at) SELECT 'balance_ledger_mismatch','product:'||p.id,'رصيد المخزون لا يطابق سجل الحركات',? FROM products p LEFT JOIN stock_balances b ON b.product_id=p.id LEFT JOIN (SELECT product_id, SUM(qty_base) q, SUM(value_base) v FROM inventory_movements GROUP BY product_id) m ON m.product_id=p.id WHERE COALESCE(b.qty,0)<>COALESCE(m.q,0) OR COALESCE(b.value_base,0)<>COALESCE(m.v,0)",
      [now],
    );
    await customStatement(
      "INSERT INTO migration_exceptions(kind,ref,detail,created_at) SELECT 'negative_without_layer','product:'||b.product_id,'رصيد سالب بلا طبقة سالبة مفتوحة',? FROM stock_balances b WHERE b.qty<0 AND NOT EXISTS(SELECT 1 FROM negative_stock_layers l WHERE l.product_id=b.product_id AND l.status IN ('open','partial'))",
      [now],
    );
    // Legacy zero-cost trip receipts cannot be costed without inventing
    // history: record them for the manager instead of guessing.
    await customStatement(
      "INSERT INTO migration_exceptions(kind,ref,detail,created_at) SELECT 'legacy_trip_zero_cost','trip:'||id,'نقلة مستلمة قبل V1.3 بتكلفة صفرية ولم تُفوتر؛ حدّد تكلفتها الفعلية عند الفوترة',? FROM equipment_trips WHERE stock_state='received'",
      [now],
    );
  }

  static const _v5Tables = [
    "CREATE TABLE IF NOT EXISTS goods_receipts (id INTEGER PRIMARY KEY AUTOINCREMENT, trip_id INTEGER NOT NULL REFERENCES equipment_trips(id), product_id INTEGER NOT NULL REFERENCES products(id), receipt_date TEXT NOT NULL, qty_received INTEGER NOT NULL CHECK(qty_received > 0), qty_invoiced INTEGER NOT NULL DEFAULT 0, provisional_cost INTEGER NOT NULL DEFAULT 0, provisional_unit_cost INTEGER NOT NULL DEFAULT 0, cost_source TEXT NOT NULL DEFAULT 'last_cost', cost_currency TEXT, cost_rate INTEGER NOT NULL DEFAULT 10000000000, actual_cost INTEGER NOT NULL DEFAULT 0, remaining_unbilled_cost INTEGER NOT NULL DEFAULT 0, movement_id INTEGER, journal_entry_id INTEGER, status TEXT NOT NULL DEFAULT 'unbilled' CHECK(status IN ('unbilled','partial','invoiced','cancelled')), created_at TEXT NOT NULL, UNIQUE(trip_id))",
    'CREATE INDEX IF NOT EXISTS idx_gr_prod ON goods_receipts(product_id, status)',
    "CREATE TABLE IF NOT EXISTS receipt_billings (id INTEGER PRIMARY KEY AUTOINCREMENT, receipt_id INTEGER NOT NULL REFERENCES goods_receipts(id), invoice_id INTEGER NOT NULL REFERENCES invoices(id), qty INTEGER NOT NULL CHECK(qty > 0), provisional_cost INTEGER NOT NULL, actual_cost INTEGER NOT NULL, cogs_diff INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','cancelled')), created_at TEXT NOT NULL)",
    'CREATE INDEX IF NOT EXISTS idx_rb_inv ON receipt_billings(invoice_id)',
    'CREATE TABLE IF NOT EXISTS cost_adjustments (id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id), invoice_item_id INTEGER REFERENCES invoice_items(id), date TEXT NOT NULL, amount INTEGER NOT NULL, source_type TEXT NOT NULL, source_id INTEGER NOT NULL, journal_entry_id INTEGER, reason TEXT, created_at TEXT NOT NULL)',
    'CREATE INDEX IF NOT EXISTS idx_ca_item ON cost_adjustments(invoice_item_id)',
    'CREATE INDEX IF NOT EXISTS idx_ca_date ON cost_adjustments(date)',
    "CREATE TABLE IF NOT EXISTS layer_returns (id INTEGER PRIMARY KEY AUTOINCREMENT, layer_id INTEGER NOT NULL REFERENCES negative_stock_layers(id), return_invoice_id INTEGER NOT NULL REFERENCES invoices(id), qty INTEGER NOT NULL, cost INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','cancelled')), created_at TEXT NOT NULL)",
  ];

  /// V6: movement-level traceability (document item, valuation basis,
  /// reversed movement). Columns are added by [_ensureColumns]; legacy rows
  /// keep NULL (never guessed).
  Future<void> _migrateV6() async {
    await _ensureColumns();
    await customStatement(
      "CREATE TABLE IF NOT EXISTS migration_exceptions (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref TEXT, detail TEXT, created_at TEXT NOT NULL)",
    );
    await customStatement(
      "UPDATE inventory_movements SET cost_basis='cost_adjustment' WHERE type='cost_adjustment' AND cost_basis IS NULL",
    );
    await customStatement(
      "UPDATE inventory_movements SET cost_basis='reversal' WHERE type='reversal' AND cost_basis IS NULL",
    );
    // Legacy zero-cost trip receipts become settleable receipts: the quantity
    // already in the stock ledger is kept (never reversed and re-entered).
    await customStatement(legacyTripReceiptSql);
    await customStatement(
      "UPDATE migration_exceptions SET status='resolved', resolution='حُوّلت إلى استلام قابل للتسوية في V6', resolved_at=? WHERE kind='legacy_trip_zero_cost' AND status='open' AND CAST(SUBSTR(ref,6) AS INTEGER) IN (SELECT trip_id FROM goods_receipts)",
      [DateTime.now().toIso8601String()],
    );
    // Post-upgrade verification (reported, never silently repaired).
    final now = DateTime.now().toIso8601String();
    final ic = await customSelect('PRAGMA integrity_check').get();
    if (ic.isNotEmpty && ic.first.data.values.first != 'ok') {
      await customStatement(
        "INSERT INTO migration_exceptions(kind,ref,detail,created_at) VALUES('integrity_check','db',?,?)",
        ['${ic.first.data.values.first}', now],
      );
    }
    final fk = await customSelect('PRAGMA foreign_key_check').get();
    for (final r in fk.take(50)) {
      await customStatement(
        "INSERT INTO migration_exceptions(kind,ref,detail,created_at) VALUES('foreign_key',?,?,?)",
        [
          '${r.data['table']}:${r.data['rowid']}',
          'مرجع غير صالح إلى ${r.data['parent']}',
          now,
        ],
      );
    }
  }

  /// V7: effective-value corrections used by incremental re-costing. Partial
  /// billings made before V7 have no correction rows: reported, not guessed.
  Future<void> _migrateV7() async {
    // migration_exceptions and healed columns must exist before use
    await _ensureColumns();
    await customStatement(
      'CREATE TABLE IF NOT EXISTS cost_reprices (id INTEGER PRIMARY KEY AUTOINCREMENT, movement_id INTEGER NOT NULL REFERENCES inventory_movements(id), delta INTEGER NOT NULL, source_type TEXT NOT NULL, source_id INTEGER NOT NULL, created_at TEXT NOT NULL)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_cr_mov ON cost_reprices(movement_id)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS trip_allocations (id INTEGER PRIMARY KEY AUTOINCREMENT, invoice_id INTEGER NOT NULL REFERENCES invoices(id), trip_id INTEGER NOT NULL REFERENCES equipment_trips(id), qty INTEGER NOT NULL CHECK(qty >= 0), UNIQUE(invoice_id, trip_id))',
    );
    await customStatement(
      "INSERT INTO migration_exceptions(kind,ref,detail,created_at) SELECT 'partial_billing_before_v7','trip:'||trip_id,'نقلة مفوترة جزئياً قبل الإصدار 1.3.2؛ راجع تكلفتها بعد إكمال الفوترة',? FROM goods_receipts WHERE status='partial'",
      [DateTime.now().toIso8601String()],
    );
  }

  /// Adopts legacy received trips (no goods receipt) as unbilled receipts,
  /// optionally one trip only.
  static const legacyTripReceiptSql =
      "INSERT OR IGNORE INTO goods_receipts(trip_id,product_id,receipt_date,qty_received,qty_invoiced,provisional_cost,provisional_unit_cost,cost_source,actual_cost,remaining_unbilled_cost,movement_id,status,created_at) "
      "SELECT t.id,t.product_id,t.date,m.qty_base,0,m.value_base,m.unit_cost_base,'legacy',0,m.value_base,m.id,'unbilled',strftime('%Y-%m-%dT%H:%M:%S','now') "
      "FROM equipment_trips t JOIN inventory_movements m ON m.source_type='trip' AND m.source_id=t.id AND m.type='purchase' AND m.qty_base>0 "
      "WHERE t.stock_state='received' AND t.product_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM goods_receipts g WHERE g.trip_id=t.id)";

  /// V4: negative-stock layers/settlements, cost_adjustment movement type,
  /// exact historical cost/discount allocation (replaces the faulty V3 SQL).
  Future<void> _migrateV4() async {
    await customStatement(
      "CREATE TABLE IF NOT EXISTS migration_exceptions (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, ref TEXT, detail TEXT, created_at TEXT NOT NULL)",
    );
    // 1. inventory_movements: allow the value-only 'cost_adjustment' type.
    final sql =
        (await customSelect(
              "SELECT sql FROM sqlite_master WHERE type='table' AND name='inventory_movements'",
            ).getSingle()).data['sql']
            as String;
    if (!sql.contains('cost_adjustment')) {
      await customStatement(
        'ALTER TABLE inventory_movements RENAME TO inventory_movements_old',
      );
      await customStatement(
        "CREATE TABLE inventory_movements (id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id), date TEXT NOT NULL, type TEXT NOT NULL CHECK(type IN ('opening','purchase','sale','purchase_return','sale_return','count_gain','count_loss','waste','reversal','cost_adjustment')), qty_base INTEGER NOT NULL, unit_cost_base INTEGER NOT NULL DEFAULT 0, value_base INTEGER NOT NULL DEFAULT 0, source_type TEXT NOT NULL, source_id INTEGER NOT NULL, doc_no TEXT, notes TEXT, user_id INTEGER, ts TEXT NOT NULL)",
      );
      await customStatement(
        'INSERT INTO inventory_movements SELECT id,product_id,date,type,qty_base,unit_cost_base,value_base,source_type,source_id,doc_no,notes,user_id,ts FROM inventory_movements_old',
      );
      await customStatement('DROP TABLE inventory_movements_old');
      await customStatement('DROP INDEX IF EXISTS idx_im_prod');
      await customStatement('DROP INDEX IF EXISTS idx_im_src');
      await customStatement(
        'CREATE INDEX idx_im_prod ON inventory_movements(product_id, date)',
      );
      await customStatement(
        'CREATE INDEX idx_im_src ON inventory_movements(source_type, source_id)',
      );
    }
    // 2. new tables
    await customStatement(
      "CREATE TABLE IF NOT EXISTS negative_stock_layers (id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL REFERENCES products(id), source_invoice_id INTEGER REFERENCES invoices(id), source_invoice_item_id INTEGER REFERENCES invoice_items(id), source_movement_id INTEGER, sale_date TEXT NOT NULL, original_negative_qty INTEGER NOT NULL CHECK(original_negative_qty > 0), remaining_negative_qty INTEGER NOT NULL CHECK(remaining_negative_qty >= 0), provisional_unit_cost INTEGER NOT NULL DEFAULT 0, provisional_total_cost INTEGER NOT NULL DEFAULT 0, remaining_provisional_cost INTEGER NOT NULL DEFAULT 0, cost_source TEXT NOT NULL DEFAULT 'last_cost', status TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','partial','settled','cancelled')), created_at TEXT NOT NULL, created_by INTEGER)",
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_nsl_prod ON negative_stock_layers(product_id, status, sale_date, id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_nsl_item ON negative_stock_layers(source_invoice_item_id)',
    );
    await customStatement(
      "CREATE TABLE IF NOT EXISTS negative_stock_settlements (id INTEGER PRIMARY KEY AUTOINCREMENT, layer_id INTEGER NOT NULL REFERENCES negative_stock_layers(id), in_source_type TEXT NOT NULL, in_source_id INTEGER NOT NULL, qty INTEGER NOT NULL CHECK(qty > 0), provisional_cost INTEGER NOT NULL, actual_cost INTEGER NOT NULL, cost_diff INTEGER NOT NULL, journal_entry_id INTEGER, settled_at TEXT NOT NULL, user_id INTEGER, UNIQUE(layer_id, in_source_type, in_source_id))",
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_nss_src ON negative_stock_settlements(in_source_type, in_source_id)',
    );
    final ic = await customSelect('PRAGMA table_info(invoice_items)').get();
    if (!ic.any((r) => r.data['name'] == 'est_unit_cost')) {
      await customStatement(
        'ALTER TABLE invoice_items ADD COLUMN est_unit_cost INTEGER',
      );
    }
    final cc = await customSelect('PRAGMA table_info(cash_closings)').get();
    if (!cc.any((r) => r.data['name'] == 'status')) {
      await customStatement(
        "ALTER TABLE cash_closings ADD COLUMN status TEXT NOT NULL DEFAULT 'active'",
      );
    }
    // 3. permissions
    for (final g in ['stock.negative', 'stock.sell_negative']) {
      await customStatement(
        "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT id,'$g' FROM roles WHERE name='المدير'",
      );
    }
    // 3b. split supervisor/accounting permissions from the old broad ones
    for (final g in [
      'attendance.manage',
      'payroll.post',
      'payroll.cancel',
      'equipment.hours',
      'equipment.trips',
      'equipment.expenses',
      'equipment.rentals',
    ]) {
      await customStatement(
        "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT id,'$g' FROM roles WHERE name='المدير'",
      );
    }
    await customStatement(
      "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT role_id,'attendance.manage' FROM role_permissions WHERE permission='payroll:add'",
    );
    await customStatement(
      "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT rp.role_id,'payroll.post' FROM role_permissions rp JOIN roles r ON r.id=rp.role_id WHERE rp.permission='payroll:add' AND r.name<>'المشرف'",
    );
    await customStatement(
      "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT rp.role_id,'payroll.cancel' FROM role_permissions rp JOIN roles r ON r.id=rp.role_id WHERE rp.permission='payroll:cancel' AND r.name<>'المشرف'",
    );
    await customStatement(
      "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT role_id,'equipment.hours' FROM role_permissions WHERE permission='equipment:add'",
    );
    await customStatement(
      "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT role_id,'equipment.trips' FROM role_permissions WHERE permission='equipment:add'",
    );
    await customStatement(
      "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT rp.role_id,'equipment.expenses' FROM role_permissions rp JOIN roles r ON r.id=rp.role_id WHERE rp.permission='equipment:add' AND r.name<>'المشرف'",
    );
    await customStatement(
      "INSERT OR IGNORE INTO role_permissions(role_id,permission) SELECT rp.role_id,'equipment.rentals' FROM role_permissions rp JOIN roles r ON r.id=rp.role_id WHERE rp.permission='equipment:add' AND r.name<>'المشرف'",
    );
    // 4. exact legacy cost_value / alloc_discount (idempotent: recomputed, not accumulated)
    final invs = await customSelect(
      "SELECT id,doc_type,discount FROM invoices WHERE doc_type IN ('sale','sale_return','purchase','purchase_return')",
    ).get();
    for (final iv in invs) {
      final id = iv.data['id'] as int;
      final type = iv.data['doc_type'] as String;
      final items = await customSelect(
        'SELECT id,product_id,line_total,alloc_discount FROM invoice_items WHERE invoice_id=? ORDER BY id',
        variables: [Variable.withInt(id)],
      ).get();
      if (items.isEmpty) continue;
      final disc = iv.data['discount'] as int;
      final haveDisc = items.fold<int>(
        0,
        (a, r) => a + (r.data['alloc_discount'] as int),
      );
      if (disc > 0 && haveDisc != disc) {
        final al = Fx.largestRemainder(disc, [
          for (final r in items) r.data['line_total'] as int,
        ]);
        for (var k = 0; k < items.length; k++) {
          await customStatement(
            'UPDATE invoice_items SET alloc_discount=? WHERE id=?',
            [al[k], items[k].data['id']],
          );
        }
      }
      if (type != 'sale' && type != 'sale_return') continue;
      final mt = type == 'sale' ? 'sale' : 'sale_return';
      final mvs = await customSelect(
        "SELECT product_id,ABS(value_base) v FROM inventory_movements WHERE source_type='invoice' AND source_id=? AND type=? ORDER BY id",
        variables: [Variable.withInt(id), Variable.withString(mt)],
      ).get();
      final byProd = <int, List<int>>{};
      for (final m in mvs) {
        byProd
            .putIfAbsent(m.data['product_id'] as int, () => [])
            .add(m.data['v'] as int);
      }
      final itemsByProd = <int, List<int>>{};
      for (final r in items) {
        itemsByProd
            .putIfAbsent(r.data['product_id'] as int, () => [])
            .add(r.data['id'] as int);
      }
      for (final e in itemsByProd.entries) {
        final vs = byProd[e.key] ?? const <int>[];
        if (vs.length == e.value.length) {
          for (var k = 0; k < vs.length; k++) {
            await customStatement(
              'UPDATE invoice_items SET cost_value=? WHERE id=?',
              [vs[k], e.value[k]],
            );
          }
        } else {
          await customStatement(
            "INSERT INTO migration_exceptions(kind,ref,detail,created_at) VALUES('item_cost',?,?,?)",
            [
              'invoice:$id/product:${e.key}',
              'عدد البنود ${e.value.length} لا يساوي عدد حركات المخزون ${vs.length}؛ لم تُحدَّد تكلفة البنود تلقائياً',
              DateTime.now().toIso8601String(),
            ],
          );
        }
      }
    }
  }

  static Variable _v(Object? o) {
    if (o == null) return const Variable<Object>(null);
    if (o is bool) return Variable.withInt(o ? 1 : 0);
    if (o is int) return Variable.withInt(o);
    if (o is String) return Variable.withString(o);
    if (o is Uint8List) return Variable.withBlob(o);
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
