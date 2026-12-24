// The week's work on one sheet, to send to the partners every Thursday.
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import 'report_defs.dart';
import 'statements.dart';

/// Friday to Thursday. Until Thursday it is the week under way; on Friday it
/// is still the one that just ended.
({String from, String to}) workWeek(DateTime now) {
  final day = DateTime(now.year, now.month, now.day, 12);
  final ahead = day.weekday == DateTime.friday
      ? -1
      : (DateTime.thursday - day.weekday) % 7;
  String s(DateTime d) => d.toIso8601String().substring(0, 10);
  final end = day.add(Duration(days: ahead));
  return (from: s(end.subtract(const Duration(days: 6))), to: s(end));
}

const _headers = [
  'التاريخ',
  'المستند',
  'البيان',
  'المبلغ',
  'المدفوع',
  'المتبقي',
  'العملة',
];

/// One block of the sheet: its lines, then a total for each currency.
class _Block {
  _Block(this.title);
  final String title;
  final rows = <List<String>>[];
  final sums = <String, List<int>>{};

  void add(
    String date,
    String doc,
    String what,
    String cur, {
    int amount = 0,
    int paid = 0,
    int rest = 0,
  }) {
    String m(int v) => v == 0 ? '' : fmtMoney(v, cur);
    rows.add([date, doc, what, m(amount), m(paid), m(rest), cur]);
    final t = sums.putIfAbsent(cur, () => [0, 0, 0]);
    t[0] += amount;
    t[1] += paid;
    t[2] += rest;
  }

  void into(List<List<String>> out, Set<int> strong) {
    strong.add(out.length);
    out.add(['', '', title, '', '', '', '']);
    if (rows.isEmpty) {
      out.add(['', '', 'لا شيء هذا الأسبوع', '', '', '', '']);
      return;
    }
    out.addAll(rows);
    for (final e in sums.entries) {
      strong.add(out.length);
      out.add([
        '',
        '',
        'مجموع $title',
        for (final v in e.value) v == 0 ? '' : fmtMoney(v, e.key),
        e.key,
      ]);
    }
  }
}

