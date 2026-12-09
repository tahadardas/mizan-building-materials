import 'accounting/accounting_service.dart';
import 'database/app_database.dart';
import 'permissions/permissions.dart';

/// Generic add/edit/deactivate for foundation cards (no deletes: only deactivate).
class MasterService {
  MasterService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  static const _tables = {
    'units',
    'product_categories',
    'currencies',
    'cashboxes',
    'expense_types',
    'service_items',
    'equipment',
    'employees',
    'contacts',
    'products',
    'roles',
    'users',
  };

  Future<int> save(
    String table,
    String module,
    int? id,
    Map<String, Object?> values, {
    List<String> required = const [],
  }) async {
    assert(_tables.contains(table));
    session()?.require('$module:${id == null ? 'add' : 'edit'}');
    for (final r in required) {
      final v = values[r];
      if (v == null || (v is String && v.trim().isEmpty))
        throw AppException('الحقل مطلوب: $r');
    }
    return db.transaction(() async {
      final keyCol = table == 'currencies' ? 'code' : 'id';
      DRow? old;
      if (id != null)
        old = await db.q1('SELECT * FROM $table WHERE $keyCol=?', [id]);
      final cols = values.keys.toList();
      int rid;
      if (id == null) {
        rid = await db.ins(
          'INSERT INTO $table(${cols.join(',')}) VALUES(${cols.map((_) => '?').join(',')})',
          cols.map((c) => values[c]).toList(),
        );
      } else {
        await db.upd(
          'UPDATE $table SET ${cols.map((c) => '$c=?').join(',')} WHERE $keyCol=?',
          [...cols.map((c) => values[c]), id],
        );
        rid = id;
      }
      await acc.audit(
        id == null ? 'create' : 'update',
        table,
        rid,
        oldData: old,
        newData: values,
      );
      return rid;
    });
  }

  Future<void> setActive(
    String table,
    String module,
    Object id,
    bool active,
  ) async {
    session()?.require('$module:edit');
    final keyCol = table == 'currencies' ? 'code' : 'id';
    if (table == 'users' && !active && session()?.userId == id)
      throw AppException('لا يمكنك إيقاف حسابك الحالي');
    await db.transaction(() async {
      await db.upd('UPDATE $table SET active=? WHERE $keyCol=?', [
        active ? 1 : 0,
        id,
      ]);
      await acc.audit(active ? 'activate' : 'deactivate', table, id);
    });
  }
}
