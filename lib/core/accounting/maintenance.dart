import '../backup/backup_service.dart';
import '../database/app_database.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'integrity_service.dart';
import 'inventory_service.dart';
import 'trading_service.dart';

/// The maintenance buttons of the settings. Everything starts with a backup,
/// and nothing that moves quantities or balances is kept.
class MaintenanceService {
  MaintenanceService(
    this.db,
    this.acc,
    this.inv,
    this.trading,
    this.integrity,
    this.backup,
  );
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;
  final TradingService trading;
  final IntegrityService integrity;
  final BackupService backup;

  /// Averages, negative layers, their settlements and the cost of every sale,
  /// computed again from the first movement. Materials that share a document
  /// are done together; a group that cannot be done is left as it was.
  Future<List<String>> recost() async {
    acc.session().need('settings:edit');
    await backup.backupNow(reason: 'before-recost');
    return _recost();
  }

  /// The database itself: its checks, its indexes and its unused space.
  Future<List<String>> database() async {
    acc.session().need('settings:edit');
    await backup.backupNow(reason: 'before-maintenance');
    return _database();
  }

  /// Both, then the accounting checks.
  Future<List<String>> full() async {
    acc.session().need('settings:edit');
    await backup.backupNow(reason: 'before-maintenance');
    final out = [...await _recost(), ...await _database()];
    for (final r in await integrity.run()) {
      out.add('${r.ok ? 'سليم' : 'خلل'}: ${r.title}');
      out.addAll([for (final d in r.details) '    • $d']);
    }
    return out;
  }

  Future<List<String>> _recost() async {
    final groups = await _groups();
    final names = {
      for (final r in await db.q('SELECT id,name FROM products'))
        r['id'] as int: r['name'] as String,
    };
    final before = await _stockValue();
    final out = <String>[];
    var done = 0;
    for (final g in groups) {
      try {
        await db.transaction(() => trading.recostFromStart(g));
        done += g.length;
      } on AppException catch (e) {
        out.add('لم تُعَد: ${g.map((p) => names[p]).join('، ')} — ${e.message}');
      }
    }
    await acc.audit(
      'maintenance',
      'inventory',
      0,
      newData: {'recosted': done, 'skipped': out.length},
    );
    String m(int v) => (v / 10000).toStringAsFixed(2);
    return [
      'سليم: أُعيد احتساب الوسطي والبيع بالسالب لـ $done مادة',
      'سليم: قيمة المخزون كانت ${m(before)} وصارت ${m(await _stockValue())}',
      for (final line in out) 'خلل: $line',
    ];
  }

  Future<int> _stockValue() =>
      db.scalarInt('SELECT COALESCE(SUM(value_base),0) FROM stock_balances');

  /// Materials joined by the documents they share.
  Future<List<Set<int>>> _groups() async {
    final groups = <Set<int>>[];
    final docs = <String, Set<int>>{};
    for (final r in await db.q(
      "SELECT DISTINCT source_type s, source_id i, product_id p FROM inventory_movements WHERE source_type<>'neg_settle'",
    )) {
      // an opening balance is one document per material
      (docs['${r['s']}/${r['i']}'] ??= {}).add(r['p'] as int);
    }
    for (final products in docs.values) {
      final joined = {...products};
      groups.removeWhere((g) {
        if (!g.any(joined.contains)) return false;
        joined.addAll(g);
        return true;
      });
      groups.add(joined);
    }
    return groups;
  }

  Future<List<String>> _database() async {
    final out = <String>[];
    final bad = await db.q('PRAGMA integrity_check');
    final ok = bad.length == 1 && bad.first.values.first == 'ok';
    out.add(ok ? 'سليم: ملف قاعدة البيانات' : 'خلل: ملف قاعدة البيانات');
    final broken = await db.q('PRAGMA foreign_key_check');
    out.add(
      broken.isEmpty
          ? 'سليم: الروابط بين السجلات'
          : 'خلل: ${broken.length} رابط بين السجلات مكسور',
    );
    // the stored balance of each material is a copy of its movements
    final drift = await inv.verifyBalances();
    await db.transaction(() async {
      await db.upd(
        'INSERT INTO stock_balances(product_id,qty,value_base) '
        'SELECT product_id,SUM(qty_base),SUM(value_base) FROM inventory_movements WHERE 1 GROUP BY product_id '
        'ON CONFLICT(product_id) DO UPDATE SET qty=excluded.qty,value_base=excluded.value_base',
        const [],
      );
    });
    out.add('سليم: أرصدة المواد (صُحّح ${drift.length})');
    // a damaged file is left as it is, for the backup to replace
    if (ok) {
      for (final sql in ['REINDEX', 'ANALYZE', 'VACUUM']) {
        await db.customStatement(sql);
      }
      out.add('سليم: أُعيد بناء الفهارس وضُغط الملف');
    }
    return out;
  }
}
