import '../../core/accounting/chart_service.dart';
import '../../core/accounting/audit_center.dart';
import '../../core/accounting/accounting_service.dart' show AppException;
import '../../core/accounting/aging.dart';
import '../../core/excavation.dart';
import '../../core/fixed.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/grid_model.dart' show fold;
import 'cash_flow.dart';
import 'ledgers.dart';
import 'statements.dart';
import 'weekly.dart';

class RParams {
  RParams({
    required this.from,
    required this.to,
    this.cur = '',
    this.q = '',
    this.productId = 0,
    this.account = '',
    this.undone = false,
  });

  /// Statements: also the cancelled entries and the ones undoing them.
  bool undone;
  /// A node of the chart the report is narrowed to; empty for all of it.
  String account;
  String from, to, cur, q;
  int productId;
}

class RData {
  RData(
    this.headers,
    this.rows, {
    this.numeric = const {},
    this.totals,
    this.note = '',
    this.refs,
    this.lead = const [],
    this.subtotals = const [],
    this.strong = const {},
    this.noteInRows = false,
    this.footer = const [],
  });
  final List<String> headers;
  final List<List<String>> rows;
  final Set<int> numeric;
  final List<String>? totals;
  final String note;

  /// Optional per-row document reference (`kind:id`) opened on double click.
  final List<String?>? refs;

  /// Previous-balance rows shown above [rows], and the total rows below them
  /// (one per currency). Neither is a movement.
  final List<List<String>> lead, subtotals;

  /// Rows of [rows] that open or close a group, set apart like the above.
  final Set<int> strong;

  /// The note only repeats what [lead] and [subtotals] already show.
  final bool noteInRows;

  /// Printed under the table: declaration and signature lines.
  final List<String> footer;
}

/// A total line: [cells] by column, everything else empty.
List<String> _line(int width, Map<int, String> cells) => [
  for (var i = 0; i < width; i++) cells[i] ?? '',
];

/// Adds [values] into the running sums of [cur].
void _add(Map<String, List<int>> sums, String cur, List<int> values) {
  final t = sums.putIfAbsent(cur, () => List.filled(values.length, 0));
  for (var i = 0; i < values.length; i++) {
    t[i] += values[i];
  }
}

typedef RBuild = Future<RData> Function(Services sv, RParams p);

class RDef {
  const RDef(
    this.id,
    this.title,
    this.group,
    this.build, {
    this.needs = 'reports:view',
    this.filters = const {'range', 'cur', 'q'},
  });
  final String id, title, group, needs;
  final RBuild build;
  final Set<String> filters;
}

String _m(Object? v, [Object? cur]) =>
    fmtMoney((v as int?) ?? 0, cur as String?);

/// A rental priced by the cubic metre (digging pits), not by the hour.
bool _isDig(Map<String, Object?> r) =>
    parseExcavationNote(r['notes'] as String?) != null;

String _q(Object? v) => Fx.qty((v as int?) ?? 0);
String _like(RParams p) => '%${p.q.trim()}%';
String _cur(RParams p, String col) =>
    p.cur.isEmpty ? '' : " AND $col='${p.cur.replaceAll("'", '')}'";

/// Posted documents of [type] and its returns whose accounting effect falls in
/// [from, to]: a cancellation only removes a document from the period in which
/// its reversal entry is dated, so an old invoice cancelled later still shows
/// in its own period. Returns carry sign -1. All base-currency amounts are
/// exact fixed-point (never SQL REAL).
Future<List<DRow>> _docs(
  Services sv,
  RParams p,
  String type, {
  String extraWhere = '',
  int grain = 10, // 10: by day, 7: by month
}) async {
  final rows = await sv.db.q(
    """SELECT v.*, c.name cname,
         (SELECT MIN(r.date) FROM journal_entries r WHERE r.source_type='invoice' AND r.source_id=v.id AND r.kind='reversal') rev_date
       FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id
       WHERE v.doc_type IN (?,?) AND v.status IN ('posted','cancelled') AND v.number>0 AND EXISTS(SELECT 1 FROM journal_entries o WHERE o.source_type='invoice' AND o.source_id=v.id AND o.kind='orig')${_cur(p, 'v.currency_code')}$extraWhere
         AND ((v.date BETWEEN ? AND ?) OR (v.date < ? AND EXISTS(SELECT 1 FROM journal_entries r WHERE r.source_type='invoice' AND r.source_id=v.id AND r.kind='reversal' AND r.date BETWEEN ? AND ?)))""",
    [type, '${type}_return', p.from, p.to, p.from, p.from, p.to],
  );
  final out = <DRow>[];
  for (final r in rows) {
    final rev = r['rev_date'] as String?;
    final sign = (r['doc_type'] as String).endsWith('_return') ? -1 : 1;
    final inRange =
        (r['date'] as String).compareTo(p.from) >= 0 &&
        (r['date'] as String).compareTo(p.to) <= 0;
    final revIn =
        rev != null && rev.compareTo(p.from) >= 0 && rev.compareTo(p.to) <= 0;
    // each leg stands on the day (or month) it is dated; a document reversed
    // within the same one nets to nothing and is left out
    final sameMonth =
        rev != null &&
        rev.substring(0, grain) == (r['date'] as String).substring(0, grain);
    if (inRange && !(revIn && sameMonth)) {
      out.add({...r, 'sign': sign});
    }
    if (revIn && !(inRange && sameMonth)) {
      out.add({...r, 'date': rev, 'sign': -sign});
    }
  }
  return out;
}

/// Join that gives a document its accounting sign inside [from, to]: +1 when it
/// is dated in the range and not reversed by `to`, -1 when it is older and its
/// reversal entry falls in the range. A later cancellation therefore never
/// rewrites an earlier period. [alias] is the document table alias, [src] its
/// journal source type, [dateCol] its date column. Binds: from,to,to,from,from,to.
String _signed(String alias, String src, String dateCol) {
  String rev(String cond) =>
      "EXISTS(SELECT 1 FROM journal_entries je WHERE je.source_type='$src' AND je.source_id=$alias.id AND je.kind='reversal' AND $cond)";
  return "JOIN (SELECT 1 sg UNION ALL SELECT -1) sgn ON "
      "(sgn.sg=1 AND $alias.$dateCol BETWEEN ? AND ? AND NOT ${rev('je.date<=?')} AND ($alias.status='posted' OR ${rev('1=1')})) "
      "OR (sgn.sg=-1 AND $alias.$dateCol<? AND ${rev('je.date BETWEEN ? AND ?')})";
}

List<Object?> _signedArgs(RParams p) => [
  p.from,
  p.to,
  p.to,
  p.from,
  p.from,
  p.to,
];

Future<RData> _salesByPeriod(
  Services sv,
  RParams p,
  String type,
  int len,
) async {
  final docs = await _docs(sv, p, type, grain: len);
  final agg = <String, Map<String, int>>{};
  for (final r in docs) {
    final sg = r['sign'] as int;
    final k =
        '${(r['date'] as String).substring(0, len)}|${r['currency_code']}';
    final m = agg.putIfAbsent(
      k,
      () => {'n': 0, 't': 0, 'p': 0, 'r': 0, 'b': 0},
    );
    // a return, and the reversal of one, is not an invoice
    if (sg > 0 && !(r['doc_type'] as String).endsWith('_return')) {
      m['n'] = m['n']! + 1;
    }
    m['t'] = m['t']! + sg * (r['total'] as int);
    m['p'] = m['p']! + sg * (r['paid'] as int);
    m['r'] = m['r']! + sg * (r['remaining'] as int);
    m['b'] = m['b']! + sg * Fx.toBase(r['total'] as int, r['rate'] as int);
  }
  final keys = agg.keys.toList()
    ..sort((a, b) {
      final pa = a.split('|'), pb = b.split('|');
      final c = pa[0].compareTo(pb[0]);
      return c != 0 ? c : pa[1].compareTo(pb[1]);
    });
  final base = await sv.accounting.baseCurrency();
  final sums = <String, List<int>>{};
  for (final k in keys) {
    final m = agg[k]!;
    _add(sums, k.split('|')[1], [m['n']!, m['t']!, m['p']!, m['r']!, m['b']!]);
  }
  return RData(
    subtotals: [
      for (final e in sums.entries)
        _line(7, {
          0: 'المجموع',
          1: e.key,
          2: '${e.value[0]}',
          3: _m(e.value[1], e.key),
          4: _m(e.value[2], e.key),
          5: _m(e.value[3], e.key),
          6: _m(e.value[4]),
        }),
    ],
    [
      'الفترة',
      'العملة',
      'عدد الفواتير',
      'الصافي بعد المرتجعات',
      'المدفوع عند الإنشاء',
      'الآجل عند الإنشاء',
      'بالعملة المحاسبية ($base)',
    ],
    [
      for (final k in keys)
        [
          k.split('|')[0],
          k.split('|')[1],
          '${agg[k]!['n']}',
          _m(agg[k]!['t'], k.split('|')[1]),
          _m(agg[k]!['p'], k.split('|')[1]),
          _m(agg[k]!['r'], k.split('|')[1]),
          _m(agg[k]!['b']),
        ],
    ],
    numeric: {2, 3, 4, 5, 6},
    totals: [
      'الإجمالي المحاسبي',
      '',
      '${agg.values.fold<int>(0, (a, m) => a + m['n']!)}',
      '',
      '',
      '',
      _m(agg.values.fold<int>(0, (a, m) => a + m['b']!)),
    ],
  );
}

