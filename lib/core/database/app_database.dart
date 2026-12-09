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

  static const currentVersion = 2;

  static Future<AppDatabase> open(File f) async {
    await f.parent.create(recursive: true);
    final exec = NativeDatabase.createInBackground(
      f,
      setup: (raw) {
        raw.execute('PRAGMA journal_mode = WAL;');
        raw.execute('PRAGMA synchronous = NORMAL;');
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
