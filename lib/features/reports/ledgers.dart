// The journal and the general ledger: every posted line, by date and by
// account, in the base currency.
import '../../core/accounting/accounting_service.dart' show AppException;
import '../../core/accounting/chart_service.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import 'report_defs.dart';

Future<RData> journalReport(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final rows = await sv.db.q(
    'SELECT e.date,e.entry_no,e.source_type st,e.source_id sid,e.description,a.code,a.name acc,'
    "COALESCE(c.name,x.name,w.name,'') sub,l.debit_base d,l.credit_base c "
    'FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id JOIN accounts a ON a.id=l.account_id '
    'LEFT JOIN contacts c ON c.id=l.contact_id LEFT JOIN cashboxes x ON x.id=l.cashbox_id LEFT JOIN employees w ON w.id=l.employee_id '
    'WHERE e.date BETWEEN ? AND ? ORDER BY e.date,e.id,l.id',
    [p.from, p.to],
  );
  String m(int v) => v == 0 ? '' : fmtMoney(v, base);
  int sum(String k) => rows.fold(0, (a, r) => a + (r[k] as int));
  return RData(
    ['التاريخ', 'القيد', 'المستند', 'البيان', 'الحساب', 'مدين', 'دائن'],
    [
      for (final r in rows)
        [
          '${r['date']}',
          '${r['entry_no']}',
          typeLabel('${r['st']}'),
          '${r['description'] ?? ''}',
          [
            '${r['code']} ${r['acc']}',
            '${r['sub']}',
          ].where((x) => x.isNotEmpty).join(' - '),
          m(r['d'] as int),
          m(r['c'] as int),
        ],
    ],
    numeric: {5, 6},
    refs: [for (final r in rows) '${r['st']}:${r['sid']}'],
    totals: rows.isEmpty
        ? null
        : ['', '', '', '', 'الإجمالي', m(sum('d')), m(sum('c'))],
    note: 'بالعملة المحاسبية $base',
  );
}

/// One account, or every account that has a balance or moved: the balance
/// brought in, each line, and the balance after it.
Future<RData> generalLedger(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final nodes = <ChartNode>[];
  final tree = await chartOfAccounts(sv.db, p.to, from: p.from);
  if (p.account.isEmpty) {
    // the accounts themselves, each with everything posted under it
    void leaves(ChartNode n) {
      if (n.code.length >= 4 && !n.group && n.code != '33') {
        nodes.add(n);
      } else {
        n.children.forEach(leaves);
      }
    }

    tree.forEach(leaves);
  } else {
    ChartNode? find(List<ChartNode> list) {
      for (final n in list) {
        final hit = n.code == p.account ? n : find(n.children);
        if (hit != null) return hit;
      }
      return null;
    }

    final only = find(tree);
    if (only == null) {
      throw AppException('الحساب المحدد لم يعد موجوداً؛ اختر حساباً آخر');
    }
    nodes.add(only);
  }
  String side(int v) => v == 0
      ? fmtMoney(0, base)
      : '${fmtMoney(v.abs(), base)} ${v > 0 ? 'مدين' : 'دائن'}';
  final out = <List<String>>[];
  final refs = <String?>[];
  final strong = <int>{};
  var debit = 0, credit = 0;
  void put(List<String> row, [String? ref, bool set = false]) {
    if (set) strong.add(out.length);
    out.add(row);
    refs.add(ref);
  }

  final read = await ledgersOf(
    sv.db,
    [for (final n in nodes) n.lines],
    p.from,
    p.to,
    undone: p.undone,
  );
  for (var i = 0; i < nodes.length; i++) {
    final n = nodes[i];
    final (opening, lines) = read[i];
    if (opening == 0 && lines.isEmpty) continue;
    final title = n.code.contains('-') ? n.name : '${n.code} ${n.name}';
    put(['', title, 'رصيد سابق', '', '', side(opening)], null, true);
    for (final l in lines) {
      debit += l.debit;
      credit += l.credit;
      put([
        '${l.row['date']}',
        typeLabel('${l.row['st']}'),
        '${l.row['description'] ?? ''}',
        l.debit == 0 ? '' : fmtMoney(l.debit, base),
        l.credit == 0 ? '' : fmtMoney(l.credit, base),
        side(l.balance),
      ], '${l.row['st']}:${l.row['sid']}');
    }
  }
  return RData(
    ['التاريخ', 'المستند', 'البيان', 'مدين', 'دائن', 'الرصيد'],
    out,
    numeric: {3, 4, 5},
    refs: refs,
    strong: strong,
    totals: out.isEmpty
        ? null
        : [
            '',
            '',
            'مجموع الحركة',
            fmtMoney(debit, base),
            fmtMoney(credit, base),
            '',
          ],
    note: 'بالعملة المحاسبية $base',
  );
}