/// Net sales or purchases of each product ([byParty] false) or of each customer
/// or supplier. Parties and products are told apart by their record, not by
/// their name, and quantities of different units are never added.
Future<RData> _byItem(
  Services sv,
  RParams p,
  String type,
  String nameHeader, {
  bool byParty = false,
}) async {
  final like = fold(p.q.trim());
  final docs = await _docs(sv, p, type);
  final agg =
      <String, ({String name, String cur, List<int> v, Set<String> units})>{};
  for (final v in docs) {
    final its = await sv.db.q(
      'SELECT i.*, pr.name pname, u.name bunit FROM invoice_items i JOIN products pr ON pr.id=i.product_id JOIN units u ON u.id=pr.base_unit_id WHERE i.invoice_id=? ORDER BY i.id',
      [v['id']],
    );
    if (its.isEmpty) continue;
    final sg = v['sign'] as int;
    final cur = '${v['currency_code']}';
    final nets = [
      for (final i in its)
        (i['line_total'] as int) - (i['alloc_discount'] as int),
    ];
    // item bases add up to the document's base value exactly
    final docNet = nets.fold<int>(0, (a, b) => a + b);
    final shares = Fx.largestRemainder(
      Fx.toBase(docNet, v['rate'] as int),
      nets,
    );
    for (var k = 0; k < its.length; k++) {
      final name = byParty
          ? ((v['cname'] as String?) ?? (type == 'sale' ? 'نقدي' : 'بدون مورد'))
          : '${its[k]['pname']}';
      if (like.isNotEmpty && !fold(name).contains(like)) continue;
      final who = byParty ? v['contact_id'] : its[k]['product_id'];
      final m = agg.putIfAbsent(
        '$who|$cur',
        () => (name: name, cur: cur, v: [0, 0, 0], units: <String>{}),
      );
      m.units.add('${its[k]['bunit']}');
      m.v[0] += sg * (its[k]['qty_base'] as int);
      m.v[1] += sg * nets[k];
      m.v[2] += sg * shares[k];
    }
  }
  final rows = agg.values.toList()..sort((a, b) => b.v[2].compareTo(a.v[2]));
  final sums = <String, List<int>>{};
  for (final r in rows) {
    _add(sums, r.cur, [r.v[1], r.v[2]]);
  }
  return RData(
    subtotals: [
      for (final e in sums.entries)
        _line(6, {
          0: 'المجموع',
          1: e.key,
          4: _m(e.value[0], e.key),
          5: _m(e.value[1]),
        }),
    ],
    [nameHeader, 'العملة', 'الوحدة', 'الكمية', 'المبلغ', 'بالعملة المحاسبية'],
    [
      for (final r in rows)
        [
          r.name,
          r.cur,
          r.units.length == 1 ? r.units.first : 'وحدات مختلفة',
          r.units.length == 1 ? _q(r.v[0]) : '',
          _m(r.v[1], r.cur),
          _m(r.v[2]),
        ],
    ],
    numeric: {3, 4, 5},
    totals: rows.isEmpty
        ? null
        : _line(6, {
            0: 'المجموع',
            5: _m(rows.fold<int>(0, (a, r) => a + r.v[2])),
          }),
  );
}

Future<RData> _partyBalances(
  Services sv,
  RParams p,
  String acct,
  bool recv,
) async {
  final rows = await sv.db.q(
    "SELECT c.name,l.currency_code cur,SUM(l.debit_orig-l.credit_orig) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id JOIN contacts c ON c.id=l.contact_id JOIN journal_entries e ON e.id=l.entry_id WHERE a.code=? AND e.date<=? AND has(c.name,?)${_cur(p, 'l.currency_code')} GROUP BY c.id,cur HAVING b<>0 ORDER BY c.name",
    [acct, p.to, _like(p)],
  );
  final sums = <String, List<int>>{};
  for (final r in rows) {
    final v = r['b'] as int;
    _add(sums, '${r['cur']}', [v > 0 ? v : 0, v < 0 ? -v : 0]);
  }
  return RData(
    [recv ? 'الزبون' : 'المورد', 'العملة', 'مدين', 'دائن'],
    [
      for (final r in rows)
        ['${r['name']}', '${r['cur']}', ..._sides(r['b'] as int, r['cur'])],
    ],
    numeric: {2, 3},
    subtotals: [
      for (final e in sums.entries)
        _line(4, {
          0: 'المجموع',
          1: e.key,
          2: _m(e.value[0], e.key),
          3: _m(e.value[1], e.key),
        }),
    ],
    note: 'مدين: عليه لنا • دائن: له علينا • الأرصدة بعملتها حتى ${p.to}',
  );
}

/// A ledger balance on its debit or credit side.
List<String> _sides(int v, Object? cur) => [
  v > 0 ? _m(v, cur) : '',
  v < 0 ? _m(-v, cur) : '',
];

/// Line detail from the same accounting-signed documents as the grouped
/// reports: discounts, returns (negative) and later cancellations (on the date
/// of the reversal entry).
Future<RData> _salesItems(
  Services sv,
  RParams p, [
  String type = 'sale',
]) async {
  final none = type == 'sale' ? 'نقدي' : 'بدون مورد';
  final docs = await _docs(sv, p, type);
  final lines = <({String date, int id, String kind, DRow v, DRow i})>[];
  final byDoc = <int, List<DRow>>{};
  if (docs.isNotEmpty) {
    final ids = {for (final v in docs) v['id'] as int}.join(',');
    for (final i in await sv.db.q(
      'SELECT i.*, pr.name pname, u.name uname FROM invoice_items i JOIN products pr ON pr.id=i.product_id JOIN units u ON u.id=i.unit_id WHERE i.invoice_id IN ($ids)${p.productId > 0 ? ' AND i.product_id=${p.productId}' : ''} ORDER BY i.id',
    )) {
      byDoc.putIfAbsent(i['invoice_id'] as int, () => []).add(i);
    }
  }
  for (final v in docs) {
    final ret = (v['doc_type'] as String).endsWith('_return');
    // a sign opposite to the document's nature is its reversal
    final reversed = (v['sign'] as int) != (ret ? -1 : 1);
    final its = byDoc[v['id'] as int] ?? const <DRow>[];
    for (final i in its) {
      lines.add((
        date: (reversed ? v['rev_date'] : v['date']) as String,
        id: v['id'] as int,
        kind: '${reversed ? 'إلغاء ' : ''}${ret ? 'مرتجع' : 'فاتورة'}',
        v: v,
        i: i,
      ));
    }
  }
  lines.sort((a, b) {
    final c = a.date.compareTo(b.date);
    return c != 0 ? c : a.id.compareTo(b.id);
  });
  var gross = 0, disc = 0, qty = 0;
  final curs = <String>{}, units = <String>{};
  final rows = <List<String>>[];
  for (final l in lines) {
    final sg = l.v['sign'] as int;
    final cur = l.v['currency_code'] as String;
    final g = l.i['line_total'] as int, dc = l.i['alloc_discount'] as int;
    final q = l.i['qty'] as int;
    curs.add(cur);
    units.add('${l.i['pname']}|${l.i['uname']}');
    gross += sg * g;
    disc += sg * dc;
    qty += sg * q;
    rows.add([
      l.date,
      l.kind,
      '${l.v['fiscal_year']}-${l.v['number']}',
      (l.v['cname'] as String?) ?? none,
      '${l.i['pname']}',
      '${l.i['uname']}',
      _q(sg * q),
      _m(l.i['unit_price'], cur),
      _m(sg * g, cur),
      _m(sg * dc, cur),
      _m(sg * (g - dc), cur),
      cur,
    ]);
  }
  final one = curs.length == 1;
  final sums = <String, List<int>>{};
  if (!one) {
    for (final l in lines) {
      final sg = l.v['sign'] as int;
      final g = l.i['line_total'] as int, dc = l.i['alloc_discount'] as int;
      _add(sums, l.v['currency_code'] as String, [
        sg * g,
        sg * dc,
        sg * (g - dc),
      ]);
    }
  }
  return RData(
    subtotals: [
      for (final e in sums.entries)
        _line(12, {
          0: 'المجموع',
          8: _m(e.value[0], e.key),
          9: _m(e.value[1], e.key),
          10: _m(e.value[2], e.key),
          11: e.key,
        }),
    ],
    [
      'التاريخ',
      'النوع',
      'رقم الفاتورة',
      type == 'sale' ? 'الزبون' : 'المورد',
      'المادة',
      'الوحدة',
      'الكمية',
      'السعر',
      'قبل الخصم',
      'الخصم',
      'الصافي',
      'العملة',
    ],
    rows,
    numeric: {6, 7, 8, 9, 10},
    totals: rows.isEmpty
        ? null
        : [
            'المجموع',
            '${rows.length} بند',
            '',
            '',
            '',
            '',
            units.length == 1 ? _q(qty) : '',
            '',
            one ? _m(gross, curs.first) : '',
            one ? _m(disc, curs.first) : '',
            one ? _m(gross - disc, curs.first) : '',
            one ? curs.first : '',
          ],
  );
}

