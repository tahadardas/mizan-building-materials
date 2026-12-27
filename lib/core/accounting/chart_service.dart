// The chart of accounts as a tree with balances, and the ledger of any node.
// Read only: everything comes from the journal, in the base currency.
import 'dart:convert';

import '../database/app_database.dart';

/// Lines a node stands for: a WHERE fragment over journal_lines l / accounts a.
typedef Lines = (String, List<Object?>);

/// Where the user put accounts under their own aggregate accounts, by node
/// code (an account, or 'account-party'). It changes what is shown and added
/// up, never an entry.
const treeSetting = 'account_tree';

/// The aggregate accounts, listed by code: they group others and receive no
/// entry of their own. A number alone never makes one (3900 and 4900 are
/// ordinary accounts of the program).
const groupSetting = 'account_groups';

Future<Set<String>> accountGroups(AppDatabase db) async {
  final r = await db.q1('SELECT svalue FROM app_settings WHERE skey=?', [
    groupSetting,
  ]);
  final text = r?['svalue'] as String?;
  if (text != null && text.isNotEmpty) {
    return (jsonDecode(text) as List).cast<String>().toSet();
  }
  // made by 1.4.2-1.4.6, before the list was kept: added by hand, from the
  // range only «حساب تجميعي جديد» used, and never posted to
  return {
    for (final a in await db.q(
      "SELECT code FROM accounts WHERE is_system=0 AND code GLOB '[1-5]9[0-9][0-9]' "
      'AND id NOT IN (SELECT account_id FROM journal_lines)',
    ))
      '${a['code']}',
  };
}

/// Which activity of the cash flow statement an account belongs to, where
/// the user said: code to 'operating', 'investing' or 'financing'.
const cashClassSetting = 'cash_flow_class';

Future<Map<String, String>> cashClasses(AppDatabase db) async {
  final r = await db.q1('SELECT svalue FROM app_settings WHERE skey=?', [
    cashClassSetting,
  ]);
  final text = r?['svalue'] as String?;
  return text == null || text.isEmpty
      ? {}
      : (jsonDecode(text) as Map).cast<String, String>();
}

Future<Map<String, String>> accountTree(AppDatabase db) async {
  final r = await db.q1('SELECT svalue FROM app_settings WHERE skey=?', [
    treeSetting,
  ]);
  final text = r?['svalue'] as String?;
  return text == null || text.isEmpty
      ? {}
      : (jsonDecode(text) as Map).cast<String, String>();
}

class ChartNode {
  ChartNode(this.code, this.name, this.lines);
  final String code, name;
  Lines lines;
  final children = <ChartNode>[];

  /// Signed balance carried in from before the period, and its movement.
  int opening = 0, debit = 0, credit = 0;
  bool group = false;

  /// Kept by the program; accounts added by hand may be renamed or removed.
  bool system = true, expenseType = false, stopped = false;

  /// Positive: debit balance.
  int get balance => opening + debit - credit;
  bool get empty => opening == 0 && debit == 0 && credit == 0;
  void add(int open, int dr, int cr) {
    opening += open;
    debit += dr;
    credit += cr;
  }
}

const _classes = {
  '1': 'الموجودات',
  '2': 'المطاليب',
  '3': 'حقوق الملكية',
  '4': 'الإيرادات',
  '5': 'المصاريف',
};

/// Accounts kept in detail: the column that names the sub-account and the
/// table its name comes from.
const _details = {
  '1010': ('cashbox_id', 'cashboxes'),
  '1200': ('contact_id', 'contacts'),
  '2100': ('contact_id', 'contacts'),
  '1300': ('employee_id', 'employees'),
  '1310': ('employee_id', 'employees'),
  '2200': ('employee_id', 'employees'),
};

