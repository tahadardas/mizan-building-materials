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
      final mode = values['pay_mode'];
      if (mode != null) {
        values['pay_system'] = mode == 'weekly' ? 'weekly' : 'daily';
      }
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
        // the wage already used in pay sheets stays for earlier periods
        final was = old?['wage'] as int?;
        if (table == 'employees' &&
            values.containsKey('wage') &&
            was != null &&
            was > 0 &&
            values['wage'] != was) {
          await db.ins(
            "INSERT INTO wage_history(employee_id,until,wage) SELECT ?,?,? WHERE EXISTS(SELECT 1 FROM payroll_entries WHERE employee_id=? AND status<>'cancelled')",
            [id, DateTime.now().toIso8601String().substring(0, 10), was, id],
          );
        }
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

  /// Where each card may already be in use: table, column, the word for it.
  static const _uses = <String, List<(String, String, String)>>{
    'contacts': [
      ('invoices', 'contact_id', 'فواتير'),
      ('invoices', 'freight_carrier_id', 'فواتير (ناقل)'),
      ('vouchers', 'contact_id', 'سندات'),
      ('journal_lines', 'contact_id', 'قيود وأرصدة'),
      ('equipment_rentals', 'contact_id', 'تأجير آليات'),
      ('equipment_expenses', 'contact_id', 'مصاريف آليات'),
      ('cheques', 'contact_id', 'شيكات'),
    ],
    'employees': [
      ('invoices', 'driver_id', 'فواتير (سائق)'),
      ('vouchers', 'employee_id', 'سندات'),
      ('journal_lines', 'employee_id', 'قيود وأرصدة'),
      ('attendance', 'employee_id', 'دوام'),
      ('payroll_entries', 'employee_id', 'كشوف أجور'),
      ('custody_txns', 'employee_id', 'عهد'),
    ],
    'equipment': [
      ('invoices', 'freight_equipment_id', 'فواتير'),
      ('vouchers', 'equipment_id', 'سندات'),
      ('journal_lines', 'equipment_id', 'قيود'),
      ('equipment_trips', 'equipment_id', 'نقلات'),
      ('equipment_assets', 'equipment_id', 'جدول إهلاك'),
      ('equipment_hours', 'equipment_id', 'ساعات عمل'),
      ('equipment_expenses', 'equipment_id', 'مصاريف'),
      ('equipment_rentals', 'equipment_id', 'تأجير'),
      ('custody_txns', 'equipment_id', 'عهد'),
    ],
    'products': [
      ('invoice_items', 'product_id', 'فواتير'),
      ('inventory_movements', 'product_id', 'حركات مخزون'),
      ('equipment_trips', 'product_id', 'نقلات'),
      ('goods_receipts', 'product_id', 'استلامات'),
      ('stock_count_items', 'product_id', 'جرد'),
      ('negative_stock_layers', 'product_id', 'بيع بالسالب'),
      ('cost_adjustments', 'product_id', 'تسويات كلفة'),
    ],
    'product_categories': [('products', 'category_id', 'مواد')],
    'units': [
      ('products', 'base_unit_id', 'مواد (وحدة المخزون)'),
      ('product_units', 'unit_id', 'مواد'),
      ('product_prices', 'unit_id', 'أسعار'),
      ('invoice_items', 'unit_id', 'فواتير'),
    ],
    'service_items': [],
    'cashboxes': [
      ('invoices', 'cashbox_id', 'فواتير'),
      ('vouchers', 'cashbox_id', 'سندات'),
      ('vouchers', 'to_cashbox_id', 'تحويلات'),
      ('journal_lines', 'cashbox_id', 'قيود ورصيد افتتاحي'),
      ('cash_closings', 'cashbox_id', 'إغلاقات صندوق'),
      ('equipment_rentals', 'cashbox_id', 'تأجير آليات'),
      ('equipment_expenses', 'cashbox_id', 'مصاريف آليات'),
      ('custody_txns', 'cashbox_id', 'عهد'),
    ],
    'currencies': [
      ('cashboxes', 'currency_code', 'صناديق'),
      ('contacts', 'currency_code', 'زبائن وموردين'),
      ('employees', 'currency_code', 'عمال'),
      ('equipment', 'rental_currency', 'آليات'),
      ('invoices', 'currency_code', 'فواتير'),
      ('vouchers', 'currency_code', 'سندات'),
      ('journal_lines', 'currency_code', 'قيود'),
      ('product_prices', 'currency_code', 'أسعار مواد'),
      ('service_items', 'currency_code', 'خدمات'),
      ('equipment_trips', 'currency_code', 'نقلات'),
      ('equipment_rentals', 'currency_code', 'تأجير آليات'),
      ('equipment_expenses', 'currency_code', 'مصاريف آليات'),
      ('custody_txns', 'currency_code', 'عهد'),
      ('payroll_entries', 'currency_code', 'كشوف أجور'),
      ('contact_openings', 'currency_code', 'أرصدة افتتاحية'),
    ],
  };

  /// Rows that belong to the card itself and go with it.
  static const _owned = <String, List<(String, String)>>{
    'contacts': [('contact_openings', 'contact_id')],
    'products': [
      ('product_prices', 'product_id'),
      ('product_units', 'product_id'),
      ('stock_balances', 'product_id'),
    ],
    'currencies': [('exchange_rates', 'currency_code')],
  };

  /// Removes a card nothing was ever recorded on. One in use can only be
  /// stopped, so documents and statements never lose their names.
  Future<void> delete(String table, String module, Object id) async {
    final uses = _uses[table];
    if (uses == null) throw AppException('هذا السجل لا يُحذف');
    session().need('$module:edit');
    final keyCol = table == 'currencies' ? 'code' : 'id';
    await db.transaction(() async {
      final old = await db.q1('SELECT * FROM $table WHERE $keyCol=?', [id]);
      if (old == null) throw AppException('السجل غير موجود');
      if (table == 'currencies' && old['is_base'] == 1) {
        throw AppException('لا تُحذف العملة المحاسبية');
      }
      final used = <String>[];
      for (final (t, col, label) in uses) {
        final n = await db.scalarInt('SELECT COUNT(*) FROM $t WHERE $col=?', [
          id,
        ]);
        if (n > 0) used.add('$label ($n)');
      }
      if (used.isNotEmpty) {
        throw AppException(
          'لا يمكن حذفه لأنه مستخدم في: ${used.join('، ')}. احذف هذه السجلات أولاً، أو أوقفه من «إيقاف / تفعيل».',
        );
      }
      for (final (t, col) in _owned[table] ?? const <(String, String)>[]) {
        await db.upd('DELETE FROM $t WHERE $col=?', [id]);
      }
      await db.upd('DELETE FROM $table WHERE $keyCol=?', [id]);
      await acc.audit('delete', table, id, oldData: old);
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