/// Each debt not paid off yet as of the end date, the oldest paid first.
Future<RData> _openReport(Services sv, RParams p, bool recv) async {
  final accId = await sv.accounting.accountId(recv ? '1200' : '2100');
  final parties = await sv.db.q(
    "SELECT c.id,c.name,l.currency_code cur FROM journal_lines l JOIN contacts c ON c.id=l.contact_id WHERE l.account_id=? AND has(c.name,?)${_cur(p, 'l.currency_code')} GROUP BY c.id,l.currency_code ORDER BY c.name",
    [accId, _like(p)],
  );
  final rows = <List<String>>[];
  final refs = <String?>[];
  final sums = <String, int>{};
  for (final r in parties) {
    final cur = '${r['cur']}';
    for (final it in await openItems(
      sv.db,
      accId,
      r['id'] as int,
      cur,
      p.to,
      receivable: recv,
    )) {
      final doc = it.source == 'invoice'
          ? await sv.db.q1(
              "SELECT fiscal_year||'-'||number n FROM invoices WHERE id=?",
              [it.sourceId],
            )
          : null;
      sums[cur] = (sums[cur] ?? 0) + it.left;
      rows.add([
        '${r['name']}',
        doc == null ? 'رصيد أو قيد سابق' : 'فاتورة ${doc['n']}',
        it.date,
        cur,
        _m(it.amount, cur),
        _m(it.amount - it.left, cur),
        _m(it.left, cur),
      ]);
      refs.add('${it.source}:${it.sourceId}');
    }
  }
  return RData(
    [
      recv ? 'الزبون' : 'المورد',
      'المستند',
      'التاريخ',
      'العملة',
      'المبلغ',
      'المسدد منه',
      'المتبقي',
    ],
    rows,
    refs: refs,
    numeric: {4, 5, 6},
    subtotals: [
      for (final e in sums.entries)
        ['المجموع', '', '', e.key, '', '', _m(e.value, e.key)],
    ],
    note: 'التسديدات والمرتجعات تُطرح من الأقدم فالأحدث.',
  );
}

Future<RData> _agingReport(Services sv, RParams p, bool recv) async {
  final accId = await sv.accounting.accountId(recv ? '1200' : '2100');
  final parties = await sv.db.q(
    "SELECT c.id,c.name,l.currency_code cur FROM journal_lines l JOIN contacts c ON c.id=l.contact_id WHERE l.account_id=? AND has(c.name,?)${_cur(p, 'l.currency_code')} GROUP BY c.id,l.currency_code ORDER BY c.name",
    [accId, _like(p)],
  );
  final rows = <List<String>>[];
  final sums = <String, List<int>>{};
  for (final r in parties) {
    final a = await agingFor(
      sv.db,
      accId,
      r['id'] as int,
      '${r['cur']}',
      p.to,
      receivable: recv,
    );
    if (a.total == 0) continue;
    final cur = '${r['cur']}';
    final t = sums.putIfAbsent(cur, () => [0, 0, 0, 0, 0, 0]);
    for (var i = 0; i < 5; i++) {
      t[i] += a.values[i];
    }
    t[5] += a.total;
    rows.add([
      '${r['name']}',
      cur,
      for (final v in a.values) _m(v, cur),
      _m(a.total, cur),
    ]);
  }
  return RData(
    [recv ? 'الزبون' : 'المورد', 'العملة', ...Aging.labels, 'الإجمالي'],
    rows,
    subtotals: [
      for (final e in sums.entries)
        ['المجموع', e.key, for (final v in e.value) _m(v, e.key)],
    ],
    numeric: {2, 3, 4, 5, 6, 7},
    note:
        'العمر محسوب من تاريخ كل فاتورة غير مسددة حتى ${p.to}؛ الدفعات تُسدّد أقدم الفواتير أولاً.',
  );
}

