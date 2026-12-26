// The chart of accounts as a tree with balances, and the ledger of any node.
// Read only: everything comes from the journal, in the base currency.
import 'dart:convert';

import '../database/app_database.dart';

/// Lines a node stands for: a WHERE fragment over journal_lines l / accounts a.
typedef Lines = (String, List<Object?>);

class ChartNode {
  ChartNode(this.code, this.name, this.lines);
  final String code, name;
  final Lines lines;
  final children = <ChartNode>[];
  int debit = 0, credit = 0;

  /// Kept by the program; accounts added by hand may be renamed or removed.
  bool system = true, expenseType = false, stopped = false;

  /// Positive: debit balance.
  int get balance => debit - credit;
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

/// The five classes, their accounts and sub-accounts, balanced up to [asOf].
/// Partners' accounts (33xx) are grouped under one heading.
Future<List<ChartNode>> chartOfAccounts(AppDatabase db, String asOf) async {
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
  final byCode = <String, ChartNode>{};
  final accounts = await db.q(
    'SELECT code,name,is_system FROM accounts ORDER BY code',
  );
  for (final a in accounts) {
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
      ..expenseType = ids.isNotEmpty
      ..stopped = ids.isNotEmpty && ids.every(stopped.contains);
    byCode[code] = node;
    final sums = await db.q1(
      'SELECT COALESCE(SUM(l.debit_base),0) d,COALESCE(SUM(l.credit_base),0) c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND e.date<=?',
      [code, asOf],
    );
    node
      ..debit = sums!['d'] as int
      ..credit = sums['c'] as int;
    final detail = _details[code];
    if (detail != null) {
      final (column, table) = detail;
      for (final r in await db.q(
        'SELECT x.id,x.name,SUM(l.debit_base) d,SUM(l.credit_base) c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id JOIN $table x ON x.id=l.$column WHERE a.code=? AND e.date<=? GROUP BY x.id ORDER BY x.name',
        [code, asOf],
      )) {
        node.children.add(
          ChartNode('$code-${r['id']}', '${r['name']}', (
              'a.code=? AND l.$column=?',
              [code, r['id']],
            ))
            ..debit = r['d'] as int
            ..credit = r['c'] as int,
        );
      }
    }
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
      partners
        ..debit += n.debit
        ..credit += n.credit;
    }
    final equity = roots['3']!.children;
    final at = equity.indexWhere((n) => n.code.compareTo('33') > 0);
    equity.insert(at < 0 ? equity.length : at, partners);
  }
  // sub-accounts add up into their account
  for (final n in byCode.values) {
    for (final c in n.children) {
      if (c.code.length > 4 && !c.code.contains('-')) {
        n
          ..debit += c.debit
          ..credit += c.credit;
      }
    }
  }
  for (final root in roots.values) {
    for (final n in root.children) {
      root
        ..debit += n.debit
        ..credit += n.credit;
    }
  }
  return [...roots.values];
}

class LedgerLine {
  LedgerLine(this.row, this.debit, this.credit, this.balance);
  final DRow row;
  final int debit, credit, balance;
}

/// The movements of [lines] between [from] and [to], with the balance carried
/// in from before [from].
Future<(int, List<LedgerLine>)> ledgerOf(
  AppDatabase db,
  Lines lines,
  String from,
  String to,
) async {
  final (where, args) = lines;
  final opening = await db.q1(
    'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE $where AND e.date<?',
    [...args, from],
  );
  var balance = opening!['v'] as int;
  final start = balance;
  final rows = await db.q(
    'SELECT e.date,e.source_type st,e.source_id sid,e.description,a.name acc,l.debit_base d,l.credit_base c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE $where AND e.date BETWEEN ? AND ? ORDER BY e.date,e.id,l.id',
    [...args, from, to],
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
