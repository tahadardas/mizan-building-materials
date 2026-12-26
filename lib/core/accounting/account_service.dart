// The account cards of the chart: add, rename and remove the accounts the
// documents post to. Expense accounts are what expense vouchers and custody
// offer; other added accounts receive «سند على حساب».
import 'dart:convert';

import '../database/app_database.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'chart_service.dart';

/// Where a sub-account may be added by hand. The rest are kept by the
/// documents themselves (stock, parties, wages) and must stay whole.
const openClasses = {'1': 'asset', '2': 'liability', '4': 'revenue'};
const expenseParents = {'5200', '5300', '5400', '5800', '5810'};

/// The final account an account is closed into.
String closingAccount(String code) {
  if (code.startsWith('4100') ||
      code.startsWith('5100') ||
      code.startsWith('5600')) {
    return 'المتاجرة';
  }
  return code.startsWith('4') || code.startsWith('5')
      ? 'الأرباح والخسائر'
      : 'الميزانية';
}

/// The expense account new sub-accounts of [code] go under, or the class of a
/// general account; null when nothing may be added there.
String? parentFor(String code, {bool group = false}) {
  // under an aggregate account: a new account of its class
  if (group) {
    return code.startsWith('3')
        ? null
        : code.startsWith('5')
        ? '5400'
        : code[0];
  }
  if (code == '5') return '5400';
  if (openClasses.containsKey(code)) return code;
  if (code.contains('-') || code.length < 4) return null;
  final head = code.substring(0, 4);
  if (expenseParents.contains(head)) return head;
  // the general accounts added by hand: 15xx, 25xx, 45xx
  return RegExp(r'^[124]5\d\d').hasMatch(head) ? head : null;
}

class AccountService {
  AccountService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  Future<Map<String, dynamic>> _types() async {
    final text = await acc.setting('levy_types');
    return text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
  }

  Future<String> _next(String prefix, int digits) async {
    final r = await db.q1(
      'SELECT MAX(CAST(code AS INTEGER)) m FROM accounts WHERE code LIKE ? AND length(code)=?',
      ['$prefix%', prefix.length + digits],
    );
    final first = int.parse('${prefix}01');
    final m = r?['m'] as int?;
    final code = '${m == null ? first : m + 1}';
    if (!code.startsWith(prefix) || code.length != prefix.length + digits) {
      throw AppException('بلغ عدد الحسابات الفرعية الحد الأقصى');
    }
    return code;
  }

  Future<String> _clean(String name, {String? except}) async {
    final n = name.trim();
    if (n.isEmpty) throw AppException('أدخل اسم الحساب');
    final dup = await db.q1('SELECT 1 FROM accounts WHERE name=? AND code<>?', [
      n,
      except ?? '',
    ]);
    if (dup != null) throw AppException('يوجد حساب بهذا الاسم');
    return n;
  }

  /// Adds a sub-account under [under] (a node code of the chart).
  Future<String> add(String under, String name) async {
    session().need('settings:edit');
    final grouped = (await accountGroups(db)).contains(under);
    final parent = parentFor(under, group: grouped);
    if (parent == null) {
      throw AppException('لا يضاف حساب فرعي هنا');
    }
    return db.transaction(() async {
      final n = await _clean(name);
      final String code, type;
      if (openClasses.containsKey(parent)) {
        code = await _next('${parent}5', 2);
        type = openClasses[parent]!;
      } else {
        code = await _next(parent, 2);
        type = expenseParents.contains(parent)
            ? 'expense'
            : openClasses[parent[0]]!;
      }
      await db.ins(
        'INSERT INTO accounts(code,name,type,is_system) VALUES(?,?,?,0)',
        [code, n, type],
      );
      if (expenseParents.contains(parent)) {
        if (await db.q1('SELECT 1 FROM expense_types WHERE name=?', [n]) !=
            null) {
          throw AppException('يوجد نوع مصروف بهذا الاسم');
        }
        final id = await db.ins(
          'INSERT INTO expense_types(name,category) VALUES(?,?)',
          [
            n,
            {'5200': 'labor', '5300': 'equipment'}[parent] ?? 'general',
          ],
        );
        await acc.setSetting(
          'levy_types',
          jsonEncode({...await _types(), '$id': code}),
        );
      }
      if (grouped) await _setPlace(code, under);
      await acc.audit('add', 'account', code, newData: {'name': n});
      return code;
    });
  }

  static const _types5 = {
    '1': 'asset',
    '2': 'liability',
    '3': 'equity',
    '4': 'revenue',
    '5': 'expense',
  };

  Future<void> _setPlace(String key, String? group) async {
    final tree = await accountTree(db);
    group == null ? tree.remove(key) : tree[key] = group;
    await acc.setSetting(treeSetting, jsonEncode(tree));
  }

  Future<void> _saveGroups(Set<String> groups) =>
      acc.setSetting(groupSetting, jsonEncode(groups.toList()..sort()));

  /// A new aggregate account under a class or another aggregate account.
  Future<String> addGroup(String under, String name) async {
    session().need('settings:edit');
    final groups = await accountGroups(db);
    if (!_types5.containsKey(under) && !groups.contains(under)) {
      throw AppException('الحساب التجميعي يوضع تحت صنف أو حساب تجميعي');
    }
    final cls = under[0];
    return db.transaction(() async {
      final n = await _clean(name);
      final code = await _next('${cls}9', 2);
      await db.ins(
        'INSERT INTO accounts(code,name,type,is_system) VALUES(?,?,?,0)',
        [code, n, _types5[cls]],
      );
      await _saveGroups({...groups, code});
      if (groups.contains(under)) await _setPlace(code, under);
      await acc.audit('add', 'account', code, newData: {'name': n});
      return code;
    });
  }