final reportDefs = <RDef>[
  RDef(
    'sales_daily',
    'الحركة اليومية - مبيعات',
    'تجارية ومخزنية',
    _salesItems,
    filters: {'range', 'cur', 'product'},
  ),
  RDef(
    'sales_monthly',
    'ملخص الحركة - مبيعات شهرياً',
    'تجارية ومخزنية',
    (sv, p) => _salesByPeriod(sv, p, 'sale', 7),
    filters: {'range', 'cur'},
  ),
  RDef(
    'purch_daily',
    'الحركة اليومية - مشتريات',
    'تجارية ومخزنية',
    (sv, p) => _salesItems(sv, p, 'purchase'),
    needs: 'cost.view',
    filters: {'range', 'cur', 'product'},
  ),
  RDef(
    'purch_monthly',
    'ملخص الحركة - مشتريات شهرياً',
    'تجارية ومخزنية',
    (sv, p) => _salesByPeriod(sv, p, 'purchase', 7),
    needs: 'cost.view',
    filters: {'range', 'cur'},
  ),
  RDef(
    'sales_product',
    'إجمالي حركة المواد - مبيعات',
    'تجارية ومخزنية',
    (sv, p) => _byItem(sv, p, 'sale', 'المادة'),
  ),
  RDef(
    'sales_customer',
    'المبيعات حسب الزبون',
    'تجارية ومخزنية',
    (sv, p) => _byItem(sv, p, 'sale', 'الزبون', byParty: true),
  ),
  RDef(
    'purch_supplier',
    'المشتريات حسب المورد',
    'تجارية ومخزنية',
    (sv, p) => _byItem(sv, p, 'purchase', 'المورد', byParty: true),
    needs: 'cost.view',
  ),
  RDef(
    'open_customers',
    'المتبقي على فواتير الزبائن',
    'مالية',
    (sv, p) => _openReport(sv, p, true),
    needs: 'reports:view',
    filters: {'asof', 'cur', 'q'},
  ),
  RDef(
    'open_suppliers',
    'المتبقي على فواتير الموردين',
    'مالية',
    (sv, p) => _openReport(sv, p, false),
    needs: 'reports:view',
    filters: {'asof', 'cur', 'q'},
  ),
  RDef(
    'aging_customers',
    'أعمار ديون الزبائن',
    'مالية',
    (sv, p) => _agingReport(sv, p, true),
    needs: 'reports:view',
    filters: {'asof', 'cur', 'q'},
  ),
  RDef(
    'aging_suppliers',
    'أعمار ديون الموردين',
    'مالية',
    (sv, p) => _agingReport(sv, p, false),
    needs: 'reports:view',
    filters: {'asof', 'cur', 'q'},
  ),
  RDef(
    'weekly',
    'تقرير الأعمال الأسبوعي',
    'مالية',
    weeklyReport,
    needs: 'reports.financial',
    filters: {'range'},
  ),
  RDef('stock_balances', 'جرد المواد', 'تجارية ومخزنية', (sv, p) async {
    final rows = await sv.db.q(
      "SELECT p.code,p.name,u.name unit,COALESCE(b.qty,0) q,p.min_stock mn FROM products p JOIN units u ON u.id=p.base_unit_id LEFT JOIN stock_balances b ON b.product_id=p.id WHERE p.active=1 AND has(p.name,?) ORDER BY p.code",
      [_like(p)],
    );
    return RData(
      ['الرمز', 'المادة', 'الوحدة', 'الرصيد', 'الحد الأدنى', 'الحالة'],
      [
        for (final r in rows)
          [
            '${r['code']}',
            '${r['name']}',
            '${r['unit']}',
            _q(r['q']),
            _q(r['mn']),
            (r['q'] as int) <= (r['mn'] as int) ? 'نقص' : 'جيد',
          ],
      ],
      numeric: {3, 4},
      note: () {
        final per = <String, int>{};
        for (final r in rows) {
          per['${r['unit']}'] = (per['${r['unit']}'] ?? 0) + (r['q'] as int);
        }
        return 'الأرصدة الحالية • ${rows.length} مادة • المجموع حسب الوحدة: ${per.entries.map((e) => '${e.key} ${_q(e.value)}').join('، ')}';
      }(),
    );
  }, filters: {'q'}),
  RDef('product_moves', 'حركة مادة', 'تجارية ومخزنية', (sv, p) async {
    final rows = await sv.db.q(
      "SELECT m.product_id pid,m.date,p.name,u.name unit,m.type,m.qty_base,m.doc_no,m.notes,m.source_type st,m.source_id sid FROM inventory_movements m JOIN products p ON p.id=m.product_id JOIN units u ON u.id=p.base_unit_id WHERE has(p.name,?) AND m.date<=? AND NOT (m.source_type='invoice' AND m.source_id IN (SELECT id FROM invoices WHERE number<0)) ORDER BY p.name,m.product_id,m.date,m.id",
      [_like(p), p.to],
    );
    final byItem = <int, List<DRow>>{};
    for (final r in rows) {
      byItem.putIfAbsent(r['pid'] as int, () => []).add(r);
    }
    final out = <List<String>>[];
    final refs = <String?>[];
    final strong = <int>{};
    void row(List<String> cells, [String? ref]) {
      if (ref == null) strong.add(out.length);
      out.add(cells);
      refs.add(ref);
    }

    var count = 0;
    for (final moves in byItem.values) {
      final within = [
        for (final r in moves)
          if ((r['date'] as String).compareTo(p.from) >= 0) r,
      ];
      if (within.isEmpty) continue;
      final name = '${moves.first['name']}', unit = '${moves.first['unit']}';
      var run = moves
          .where((r) => (r['date'] as String).compareTo(p.from) < 0)
          .fold<int>(0, (a, r) => a + (r['qty_base'] as int));
      row(_line(8, {0: p.from, 1: name, 3: 'رصيد سابق', 4: unit, 7: _q(run)}));
      var inn = 0, gone = 0;
      for (final r in within) {
        final q = r['qty_base'] as int;
        run += q;
        if (q > 0) {
          inn += q;
        } else {
          gone -= q;
        }
        count++;
        row([
          '${r['date']}',
          name,
          '${_mt('${r['type']}')} ${docCode('${r['doc_no'] ?? ''}')}'.trim(),
          '${r['notes'] ?? ''}',
          unit,
          q > 0 ? _q(q) : '',
          q < 0 ? _q(-q) : '',
          _q(run),
        ], '${r['st']}:${r['sid']}');
      }
      row(
        _line(8, {
          1: name,
          3: 'المجموع',
          4: unit,
          5: _q(inn),
          6: _q(gone),
          7: _q(run),
        }),
      );
    }
    return RData(
      [
        'التاريخ',
        'المادة',
        'المستند',
        'البيان',
        'الوحدة',
        'وارد',
        'صادر',
        'الرصيد',
      ],
      out,
      numeric: {5, 6, 7},
      refs: refs,
      strong: strong,
      note: 'اكتب اسم المادة في خانة البحث لعرض مادة واحدة • $count حركة',
    );
  }, filters: {'range', 'q'}),
  RDef('stock_counts', 'جرد المخزون', 'تجارية ومخزنية', (sv, p) async {
    final rows = await sv.db.q(
      "SELECT c.date,c.fiscal_year||'-'||c.number no,pr.name,i.book_qty,i.actual_qty,i.diff_qty,i.diff_value,i.reason FROM stock_count_items i JOIN stock_counts c ON c.id=i.count_id JOIN products pr ON pr.id=i.product_id WHERE c.number>0 AND c.date BETWEEN ? AND ? AND has(pr.name,?) ORDER BY c.date,c.id",
      [p.from, p.to, _like(p)],
    );
    return RData(
      [
        'التاريخ',
        'رقم الجرد',
        'المادة',
        'الدفتري',
        'الفعلي',
        'الفرق',
        'قيمة الفرق',
        'السبب',
      ],
      [
        for (final r in rows)
          [
            '${r['date']}',
            '${r['no']}',
            '${r['name']}',
            _q(r['book_qty']),
            _q(r['actual_qty']),
            _q(r['diff_qty']),
            _m(r['diff_value']),
            '${r['reason'] ?? ''}',
          ],
      ],
      numeric: {3, 4, 5, 6},
      totals: rows.isEmpty
          ? null
          : _line(8, {
              0: 'المجموع',
              6: _m(rows.fold<int>(0, (a, r) => a + (r['diff_value'] as int))),
            }),
    );
  }, filters: {'range', 'q'}),
  RDef(
    'stock_value',
    'جرد المواد بالقيمة',
    'تجارية ومخزنية',
    (sv, p) async {
      final rows = await sv.db.q(
        "SELECT pr.name,u.name unit,b.qty,b.value_base v FROM stock_balances b JOIN products pr ON pr.id=b.product_id JOIN units u ON u.id=pr.base_unit_id WHERE (b.qty<>0 OR b.value_base<>0) AND has(pr.name,?) ORDER BY pr.name",
        [_like(p)],
      );
      final base = await sv.accounting.baseCurrency();
      return RData(
        ['المادة', 'الوحدة', 'الرصيد', 'متوسط التكلفة', 'القيمة ($base)'],
        [
          for (final r in rows)
            [
              '${r['name']}',
              '${r['unit']}',
              _q(r['qty']),
              (r['qty'] as int) > 0
                  ? Fx.money(
                      Fx.mulDiv(r['v'] as int, Fx.qScale, r['qty'] as int),
                      decimals: 4,
                    )
                  : '0',
              _m(r['v']),
            ],
        ],
        numeric: {2, 3, 4},
        totals: [
          'المجموع',
          '',
          '',
          '',
          _m(rows.fold<int>(0, (a, r) => a + (r['v'] as int))),
        ],
      );
    },
    needs: 'cost.view',
    filters: {'q'},
  ),
  RDef(
    'product_profit',
    'ربحية المواد',
    'تجارية ومخزنية',
    (sv, p) async {
      final rows = await sv.profit.byProduct(
        from: p.from,
        to: p.to,
        like: _like(p),
      );
      int t(String k) => rows.fold<int>(0, (a, r) => a + (r[k] as int));
      return RData(
        [
          'المادة',
          'الكمية',
          'صافي المبيعات',
          'صافي التكلفة',
          'الربح',
          'الهامش %',
          'حالة التكلفة',
        ],
        [
          for (final r in rows)
            [
              '${r['name']}${r['provisional'] == true ? ' *' : ''}',
              _q(r['q']),
              _m(r['rev']),
              _m(r['cost']),
              _m(r['profit']),
              (r['rev'] as int) <= 0
                  ? '—'
                  : Fx.fmt(
                      Fx.mulDiv(
                        (r['rev'] as int) - (r['cost'] as int),
                        100 * Fx.mScale,
                        r['rev'] as int,
                      ),
                      Fx.mScale,
                      decimals: 1,
                    ),
              '${r['status']}',
            ],
        ],
        numeric: {1, 2, 3, 4, 5},
        totals: [
          'المجموع',
          '',
          _m(t('rev')),
          _m(t('cost')),
          _m(t('rev') - t('cost')),
          '',
          '',
        ],
        note:
            'بالعملة المحاسبية. صافي المبيعات = المبيعات − الخصومات − المرتجعات. (*) تكلفة غير نهائية: مادة مباعة بالسالب بانتظار شراء يسوّي تكلفتها.',
      );
    },
    needs: 'profit.view',
    filters: {'range', 'q'},
  ),
  RDef(
    'negative_stock',
    'المبيعات بالسالب غير المسوّاة',
    'تجارية ومخزنية',
    (sv, p) async {
      final rows = await sv.db.q(
        "SELECT l.id, l.sale_date, pr.name, v.number, l.original_negative_qty oq, l.remaining_negative_qty rq, l.provisional_unit_cost uc, l.remaining_provisional_cost rc, l.cost_source, l.status FROM negative_stock_layers l JOIN products pr ON pr.id=l.product_id LEFT JOIN invoices v ON v.id=l.source_invoice_id WHERE l.status IN ('open','partial') ORDER BY l.sale_date, l.id",
      );
      return RData(
        [
          'التاريخ',
          'الفاتورة',
          'المادة',
          'الكمية المباعة بالسالب',
          'المتبقي',
          'تكلفة مؤقتة/وحدة',
          'تكلفة مؤقتة متبقية',
          'مصدر التكلفة',
        ],
        [
          for (final r in rows)
            [
              '${r['sale_date']}',
              '${r['number'] ?? ''}',
              '${r['name']}',
              _q(r['oq']),
              _q(r['rq']),
              _m(r['uc']),
              _m(r['rc']),
              r['cost_source'] == 'estimate' ? 'تقدير معتمد' : 'آخر تكلفة',
            ],
        ],
        numeric: {3, 4, 5, 6},
        totals: [
          'المجموع',
          '',
          '',
          '',
          '',
          '',
          _m(rows.fold<int>(0, (a, r) => a + (r['rc'] as int))),
          '',
        ],
        note: 'تُسوّى تلقائياً عند أول شراء/استلام للمادة (الأقدم أولاً).',
      );
    },
    needs: 'cost.view',
    filters: {},
  ),
];