Future<RData> weeklyReport(Services sv, RParams p) async {
  final db = sv.db;
  final range = [p.from, p.to];
  final blocks = <_Block>[];

  for (final (type, title, mark) in const [
    ('sale', 'المبيعات', 'ب'),
    ('purchase', 'المشتريات', 'ش'),
  ]) {
    final b = _Block(title);
    final docs = await db.q(
      'SELECT v.*, c.name party FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id '
      "WHERE v.doc_type IN ('$type','${type}_return') AND v.status='posted' AND v.date BETWEEN ? AND ? ORDER BY v.date, v.id",
      range,
    );
    for (final d in docs) {
      final back = (d['doc_type'] as String).endsWith('_return');
      final sg = back ? -1 : 1;
      final items = await db.q(
        'SELECT i.qty, p.name, u.name unit FROM invoice_items i JOIN products p ON p.id=i.product_id JOIN units u ON u.id=i.unit_id WHERE i.invoice_id=? ORDER BY i.id',
        [d['id']],
      );
      final goods = items
          .map((i) => '${i['name']} ${Fx.qty(i['qty'] as int)} ${i['unit']}')
          .join('، ');
      b.add(
        d['date'] as String,
        '$mark-${d['fiscal_year']}-${d['number']}',
        '${back ? 'مرتجع: ' : ''}${d['party'] ?? 'نقدي'} — $goods',
        d['currency_code'] as String,
        amount: sg * (d['total'] as int),
        paid: sg * (d['paid'] as int),
        rest: sg * (d['remaining'] as int),
      );
    }
    blocks.add(b);
  }

  final rentals = _Block('التأجير');
  for (final r in await db.q(
    'SELECT r.*, e.name machine, c.name party FROM equipment_rentals r JOIN equipment e ON e.id=r.equipment_id LEFT JOIN contacts c ON c.id=r.contact_id '
    "WHERE r.status='posted' AND r.date BETWEEN ? AND ? ORDER BY r.date, r.id",
    range,
  )) {
    rentals.add(
      r['date'] as String,
      'ت-${r['fiscal_year']}-${r['number']}',
      '${r['party'] ?? 'نقدي'} — ${r['machine']}${r['site'] == null || '${r['site']}'.isEmpty ? '' : ' (${r['site']})'} ${Fx.qty(r['hours'] as int)} ساعة',
      r['currency_code'] as String,
      amount: r['total'] as int,
      paid: r['paid'] as int,
      rest: r['remaining'] as int,
    );
  }
  blocks.add(rentals);

  // what the workers earned in the week, and what was handed to them
  final wages = _Block('أجور العمال');
  for (final r in await db.q(
    'SELECT v.*, e.name FROM payroll_entries v JOIN employees e ON e.id=v.employee_id '
    "WHERE v.status='posted' AND v.end_date BETWEEN ? AND ? ORDER BY e.name, v.end_date",
    range,
  )) {
    wages.add(
      r['end_date'] as String,
      'أ-${r['fiscal_year']}-${r['number']}',
      '${r['name']} — أجرة ${r['start_date']} إلى ${r['end_date']}',
      r['currency_code'] as String,
      amount: r['earned'] as int,
    );
  }
  for (final r in await db.q(
    'SELECT v.*, e.name FROM invoices v JOIN employees e ON e.id=v.driver_id '
    "WHERE v.status='posted' AND v.driver_trips*v.driver_rate>0 AND v.date BETWEEN ? AND ? ORDER BY v.date, v.id",
    range,
  )) {
    wages.add(
      r['date'] as String,
      'ش-${r['fiscal_year']}-${r['number']}',
      '${r['name']} — ${r['driver_trips']} نقلة${r['driver_area'] == null ? '' : ' إلى ${r['driver_area']}'}',
      (r['driver_currency'] ?? r['currency_code']) as String,
      amount: (r['driver_trips'] as int) * (r['driver_rate'] as int),
    );
  }
  for (final r in await db.q(
    'SELECT v.*, e.name FROM vouchers v LEFT JOIN employees e ON e.id=v.employee_id '
    "WHERE v.status='posted' AND v.voucher_type IN ('wage','advance') AND v.date BETWEEN ? AND ? ORDER BY v.date, v.id",
    range,
  )) {
    wages.add(
      r['date'] as String,
      'س-${r['fiscal_year']}-${r['number']}',
      '${r['name'] ?? ''} — ${r['voucher_type'] == 'advance' ? 'سلفة' : 'دفع أجرة'}',
      r['currency_code'] as String,
      paid: r['amount'] as int,
    );
  }
  blocks.add(wages);

  final spent = _Block('المصاريف');
  for (final r in await db.q(
    'SELECT v.*, t.name kind FROM vouchers v LEFT JOIN expense_types t ON t.id=v.expense_type_id '
    "WHERE v.status='posted' AND v.voucher_type='expense' AND v.date BETWEEN ? AND ? ORDER BY v.date, v.id",
    range,
  )) {
    spent.add(
      r['date'] as String,
      'س-${r['fiscal_year']}-${r['number']}',
      [
        r['kind'],
        r['description'],
      ].where((x) => '${x ?? ''}'.isNotEmpty).join(' — '),
      r['currency_code'] as String,
      amount: r['amount'] as int,
    );
  }
  const kinds = {
    'fuel': 'محروقات',
    'oil': 'زيوت',
    'maintenance': 'صيانة',
    'parts': 'قطع',
    'other': 'أخرى',
  };
  for (final r in await db.q(
    'SELECT x.*, e.name machine FROM equipment_expenses x JOIN equipment e ON e.id=x.equipment_id '
    "WHERE x.status='posted' AND x.date BETWEEN ? AND ? ORDER BY x.date, x.id",
    range,
  )) {
    spent.add(
      r['date'] as String,
      'م-${r['fiscal_year']}-${r['number']}',
      [
        '${kinds[r['kind']] ?? r['kind']} — ${r['machine']}',
        for (final k in ['parts_note', 'workshop'])
          if ('${r[k] ?? ''}'.isNotEmpty) '${r[k]}',
      ].join(' — '),
      r['currency_code'] as String,
      amount: r['amount'] as int,
    );
  }
  blocks.add(spent);

  final rows = <List<String>>[];
  final strong = <int>{};
  for (final b in blocks) {
    b.into(rows, strong);
  }

  strong.add(rows.length);
  rows.add(['', '', 'أرصدة الصناديق في ${p.to}', '', '', '', '']);
  for (final r in await db.q(
    'SELECT c.name, c.currency_code cur, COALESCE(SUM(CASE WHEN e.date<=? THEN l.debit_orig-l.credit_orig END),0) v '
    'FROM cashboxes c LEFT JOIN journal_lines l ON l.cashbox_id=c.id LEFT JOIN journal_entries e ON e.id=l.entry_id '
    'WHERE c.active=1 GROUP BY c.id ORDER BY c.id',
    [p.to],
  )) {
    rows.add([
      '',
      '',
      '${r['name']}',
      fmtMoney(r['v'] as int, r['cur'] as String),
      '',
      '',
      '${r['cur']}',
    ]);
  }

  final base = await sv.accounting.baseCurrency();
  final income = await incomeStatement(sv, p);
  strong.add(rows.length);
  rows.add(['', '', 'أرباح الأسبوع', '', '', '', '']);
  for (var i = 0; i < income.rows.length; i++) {
    final r = income.rows[i];
    if (income.strong.contains(i)) strong.add(rows.length);
    rows.add(['', '', r[0], r[2].isEmpty ? r[1] : r[2], '', '', base]);
  }

  return RData(
    _headers,
    rows,
    numeric: const {3, 4, 5},
    strong: strong,
    note: 'من ${p.from} إلى ${p.to}',
  );
}

/// The sheet ready to print or to send as PDF or Excel.
Future<TableDoc> weeklyDoc(
  Services sv,
  String from,
  String to, {
  String center = '',
}) async {
  final r = await weeklyReport(sv, RParams(from: from, to: to));
  return TableDoc(
    title: 'تقرير الأعمال الأسبوعي',
    subtitle: [
      center,
      'من $from إلى $to',
    ].where((x) => x.isNotEmpty).join(' • '),
    headers: r.headers,
    rows: r.rows,
    numeric: r.numeric,
    strong: r.strong,
    landscape: true,
    module: 'reports',
    needs: const {'reports.financial'},
  );
}