/// The five classes, their accounts and sub-accounts, balanced up to [asOf];
/// movement before [from] is carried as the opening balance. Partners'
/// accounts (33xx) are grouped under one heading. One read of the journal
/// serves the whole tree.
Future<List<ChartNode>> chartOfAccounts(
  AppDatabase db,
  String asOf, {
  String from = '',
}) async {
  final roots = {
    for (final e in _classes.entries)
      e.key: ChartNode(e.key, e.value, ('substr(a.code,1,1)=?', [e.key])),
  };
  ChartNode? partners;
  final types = await db.q(
    "SELECT svalue FROM app_settings WHERE skey='levy_types'",
  );
  final map = types.isEmpty
      ? const {}
      : jsonDecode(types.first['svalue'] as String) as Map;
  final stopped = {
    for (final r in await db.q('SELECT id FROM expense_types WHERE active=0'))
      '${r['id']}',
  };
  final groups = await accountGroups(db);
  final sums = <String, List<DRow>>{};
  for (final r in await db.q(
    'SELECT a.code,l.contact_id,l.cashbox_id,l.employee_id,'
    'SUM(CASE WHEN e.date<? THEN l.debit_base-l.credit_base ELSE 0 END) o,'
    'SUM(CASE WHEN e.date<? THEN 0 ELSE l.debit_base END) d,'
    'SUM(CASE WHEN e.date<? THEN 0 ELSE l.credit_base END) c '
    'FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id '
    'WHERE e.date<=? GROUP BY a.code,l.contact_id,l.cashbox_id,l.employee_id',
    [from, from, from, asOf],
  )) {
    (sums['${r['code']}'] ??= []).add(r);
  }
  final names = <String, Map<int, String>>{};
  for (final (_, table) in _details.values) {
    names[table] ??= {
      for (final r in await db.q('SELECT id,name FROM $table'))
        r['id'] as int: '${r['name']}',
    };
  }
  final byCode = <String, ChartNode>{};
  // what was posted on the account itself and no child stands for
  final rest = <ChartNode, ChartNode>{};
  for (final a in await db.q(
    'SELECT code,name,is_system FROM accounts ORDER BY code',
  )) {
    final code = '${a['code']}';
    final root = roots[code.substring(0, 1)];
    if (root == null) continue;
    // an account of four digits stands for itself and its sub-accounts
    final Lines lines = code.length == 4
        ? ('substr(a.code,1,4)=?', [code])
        : ('a.code=?', [code]);
    final ids = [
      for (final e in map.entries)
        if (e.value == code) '${e.key}',
    ];
    final node = ChartNode(code, '${a['name']}', lines)
      ..system = a['is_system'] == 1
      ..group = groups.contains(code)
      ..expenseType = ids.isNotEmpty
      ..stopped = ids.isNotEmpty && ids.every(stopped.contains);
    byCode[code] = node;
    final own = ChartNode('$code-0', 'حركات على الحساب نفسه', (
      'a.code=?',
      [code],
    ));
    final detail = _details[code];
    final parties = <int, ChartNode>{};
    for (final r in sums[code] ?? const <DRow>[]) {
      final o = r['o'] as int, d = r['d'] as int, c = r['c'] as int;
      node.add(o, d, c);
      var at = own;
      if (detail != null) {
        final (column, table) = detail;
        final id = r[column] as int?;
        final name = id == null ? null : names[table]![id];
        if (name != null) {
          at = parties[id!] ??= ChartNode('$code-$id', name, (
            'a.code=? AND l.$column=?',
            [code, id],
          ));
        } else {
          own.lines = (
            'a.code=? AND (l.$column IS NULL OR l.$column NOT IN (SELECT id FROM $table))',
            [code],
          );
        }
      }
      at.add(o, d, c);
    }
    node.children.addAll(
      parties.values.toList()..sort((x, y) => x.name.compareTo(y.name)),
    );
    rest[node] = own;
    final above = code.length > 4 ? byCode[code.substring(0, 4)] : null;
    if (above != null) {
      above.children.add(node);
    } else if (code.startsWith('33')) {
      partners ??= ChartNode('33', 'حسابات الشركاء', (
        'substr(a.code,1,2)=?',
        ['33'],
      ));
      partners.children.add(node);
    } else {
      root.children.add(node);
    }
  }
  if (partners != null) {
    for (final n in partners.children) {
      partners.add(n.opening, n.debit, n.credit);
    }
    final equity = roots['3']!.children;
    final at = equity.indexWhere((n) => n.code.compareTo('33') > 0);
    equity.insert(at < 0 ? equity.length : at, partners);
  }
  // sub-accounts add up into their account; anything posted on an account
  // that also has lines under it is shown beside them, so the lines below
  // always add up to the line above
  for (final n in byCode.values) {
    for (final c in n.children) {
      if (c.code.length > 4 && !c.code.contains('-')) {
        n.add(c.opening, c.debit, c.credit);
      }
    }
    final own = rest[n]!;
    if (n.children.isNotEmpty && !own.empty) n.children.add(own);
  }
  for (final root in roots.values) {
    for (final n in root.children) {
      root.add(n.opening, n.debit, n.credit);
    }
  }
  await _place(db, roots.values.toList(), await accountTree(db));
  return [...roots.values];
}