String _mt(String t) =>
    const {
      'opening': 'رصيد افتتاحي',
      'purchase': 'شراء',
      'sale': 'بيع',
      'purchase_return': 'مرتجع شراء',
      'sale_return': 'مرتجع بيع',
      'count_gain': 'زيادة جرد',
      'count_loss': 'نقصان جرد',
      'waste': 'تلف/هدر',
      'reversal': 'عكس',
    }[t] ??
    t;

Future<RData> _ledger(
  Services sv,
  RParams p,
  String where,
  List<Object?> args,
) async {
  final (skip, skipArgs) = undoneHidden(p.undone, p.from, p.to);
  final rows = await sv.db.q(
    "SELECT e.date,e.source_type st,e.source_id sid,e.description,a.name acc,l.currency_code cur,l.debit_orig d,l.credit_orig c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE $where AND e.date BETWEEN ? AND ? AND has(COALESCE(e.description,''),?)${_cur(p, 'l.currency_code')}$skip ORDER BY e.date,e.id,l.id",
    [...args, p.from, p.to, _like(p), ...skipArgs],
  );
  final sums = <String, List<int>>{};
  for (final r in rows) {
    _add(sums, '${r['cur']}', [r['d'] as int, r['c'] as int]);
  }
  return RData(
    subtotals: [
      for (final e in sums.entries)
        _line(7, {
          0: 'المجموع',
          4: e.key,
          5: _m(e.value[0], e.key),
          6: _m(e.value[1], e.key),
        }),
    ],
    ['التاريخ', 'المستند', 'البيان', 'الحساب', 'العملة', 'مدين', 'دائن'],
    [
      for (final r in rows)
        [
          '${r['date']}',
          typeLabel('${r['st']}'),
          '${r['description'] ?? ''}',
          '${r['acc']}',
          '${r['cur']}',
          _m(r['d'], r['cur']),
          _m(r['c'], r['cur']),
        ],
    ],
    numeric: {5, 6},
    refs: [for (final r in rows) '${r['st']}:${r['sid']}'],
  );
}

