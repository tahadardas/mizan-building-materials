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

  static const _autoCode = {'contacts': 'C', 'employees': 'E'};

  /// Next free sequential code (C0001, E0001, ...). Never reuses a number.
  Future<String> _nextCode(String table) async {
    final pre = _autoCode[table]!;
    final n = await db.scalarInt(
      "SELECT COALESCE(MAX(CAST(SUBSTR(code,${pre.length + 1}) AS INTEGER)),0) FROM $table WHERE code GLOB '$pre[0-9]*'",
    );
    var k = n + 1;
    while (await db.scalarInt('SELECT COUNT(*) FROM $table WHERE code=?', [
          '$pre${k.toString().padLeft(4, '0')}',
        ]) >
        0) {
      k++;
    }
    return '$pre${k.toString().padLeft(4, '0')}';
  }

  Future<int> save(
    String table,
    String module,
    int? id,
    Map<String, Object?> values, {
    List<String> required = const [],
  }) async {
    assert(_tables.contains(table));
    session().need('$module:${id == null ? 'add' : 'edit'}');
    values = Map.of(values);
    if (_autoCode.containsKey(table)) {
      final c = values['code'];
      final empty = c == null || (c is String && c.trim().isEmpty);
      if (id != null && empty) values.remove('code');
      if (id == null && empty) values['code'] = await _nextCode(table);
    }
    if (table == 'employees') {
      final wd = values['workdays_per_week'];
      final off = values['off_days'];
      if (wd is int && off is String) {
        final days = off.split(',').map((x) => int.tryParse(x.trim())).toList();
        if (days.any((x) => x == null || x < 1 || x > 7)) {
          throw AppException('أيام العطلة: أرقام من 1 إلى 7 مفصولة بفاصلة');
        }
        final n = days.toSet().length;
        if (7 - n != wd) {
          throw AppException(
            'أيام العمل ($wd) لا تتوافق مع أيام العطلة ($n): المجموع يجب أن يكون 7',
          );
        }
      }
    }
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
    session().need('$module:edit');
    final keyCol = table == 'currencies' ? 'code' : 'id';
    if (table == 'users') {
      // Users are activated/deactivated only through AuthService (last-manager guard).
      throw AppException('إيقاف المستخدمين يتم من شاشة المستخدمين فقط');
    }
    await db.transaction(() async {
      await db.upd('UPDATE $table SET active=? WHERE $keyCol=?', [
        active ? 1 : 0,
        id,
      ]);
      await acc.audit(active ? 'activate' : 'deactivate', table, id);
    });
  }
}