  /// Shows [key] (an account, or 'account-party') under [group], or back
  /// where it was when null. Nothing posted is touched.
  Future<void> move(String key, String? group) async {
    session().need('settings:edit');
    final code = key.split('-').first;
    if (code.length < 4) throw AppException('لا ينقل هذا البند');
    if (await db.q1('SELECT 1 FROM accounts WHERE code=?', [code]) == null) {
      throw AppException('حساب غير موجود');
    }
    await db.transaction(() async {
      if (group != null) {
        if (!(await accountGroups(db)).contains(group) ||
            await db.q1('SELECT 1 FROM accounts WHERE code=?', [group]) ==
                null) {
          throw AppException('اختر حساباً تجميعياً');
        }
        if (group[0] != code[0]) {
          throw AppException('لا ينقل الحساب إلى صنف آخر');
        }
        final tree = await accountTree(db);
        final seen = <String>{};
        for (String? g = group; g != null && seen.add(g); g = tree[g]) {
          if (g == key) throw AppException('لا يوضع الحساب تحت نفسه');
        }
      }
      await _setPlace(key, group);
      await acc.audit('edit', 'account', key, newData: {'under': group});
    });
  }

  /// Says which activity of the cash flow statement an account's money is;
  /// null takes the choice back. Nothing posted changes.
  Future<void> setCashClass(String code, String? activity) async {
    session().need('settings:edit');
    if (await db.q1('SELECT 1 FROM accounts WHERE code=?', [code]) == null) {
      throw AppException('حساب غير موجود');
    }
    final all = await cashClasses(db);
    activity == null ? all.remove(code) : all[code] = activity;
    await acc.setSetting(cashClassSetting, jsonEncode(all));
    await acc.audit('edit', 'account', code, newData: {'cash': activity});
  }

  /// The expense types that post to [code].
  Future<List<int>> typesOf(String code) async => [
    for (final e in (await _types()).entries)
      if (e.value == code) int.parse(e.key),
  ];

  Future<void> _need(String code) async {
    session().need('settings:edit');
    final a = await db.q1('SELECT is_system FROM accounts WHERE code=?', [
      code,
    ]);
    if (a == null) throw AppException('حساب غير موجود');
    if (a['is_system'] == 1 || code.startsWith('33')) {
      throw AppException('حساب أساسي في البرنامج لا يعدّل من هنا');
    }
  }

  Future<void> rename(String code, String name) async {
    // the program posts by code, so its own accounts may be called anything
    session().need('settings:edit');
    if (await db.q1('SELECT 1 FROM accounts WHERE code=?', [code]) == null) {
      throw AppException('حساب غير موجود');
    }
    if (code.startsWith('33')) {
      throw AppException('اسم الشريك يعدّل من تبويب «الشركاء»');
    }
    await db.transaction(() async {
      final n = await _clean(name, except: code);
      await db.upd('UPDATE accounts SET name=? WHERE code=?', [n, code]);
      for (final id in await typesOf(code)) {
        await db.upd('UPDATE expense_types SET name=? WHERE id=?', [n, id]);
      }
      await acc.audit('edit', 'account', code, newData: {'name': n});
    });
  }

  /// Stops or restarts offering an expense account in new documents.
  Future<void> setActive(String code, bool active) async {
    await _need(code);
    for (final id in await typesOf(code)) {
      await db.upd('UPDATE expense_types SET active=? WHERE id=?', [
        active ? 1 : 0,
        id,
      ]);
    }
  }

  Future<bool> isActive(String code) async {
    final ids = await typesOf(code);
    if (ids.isEmpty) return true;
    final r = await db.q1('SELECT active FROM expense_types WHERE id=?', [
      ids.first,
    ]);
    return r?['active'] != 0;
  }

  /// Only an account nothing was ever recorded on can go.
  Future<void> remove(String code) async {
    await _need(code);
    await db.transaction(() async {
      final used = await db.q1(
        'SELECT 1 FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=?',
        [code],
      );
      final below = await db.q1(
        'SELECT 1 FROM accounts WHERE code LIKE ? AND code<>?',
        ['$code%', code],
      );
      final held = (await accountTree(db)).containsValue(code);
      if (used != null || below != null || held) {
        throw AppException('لا يحذف حساب عليه حركات أو تحته حسابات');
      }
      final types = await _types();
      for (final id in await typesOf(code)) {
        for (final table in [
          'vouchers',
          'custody_txns',
          'equipment_expenses',
        ]) {
          final columns = await db.q('PRAGMA table_info($table)');
          if (columns.any((c) => c['name'] == 'expense_type_id') &&
              await db.q1('SELECT 1 FROM $table WHERE expense_type_id=?', [
                    id,
                  ]) !=
                  null) {
            throw AppException('استُعمل هذا الحساب في مستندات؛ أوقفه بدل حذفه');
          }
        }
        await db.upd('DELETE FROM expense_types WHERE id=?', [id]);
        types.remove('$id');
      }
      await acc.setSetting('levy_types', jsonEncode(types));
      await db.upd('DELETE FROM accounts WHERE code=?', [code]);
      await _setPlace(code, null);
      final groups = await accountGroups(db);
      if (groups.remove(code)) await _saveGroups(groups);
      acc.forgetAccount(code);
      await acc.audit('delete', 'account', code);
    });
  }
}