final reportDefs2 = <RDef>[
  RDef(
    'partners',
    'تقرير الشركاء الشامل',
    'مالية',
    partnersReport,
    needs: 'reports.financial',
    filters: {'range', 'q'},
  ),
  RDef('cash_moves', 'دفتر الصندوق', 'مالية', (sv, p) async {
    final (skip, skipArgs) = undoneHidden(p.undone, p.from, p.to);
    final rows = await sv.db.q(
      "SELECT e.date,c.id boxid,c.name box,e.source_type st,e.source_id sid,e.description,l.currency_code cur,l.debit_orig d,l.credit_orig cr FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN cashboxes c ON c.id=l.cashbox_id WHERE e.date BETWEEN ? AND ?${_cur(p, 'l.currency_code')}$skip ORDER BY e.date,e.id,l.id",
      [p.from, p.to, ...skipArgs],
    );
    // the search only chooses which movements are SHOWN: balances, totals and
    // the closing figure always come from every movement of the box
    final q = p.q.trim().toLowerCase();
    // the balance each box held before the period (stated once, not per row)
    final opening = <String, int>{};
    final names = <String, String>{
      for (final r in rows) '${r['boxid']}|${r['cur']}': '${r['box']}',
    };
    for (final r in await sv.db.q(
      "SELECT c.id boxid,c.name box,l.currency_code cur,SUM(l.debit_orig-l.credit_orig) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN cashboxes c ON c.id=l.cashbox_id WHERE e.date<?${_cur(p, 'l.currency_code')} GROUP BY c.id,l.currency_code",
      [p.from],
    )) {
      opening['${r['boxid']}|${r['cur']}'] = r['v'] as int;
      names['${r['boxid']}|${r['cur']}'] = '${r['box']}';
    }
    final run = {...opening};
    final inn = <String, int>{}, out = <String, int>{};
    final open0 = <String, int>{};
    final foundIn = <String, int>{}, foundOut = <String, int>{};
    final refs = <String>[];
    final out_rows = <List<String>>[];
    for (final r in rows) {
      final k = '${r['boxid']}|${r['cur']}';
      final cur = '${r['cur']}';
      run[k] = (run[k] ?? 0) + (r['d'] as int) - (r['cr'] as int);
      inn[cur] = (inn[cur] ?? 0) + (r['d'] as int);
      out[cur] = (out[cur] ?? 0) + (r['cr'] as int);
      if (q.isNotEmpty &&
          !'${r['description'] ?? ''}'.toLowerCase().contains(q)) {
        continue;
      }
      foundIn[cur] = (foundIn[cur] ?? 0) + (r['d'] as int);
      foundOut[cur] = (foundOut[cur] ?? 0) + (r['cr'] as int);
      refs.add('${r['st']}:${r['sid']}');
      out_rows.add([
        '${r['date']}',
        '${r['box']}',
        typeLabel('${r['st']}'),
        '${r['description'] ?? ''}',
        cur,
        _m(r['d'], r['cur']),
        _m(r['cr'], r['cur']),
        _m(run[k], r['cur']),
      ]);
    }
    for (final e in opening.entries) {
      final cur = e.key.split('|')[1];
      open0[cur] = (open0[cur] ?? 0) + e.value;
    }
    final curs = {...inn.keys, ...out.keys, ...open0.keys}.toList()..sort();
    return RData(
      [
        'التاريخ',
        'الصندوق',
        'المستند',
        'البيان',
        'العملة',
        'وارد',
        'صادر',
        'الرصيد',
      ],
      out_rows,
      numeric: {5, 6, 7},
      refs: refs,
      lead: [
        for (final k in names.keys.toList()..sort())
          _line(8, {
            0: p.from,
            1: names[k]!,
            3: 'رصيد سابق',
            4: k.split('|')[1],
            7: _m(opening[k] ?? 0, k.split('|')[1]),
          }),
      ],
      subtotals: [
        for (final c in curs)
          _line(8, {
            0: 'المجموع',
            4: c,
            5: _m(inn[c] ?? 0, c),
            6: _m(out[c] ?? 0, c),
            7: _m((open0[c] ?? 0) + (inn[c] ?? 0) - (out[c] ?? 0), c),
          }),
      ],
      noteInRows: q.isEmpty,
      // each currency separately: opening + in - out = closing
      note: [
        for (final c in curs)
          '$c: أول المدة ${_m(open0[c] ?? 0, c)} • وارد ${_m(inn[c] ?? 0, c)} • صادر ${_m(out[c] ?? 0, c)} • ختامي ${_m((open0[c] ?? 0) + (inn[c] ?? 0) - (out[c] ?? 0), c)}',
        if (q.isNotEmpty)
          for (final c in curs)
            '$c المطابق للبحث: وارد ${_m(foundIn[c] ?? 0, c)} • صادر ${_m(foundOut[c] ?? 0, c)}',
      ].join('\n'),
    );
  }, needs: 'reports.financial',
    filters: {'range', 'cur', 'q', 'undone'}),
  RDef(
    'cash_in_out',
    'المقبوضات والمدفوعات',
    'مالية',
    (sv, p) async {
      final (skip, skipArgs) = undoneHidden(p.undone, p.from, p.to);
      final rows = await sv.db.q(
        "SELECT c.name box,l.currency_code cur,e.source_type st,SUM(l.debit_orig) din,SUM(l.credit_orig) dout FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN cashboxes c ON c.id=l.cashbox_id WHERE e.date BETWEEN ? AND ?${_cur(p, 'l.currency_code')}$skip GROUP BY c.id,l.currency_code,e.source_type ORDER BY c.id,l.currency_code,e.source_type",
        [p.from, p.to, ...skipArgs],
      );
      final sums = <String, List<int>>{};
      for (final r in rows) {
        _add(sums, '${r['cur']}', [r['din'] as int, r['dout'] as int]);
      }
      return RData(
        subtotals: [
          for (final e in sums.entries)
            _line(5, {
              0: 'المجموع',
              1: e.key,
              3: _m(e.value[0], e.key),
              4: _m(e.value[1], e.key),
            }),
        ],
        ['الصندوق', 'العملة', 'نوع المستند', 'المقبوضات', 'المدفوعات'],
        [
          for (final r in rows)
            [
              '${r['box']}',
              '${r['cur']}',
              typeLabel('${r['st']}'),
              _m(r['din'], r['cur']),
              _m(r['dout'], r['cur']),
            ],
        ],
        numeric: {3, 4},
      );
    },
    needs: 'reports.financial',
    filters: {'range', 'cur', 'undone'},
  ),
  RDef(
    'customers_bal',
    'أرصدة الزبائن',
    'مالية',
    (sv, p) => _partyBalances(sv, p, '1200', true),
    needs: 'reports.financial',
    filters: {'asof', 'cur', 'q'},
  ),
  RDef(
    'suppliers_bal',
    'أرصدة الموردين',
    'مالية',
    (sv, p) => _partyBalances(sv, p, '2100', false),
    needs: 'reports.financial',
    filters: {'asof', 'cur', 'q'},
  ),
  RDef(
    'recv_pay',
    'الذمم المدينة والدائنة',
    'مالية',
    (sv, p) async {
      final rows = await sv.db.q(
        "SELECT a.name acc,l.currency_code cur,SUM(l.debit_orig-l.credit_orig) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code IN ('1200','2100')${_cur(p, 'l.currency_code')} GROUP BY a.id,l.currency_code",
        [],
      );
      return RData(
        ['الحساب', 'العملة', 'مدين', 'دائن'],
        [
          for (final r in rows)
            ['${r['acc']}', '${r['cur']}', ..._sides(r['b'] as int, r['cur'])],
        ],
        numeric: {2, 3},
        note: 'الرصيد الحالي لكل عملة',
      );
    },
    needs: 'reports.financial',
    filters: {'cur'},
  ),
  RDef(
    'expenses',
    'دفتر أستاذ المصاريف',
    'مالية',
    (sv, p) => _ledger(
      sv,
      p,
      // cost of goods, internal freight, exchange and count differences have
      // statements of their own
      "a.type='expense' AND substr(a.code,1,4) NOT IN ('5100','5390','5500','5600')",
      [],
    ),
    needs: 'reports.financial',
    filters: {'range', 'cur', 'q', 'undone'},
  ),
  RDef(
    'pnl',
    'قائمة الدخل (الأرباح والخسائر)',
    'القوائم الختامية',
    incomeStatement,
    needs: 'profit.view',
    filters: {'range', 'fiscal'},
  ),
  RDef(
    'cash_flow',
    'قائمة التدفقات النقدية',
    'القوائم الختامية',
    cashFlowStatement,
    needs: 'profit.view',
    filters: {'range', 'fiscal'},
  ),
  RDef(
    'balance_sheet',
    'الميزانية العمومية',
    'القوائم الختامية',
    balanceSheet,
    needs: 'profit.view',
    filters: {'asof'},
  ),
  RDef(
    'tax_return',
    'البيان الضريبي',
    'القوائم الختامية',
    taxReturn,
    needs: 'profit.view',
    filters: {'year'},
  ),
  RDef(
    'journal',
    'دفتر اليومية',
    'مالية',
    journalReport,
    needs: 'reports.financial',
    filters: {'range'},
  ),
  RDef(
    'ledger',
    'دفتر الأستاذ العام',
    'مالية',
    generalLedger,
    needs: 'reports.financial',
    filters: {'range', 'account', 'undone'},
  ),
  RDef(
    'trial',
    'ميزان المراجعة',
    'مالية',
    (sv, p) async {
      final rows = await sv.accounting.trialBalance(from: p.from, to: p.to);
      int sum(String k) => rows.fold<int>(0, (a, r) => a + (r[k] as int));
      // the accounts as a tree: each above what it is made of
      final out = <List<String>>[];
      final strong = <int>{};
      // opening dr/cr, movement dr/cr, closing dr/cr, over the detail lines
      final total = List.filled(6, 0);
      // what lies under an account is looked at first: an account that nets
      // to nothing still shows when something under it does not
      List<List<String>> walk(ChartNode n, int depth, Set<int> parents) {
        final below = <List<String>>[];
        final inner = <int>{};
        for (final c in n.children) {
          final sub = <int>{};
          final lines = walk(c, depth + 1, sub);
          inner.addAll(sub.map((x) => x + below.length));
          below.addAll(lines);
        }
        if (below.isEmpty && n.empty) return const [];
        final f = [
          n.opening > 0 ? n.opening : 0,
          n.opening < 0 ? -n.opening : 0,
          n.debit,
          n.credit,
          n.balance > 0 ? n.balance : 0,
          n.balance < 0 ? -n.balance : 0,
        ];
        if (below.isEmpty) {
          for (var i = 0; i < 6; i++) {
            total[i] += f[i];
          }
        } else {
          parents
            ..add(0)
            ..addAll(inner.map((x) => x + 1));
        }
        return [
          [
            n.code.contains('-') ? '' : n.code,
            '${'      ' * depth}${n.name}',
            for (final v in f) _m(v),
          ],
          ...below,
        ];
      }

      final tree = await chartOfAccounts(sv.db, p.to, from: p.from);
      ChartNode? find(List<ChartNode> list) {
        for (final n in list) {
          final hit = n.code == p.account ? n : find(n.children);
          if (hit != null) return hit;
        }
        return null;
      }

      final only = p.account.isEmpty ? null : find(tree);
      if (p.account.isNotEmpty && only == null) {
        throw AppException('الحساب المحدد لم يعد موجوداً؛ اختر حساباً آخر');
      }
      for (final root in only == null ? tree : [only]) {
        final parents = <int>{};
        final lines = walk(root, 0, parents);
        strong.addAll(parents.map((x) => x + out.length));
        out.addAll(lines);
      }
      // the tree must hold every line the journal holds
      final whole =
          only != null || (total[2] == sum('debit') && total[3] == sum('credit'));
      final label = only != null
          ? 'مجموع «${only.name}»'
          : !whole
          ? 'الإجمالي (تفاصيل ناقصة!)'
          : total[4] == total[5]
          ? 'الإجمالي (متوازن)'
          : 'الإجمالي (غير متوازن!)';
      return RData(
        [
          'الرمز',
          'الحساب',
          'افتتاحي مدين',
          'افتتاحي دائن',
          'حركة مدين',
          'حركة دائن',
          'ختامي مدين',
          'ختامي دائن',
        ],
        out,
        strong: strong,
        numeric: {2, 3, 4, 5, 6, 7},
        totals: out.isEmpty ? null : ['', label, for (final v in total) _m(v)],
        note:
            'بالعملة المحاسبية • صف الحساب الرئيسي صافي ما تحته، والإجمالي مجموع أرصدة الحسابات التفصيلية',
      );
    },
    needs: 'reports.financial',
    filters: {'range', 'account'},
  ),
  RDef(
    'attendance',
    'دوام العمال',
    'تشغيلية',
    (sv, p) async {
      final rows = await sv.db.q(
        "SELECT e.name,SUM(a.status='full') f,SUM(a.status='half') h,SUM(a.status='absent') x,SUM(a.overtime_hours) ot,SUM(a.late_hours+a.short_hours) sh FROM attendance a JOIN employees e ON e.id=a.employee_id WHERE a.date BETWEEN ? AND ? AND has(e.name,?) GROUP BY e.id ORDER BY e.name",
        [p.from, p.to, _like(p)],
      );
      return RData(
        [
          'العامل',
          'أيام كاملة',
          'نصف يوم',
          'غياب',
          'ساعات إضافية',
          'ساعات ناقصة/تأخير',
        ],
        [
          for (final r in rows)
            [
              '${r['name']}',
              '${r['f']}',
              '${r['h']}',
              '${r['x']}',
              _q(r['ot']),
              _q(r['sh']),
            ],
        ],
        numeric: {1, 2, 3, 4, 5},
        totals: rows.isEmpty
            ? null
            : [
                'المجموع',
                for (final k in ['f', 'h', 'x'])
                  '${rows.fold<int>(0, (a, r) => a + (r[k] as int))}',
                for (final k in ['ot', 'sh'])
                  _q(rows.fold<int>(0, (a, r) => a + (r[k] as int))),
              ],
      );
    },
    needs: 'employees:view',
    filters: {'range', 'q'},
  ),
  RDef(
    'wages',
    'الأجور والسلف',
    'تشغيلية',
    (sv, p) async {
      final rows = await sv.db.q(
        "SELECT v.id,e.name,v.currency_code cur,v.start_date,v.end_date,sgn.sg*v.earned earned,sgn.sg*v.advance_deducted advance_deducted,sgn.sg*v.net net FROM payroll_entries v JOIN employees e ON e.id=v.employee_id ${_signed('v', 'payroll', 'end_date')} WHERE has(e.name,?)${_cur(p, 'v.currency_code')} ORDER BY v.end_date,v.id",
        [..._signedArgs(p), _like(p)],
      );
      // an advance not deducted yet is money paid all the same
      final advances = await sv.db.q(
        "SELECT v.id,v.date,e.name,v.currency_code cur,sgn.sg*v.amount amount FROM vouchers v JOIN employees e ON e.id=v.employee_id ${_signed('v', 'voucher', 'date')} WHERE v.voucher_type='advance' AND has(e.name,?)${_cur(p, 'v.currency_code')} ORDER BY v.date,v.id",
        [..._signedArgs(p), _like(p)],
      );
      final paid = <String, int>{};
      for (final r in advances) {
        paid['${r['cur']}'] = (paid['${r['cur']}'] ?? 0) + (r['amount'] as int);
      }
      final sums = <String, List<int>>{};
      for (final cur in paid.keys) {
        _add(sums, cur, [0, 0, 0]);
      }
      for (final r in rows) {
        _add(sums, '${r['cur']}', [
          r['earned'] as int,
          r['advance_deducted'] as int,
          r['net'] as int,
        ]);
      }
      return RData(
        subtotals: [
          for (final e in sums.entries)
            _line(7, {
              0: 'المجموع',
              2: e.key,
              3: _m(e.value[0], e.key),
              4: _m(e.value[1], e.key),
              5: _m(e.value[2], e.key),
              6: _m(paid[e.key] ?? 0, e.key),
            }),
        ],
        [
          'العامل',
          'الفترة',
          'العملة',
          'المستحق',
          'السلف المخصومة',
          'الصافي',
          'سلف مدفوعة',
        ],
        [
          for (final r in rows)
            [
              '${r['name']}',
              '${r['start_date']} إلى ${r['end_date']}',
              '${r['cur']}',
              _m(r['earned'], r['cur']),
              _m(r['advance_deducted'], r['cur']),
              _m(r['net'], r['cur']),
              '',
            ],
          for (final r in advances)
            [
              '${r['name']}',
              'سلفة ${r['date']}',
              '${r['cur']}',
              '',
              '',
              '',
              _m(r['amount'], r['cur']),
            ],
        ],
        numeric: {3, 4, 5, 6},
        refs: [
          for (final r in rows) 'payroll:${r['id']}',
          for (final r in advances) 'voucher:${r['id']}',
        ],
      );
    },
    needs: 'payroll:view',
    filters: {'range', 'cur', 'q'},
  ),
  RDef(
    'trips_trailer',
    'نقلات التريلا',
    'تشغيلية',
    (sv, p) => _trips(sv, p, 'inbound'),
    needs: 'equipment:view',
  ),
  RDef(
    'driver_trips',
    'نقلات السائقين وحسابهم',
    'تشغيلية',
    _driverTrips,
    needs: 'equipment:view',
    filters: {'range', 'q'},
  ),
  RDef(
    'trips_tractor',
    'نقلات الجرار',
    'تشغيلية',
    (sv, p) => _trips(sv, p, 'outbound'),
    needs: 'equipment:view',
  ),
  RDef(
    'rental_hours',
    'ساعات تأجير التركس',
    'تشغيلية',
    (sv, p) async {
      final rows = await sv.db.q(
        "SELECT r.id,r.date,e.name en,COALESCE(c.name,'نقدي') party,r.site,sgn.sg*r.hours hours,r.notes,r.hour_rate,r.currency_code cur,sgn.sg*r.total total,sgn.sg*r.paid paid FROM equipment_rentals r JOIN equipment e ON e.id=r.equipment_id LEFT JOIN contacts c ON c.id=r.contact_id ${_signed('r', 'rental', 'date')} WHERE has(COALESCE(c.name,'نقدي'),?)${_cur(p, 'r.currency_code')} ORDER BY r.date,r.id",
        [..._signedArgs(p), _like(p)],
      );
      return RData(
        [
          'التاريخ',
          'الآلية',
          'الزبون',
          'الموقع',
          'الساعات',
          'الحجم م³',
          'السعر',
          'العملة',
          'الإجمالي',
          'المدفوع',
        ],
        [
          for (final r in rows)
            [
              '${r['date']}',
              '${r['en']}',
              '${r['party']}',
              '${r['site'] ?? ''}',
              _isDig(r) ? '' : _q(r['hours']),
              _isDig(r) ? _q(r['hours']) : '',
              _m(r['hour_rate'], r['cur']),
              '${r['cur']}',
              _m(r['total'], r['cur']),
              _m(r['paid'], r['cur']),
            ],
        ],
        numeric: {4, 5, 6, 8, 9},
        refs: [for (final r in rows) 'rental:${r['id']}'],
        subtotals: [
          for (final cur in {for (final r in rows) '${r['cur']}'})
            _line(10, {
              0: 'المجموع',
              7: cur,
              for (final (at, key) in [(8, 'total'), (9, 'paid')])
                at: _m(
                  rows
                      .where((r) => r['cur'] == cur)
                      .fold<int>(0, (a, r) => a + (r[key] as int)),
                  cur,
                ),
            }),
        ],
        totals: [
          'المجموع',
          '',
          '',
          '',
          _q(
            rows
                .where((r) => !_isDig(r))
                .fold<int>(0, (a, r) => a + (r['hours'] as int)),
          ),
          _q(
            rows.where(_isDig).fold<int>(0, (a, r) => a + (r['hours'] as int)),
          ),
          '',
          '',
          '',
          '',
        ],
      );
    },
    needs: 'equipment:view',
    filters: {'range', 'cur', 'q'},
  ),
  RDef(
    'equip_expenses',
    'مصاريف كل آلية',
    'تشغيلية',
    (sv, p) async {
      final rows = await sv.db.q(
        "SELECT e.name,x.kind,x.currency_code cur,SUM(sgn.sg*x.amount) amt,SUM(sgn.sg*x.liters) lit FROM equipment_expenses x JOIN equipment e ON e.id=x.equipment_id ${_signed('x', 'equip_exp', 'date')} WHERE has(e.name,?)${_cur(p, 'x.currency_code')} GROUP BY e.id,x.kind,x.currency_code ORDER BY e.name",
        [..._signedArgs(p), _like(p)],
      );
      return RData(
        ['الآلية', 'النوع', 'العملة', 'المبلغ', 'الليترات'],
        [
          for (final r in rows)
            [
              '${r['name']}',
              const {
                    'fuel': 'مازوت',
                    'oil': 'زيوت',
                    'maintenance': 'صيانة',
                    'parts': 'قطع غيار',
                    'other': 'أخرى',
                  }['${r['kind']}'] ??
                  '${r['kind']}',
              '${r['cur']}',
              _m(r['amt'], r['cur']),
              _q(r['lit']),
            ],
        ],
        numeric: {3, 4},
        subtotals: [
          for (final cur in {for (final r in rows) '${r['cur']}'})
            _line(5, {
              0: 'المجموع',
              2: cur,
              3: _m(
                rows
                    .where((r) => r['cur'] == cur)
                    .fold<int>(0, (a, r) => a + (r['amt'] as int)),
                cur,
              ),
            }),
        ],
      );
    },
    needs: 'equipment:view',
    filters: {'range', 'cur', 'q'},
  ),
  RDef(
    'audit_center',
    'مركز التدقيق والمطابقة المحاسبية',
    'تدقيق',
    _auditCenter,
    needs: 'reports.financial',
    filters: {'range', 'q'},
  ),
  RDef(
    'equip_profit',
    'ربحية الآليات',
    'تشغيلية',
    (sv, p) async {
      final rows = await sv.db.q(
        // the freight and the driver's pay of a purchase belong to the truck
        // that brought it, whether or not the line says so
        "SELECT e.name,COALESCE(SUM(CASE WHEN a.code IN ('4300','4900','5390') THEN l.credit_base-l.debit_base END),0) rev,COALESCE(SUM(CASE WHEN a.code NOT IN ('4300','4900','5390') THEN l.debit_base-l.credit_base END),0) exp "
        "FROM journal_lines l JOIN accounts a ON a.id=l.account_id JOIN journal_entries j ON j.id=l.entry_id LEFT JOIN invoices i ON j.source_type='invoice' AND i.id=j.source_id "
        "JOIN equipment e ON e.id=COALESCE(l.equipment_id, i.freight_equipment_id) "
        "WHERE (substr(a.code,1,4) IN ('4300','5300','5350') OR a.code IN ('4900','5390') OR (a.code='5200' AND i.doc_type='purchase') OR (a.type='expense' AND l.equipment_id IS NOT NULL)) AND j.date BETWEEN ? AND ? AND has(e.name,?) GROUP BY e.id ORDER BY e.name",
        [p.from, p.to, _like(p)],
      );
      return RData(
        ['الآلية', 'الإيرادات', 'المصاريف', 'الربح'],
        [
          for (final r in rows)
            [
              '${r['name']}',
              _m(r['rev']),
              _m(r['exp']),
              _m((r['rev'] as int) - (r['exp'] as int)),
            ],
        ],
        numeric: {1, 2, 3},
        totals: rows.isEmpty
            ? null
            : () {
                final rev = rows.fold<int>(0, (a, r) => a + (r['rev'] as int));
                final exp = rows.fold<int>(0, (a, r) => a + (r['exp'] as int));
                return ['المجموع', _m(rev), _m(exp), _m(rev - exp)];
              }(),
        note: 'بالعملة المحاسبية',
      );
    },
    needs: 'profit.view',
    filters: {'range', 'q'},
  ),
];