/// Moves what the user placed under an aggregate account, taking its figures
/// and its lines away from where it was.
Future<void> _place(
  AppDatabase db,
  List<ChartNode> roots,
  Map<String, String> tree,
) async {
  if (tree.isEmpty) return;
  // the nodes and the one above each
  final byCode = <String, ChartNode>{};
  final above = <ChartNode, ChartNode>{};
  void index(ChartNode n) {
    byCode[n.code] = n;
    for (final c in n.children) {
      above[c] = n;
      index(c);
    }
  }

  roots.forEach(index);
  // a party placed before anything was recorded on their account
  for (final key in tree.keys) {
    if (byCode.containsKey(key) || !key.contains('-')) continue;
    final [code, id] = key.split('-');
    final detail = _details[code];
    if (detail == null) continue;
    final (column, table) = detail;
    final r = await db.q1('SELECT name FROM $table WHERE id=?', [
      int.parse(id),
    ]);
    if (r == null) continue;
    byCode[key] = ChartNode(key, '${r['name']}', (
      'a.code=? AND l.$column=?',
      [code, int.parse(id)],
    ));
  }
  void shift(ChartNode? from, ChartNode moved, int sign) {
    for (var n = from; n != null; n = above[n]) {
      n.add(sign * moved.opening, sign * moved.debit, sign * moved.credit);
    }
  }

  for (final entry in tree.entries) {
    final node = byCode[entry.key], group = byCode[entry.value];
    if (node == null || group == null || !group.group) continue;
    // never under itself
    var loop = false;
    for (ChartNode? n = group; n != null; n = above[n]) {
      loop = loop || n == node;
    }
    if (loop) continue;
    final old = above[node];
    if (old != null) {
      shift(old, node, -1);
      old.children.remove(node);
      // the account it left no longer counts its lines
      for (var n = old; above[n] != null; n = above[n]!) {
        if (n.group || n.code == '33') continue;
        final (where, args) = n.lines;
        final (mine, mineArgs) = node.lines;
        n.lines = (
          '($where) AND NOT COALESCE(($mine),0)',
          [...args, ...mineArgs],
        );
      }
    }
    group.children.add(node);
    above[node] = group;
    shift(group, node, 1);
  }
  // an aggregate account is exactly what lies under it
  Lines gather(ChartNode n) {
    final parts = [for (final c in n.children) gather(c)];
    if (n.group) {
      n.lines = parts.isEmpty
          ? ('0', [])
          : (
              '(${parts.map((p) => '(${p.$1})').join(' OR ')})',
              [for (final p in parts) ...p.$2],
            );
    }
    return n.lines;
  }

  roots.forEach(gather);
}

/// Leaves out a cancelled or corrected entry together with the one undoing it
/// when both fall between the two dates: they add to nothing, so no balance
/// changes. Needs the entry table under the alias e.
(String, List<Object?>) undoneHidden(bool show, String from, String to) => show
    ? ('', const [])
    : (
        ' AND NOT EXISTS(SELECT 1 FROM journal_entries x WHERE x.source_type=e.source_type AND x.source_id=e.source_id AND x.kind<>e.kind AND x.date BETWEEN ? AND ?)',
        [from, to],
      );

class LedgerLine {
  LedgerLine(this.row, this.debit, this.credit, this.balance);
  final DRow row;
  final int debit, credit, balance;
}

/// [ledgerOf] for many accounts at once, in two queries however many there
/// are. The filters must not overlap: a line is counted under the first it fits.
Future<List<(int, List<LedgerLine>)>> ledgersOf(
  AppDatabase db,
  List<Lines> lines,
  String from,
  String to, {
  bool undone = true,
}) async {
  final (skip, skipArgs) = undoneHidden(undone, from, to);
  if (lines.isEmpty) return [];
  final which =
      'CASE ${[for (var i = 0; i < lines.length; i++) 'WHEN ${lines[i].$1} THEN $i'].join(' ')} END';
  final args = [for (final l in lines) ...l.$2];
  const joined =
      'FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id';
  final balance = List<int>.filled(lines.length, 0);
  for (final r in await db.q(
    'SELECT $which k, SUM(l.debit_base-l.credit_base) v $joined WHERE e.date<? GROUP BY k',
    [...args, from],
  )) {
    if (r['k'] != null) balance[r['k'] as int] = r['v'] as int;
  }
  final opening = [...balance];
  final out = [for (var i = 0; i < lines.length; i++) <LedgerLine>[]];
  for (final r in await db.q(
    'SELECT $which k,e.date,e.source_type st,e.source_id sid,e.description,a.name acc,l.debit_base d,l.credit_base c $joined WHERE e.date BETWEEN ? AND ?$skip ORDER BY e.date,e.id,l.id',
    [...args, from, to, ...skipArgs],
  )) {
    final k = r['k'] as int?;
    if (k == null) continue;
    final d = r['d'] as int, c = r['c'] as int;
    out[k].add(LedgerLine(r, d, c, balance[k] += d - c));
  }
  return [for (var i = 0; i < lines.length; i++) (opening[i], out[i])];
}

/// The movements of [lines] between [from] and [to], with the balance carried
/// in from before [from].
Future<(int, List<LedgerLine>)> ledgerOf(
  AppDatabase db,
  Lines lines,
  String from,
  String to, {
  bool undone = true,
}) async {
  final (where, args) = lines;
  final (skip, skipArgs) = undoneHidden(undone, from, to);
  final opening = await db.q1(
    'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE $where AND e.date<?',
    [...args, from],
  );
  var balance = opening!['v'] as int;
  final start = balance;
  final rows = await db.q(
    'SELECT e.date,e.source_type st,e.source_id sid,e.description,a.name acc,l.debit_base d,l.credit_base c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE $where AND e.date BETWEEN ? AND ?$skip ORDER BY e.date,e.id,l.id',
    [...args, from, to, ...skipArgs],
  );
  return (
    start,
    [
      for (final r in rows)
        LedgerLine(
          r,
          r['d'] as int,
          r['c'] as int,
          balance += (r['d'] as int) - (r['c'] as int),
        ),
    ],
  );
}