/// Every check, then what it found; the search box narrows by status or type.
Future<RData> _auditCenter(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final rows = <List<String>>[];
  final refs = <String?>[];
  final checks = await sv.audit.run(p.from, p.to);
  // the findings that matter first
  const order = [
    AuditStatus.critical,
    AuditStatus.error,
    AuditStatus.warning,
    AuditStatus.pass,
    AuditStatus.notApplicable,
  ];
  checks.sort(
    (a, b) => order.indexOf(a.status).compareTo(order.indexOf(b.status)),
  );
  final want = p.q.trim();
  String money(int? v, String cur) =>
      v == null ? '' : fmtMoney(v, cur.isEmpty ? base : cur);
  for (final c in checks) {
    if (want.isNotEmpty &&
        !'${c.status.label} ${c.kind} ${c.title}'.contains(want)) {
      continue;
    }
    final head = [c.status.label, c.kind, c.title, '${c.items.length}'];
    if (c.items.isEmpty) {
      rows.add([...head, '', '', '', '', '', '', '']);
      refs.add(null);
    }
    for (final i in c.items) {
      rows.add([
        ...head,
        i.what,
        i.date,
        money(i.expected, i.currency),
        money(i.actual, i.currency),
        money(i.difference, i.currency),
        c.explanation,
        c.action,
      ]);
      refs.add(i.ref);
    }
  }
  int count(AuditStatus s) => checks.where((c) => c.status == s).length;
  final now = DateTime.now().toIso8601String();
  return RData(
    [
      'الحالة',
      'النوع',
      'الفحص',
      'العدد',
      'المستند / الحساب / المادة',
      'التاريخ',
      'المتوقع',
      'الفعلي',
      'الفرق',
      'الشرح',
      'الإجراء المقترح',
    ],
    rows,
    refs: refs,
    note:
        'آخر فحص: ${now.substring(0, 10)} ${now.substring(11, 16)} — حرج ${count(AuditStatus.critical)}، خطأ ${count(AuditStatus.error)}، تنبيه ${count(AuditStatus.warning)}، سليم ${count(AuditStatus.pass)}. الفحص لا يغيّر أي بيانات.',
  );
}

/// Trips each driver brought on purchase invoices, what they earned in the
/// period and what is still owed to them today.
Future<RData> _driverTrips(Services sv, RParams p) async {
  final rows = await sv.db.q(
    "SELECT i.id,i.date,i.fiscal_year||'-'||i.number number,c.name sup,e.name en,d.id did,d.name dn,i.driver_trips n,i.driver_rate r,COALESCE(i.driver_currency,i.currency_code) cur,i.driver_area area FROM invoices i JOIN employees d ON d.id=i.driver_id LEFT JOIN contacts c ON c.id=i.contact_id LEFT JOIN equipment e ON e.id=i.freight_equipment_id WHERE i.status='posted' AND i.date BETWEEN ? AND ? AND has(d.name,?) ORDER BY d.name,d.id,i.date,i.id",
    [p.from, p.to, _like(p)],
  );
  final out = <List<String>>[];
  final refs = <String?>[];
  var k = 0;
  while (k < rows.length) {
    final driver = rows[k]['did'] as int;
    final name = '${rows[k]['dn']}';
    var trips = 0;
    final pay = <String, int>{};
    for (; k < rows.length && rows[k]['did'] == driver; k++) {
      final r = rows[k];
      final cur = r['cur'] as String;
      final due = (r['n'] as int) * (r['r'] as int);
      trips += r['n'] as int;
      pay[cur] = (pay[cur] ?? 0) + due;
      out.add([
        name,
        '${r['date']}',
        '${r['number']}',
        '${r['sup'] ?? ''}',
        '${r['en'] ?? ''}',
        '${r['area'] ?? ''}',
        '${r['n']}',
        _m(r['r'], cur),
        _m(due, cur),
        '',
      ]);
      refs.add('invoice:${r['id']}');
    }
    final owed = {
      for (final b in await sv.db.q(
        "SELECT l.currency_code cur,SUM(l.credit_orig-l.debit_orig) v FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='2200' AND l.employee_id=? GROUP BY l.currency_code",
        [driver],
      ))
        b['cur'] as String: b['v'] as int,
    };
    for (final cur in {...pay.keys, ...owed.keys}) {
      out.add([
        'مجموع $name',
        '',
        '',
        '',
        '',
        '',
        cur == pay.keys.first ? '$trips' : '',
        '',
        _m(pay[cur] ?? 0, cur),
        _m(owed[cur] ?? 0, cur),
      ]);
      refs.add(null);
    }
  }
  return RData(
    [
      'السائق',
      'التاريخ',
      'الفاتورة',
      'المورد',
      'الآلية',
      'المنطقة',
      'النقلات',
      'أجرة النقلة',
      'المستحق',
      'الباقي له الآن',
    ],
    out,
    numeric: {6, 7, 8, 9},
    refs: refs,
    note: 'الباقي له الآن: رصيد أجوره غير المسددة. يُسدد بسند «تسديد أجور».',
  );
}

Future<RData> _trips(Services sv, RParams p, String kind) async {
  final rows = await sv.db.q(
    "SELECT t.id,t.date,e.name en,t.quarry,pr.name pn,u.name unit,t.trips_count n,t.qty_actual q,t.trip_cost c,t.currency_code cur,t.driver FROM equipment_trips t JOIN equipment e ON e.id=t.equipment_id LEFT JOIN products pr ON pr.id=t.product_id LEFT JOIN units u ON u.id=pr.base_unit_id WHERE t.stock_state<>'cancelled' AND t.kind=? AND t.date BETWEEN ? AND ? AND (has(COALESCE(pr.name,''),?) OR has(COALESCE(t.quarry,''),?) OR has(COALESCE(t.driver,''),?) OR has(e.name,?))${_cur(p, 't.currency_code')} ORDER BY t.date,t.id",
    [kind, p.from, p.to, _like(p), _like(p), _like(p), _like(p)],
  );
  return RData(
    [
      'التاريخ',
      'الآلية',
      'المقلع',
      'المادة',
      'النقلات',
      'الكمية',
      'الوحدة',
      'تكلفة النقلة',
      'العملة',
      'السائق',
    ],
    [
      for (final r in rows)
        [
          '${r['date']}',
          '${r['en']}',
          '${r['quarry'] ?? ''}',
          '${r['pn'] ?? ''}',
          '${r['n']}',
          _q(r['q']),
          '${r['unit'] ?? ''}',
          _m(r['c'], r['cur']),
          '${r['cur']}',
          '${r['driver'] ?? ''}',
        ],
    ],
    numeric: {4, 5, 7},
    refs: [for (final r in rows) 'trip:${r['id']}'],
    totals: [
      'المجموع',
      '',
      '',
      '',
      '${rows.fold<int>(0, (a, r) => a + (r['n'] as int))}',
      {for (final r in rows) '${r['unit']}'}.length == 1
          ? _q(rows.fold<int>(0, (a, r) => a + (r['q'] as int)))
          : '',
      '',
      '',
      '',
      '',
    ],
  );
}
