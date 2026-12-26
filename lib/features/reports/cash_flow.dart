// The statement of cash flows (IAS 7): what came into the boxes and left them,
// by activity, and how the profit of the period became that cash. Everything
// is read from the journal in the base currency.
import '../../core/accounting/internal_freight.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import 'report_defs.dart';

/// The direct method's lines, in the order printed, by activity.
const _operating = {
  'customers': 'المقبوضات من الزبائن',
  'revenue': 'مقبوضات من إيرادات أخرى',
  'suppliers': 'المدفوعات للموردين والناقلين',
  'workers': 'أجور وسلف وعهد العمال',
  'expenses': 'مصاريف تشغيلية مدفوعة',
  'other': 'تسويات وحركات أخرى',
};
const _investing = {'assets': 'شراء وبيع الأصول الثابتة والآليات'};
const _financing = {
  'capital': 'رأس المال المقبوض',
  'partners': 'مسحوبات ودفعات الشركاء',
  'previous': 'مصاريف إدارة سابقة',
  'loans': 'قروض والتزامات أخرى',
};

bool _fixed(String code) => code.startsWith('1500') || code == '1590';

/// Which line an entry that moved cash belongs to, by what it was for.
String _kind(Set<String> codes, String document, String voucher) {
  bool any(bool Function(String) test) => codes.any(test);
  if (codes.contains('3900')) return 'opening';
  if (any(_fixed)) return 'assets';
  if (voucher == 'transfer' || voucher == 'exchange') return 'fx';
  if (any((c) => c.startsWith('31'))) return 'capital';
  if (codes.contains('3500')) return 'previous';
  if (any((c) => c.startsWith('3'))) return 'partners';
  if (any((c) => c.startsWith('25'))) return 'loans';
  if (document.startsWith('sale')) return 'customers';
  if (document.startsWith('purchase')) return 'suppliers';
  if (any(const {'2200', '1300', '1310', '5200'}.contains)) return 'workers';
  if (any(const {'2100', '2150', '1100'}.contains)) return 'suppliers';
  if (codes.contains('1200')) return 'customers';
  if (any((c) => c.startsWith('5') && c != '5500')) return 'expenses';
  if (any((c) => c.startsWith('4'))) return 'revenue';
  return 'other';
}

/// The figures of one period.
class CashFlow {
  /// Cash by direct-method line, including 'fx' and 'opening'.
  final lines = <String, int>{};

  /// The bridge from the profit to the operating cash.
  final bridge = <String, int>{};
  int start = 0, end = 0;

  int of(Iterable<String> keys) =>
      keys.fold(0, (a, k) => a + (lines[k] ?? 0));
  int get operating => of(_operating.keys);
  int get investing => of(_investing.keys);
  int get financing => of(_financing.keys);
  int get bridged => bridge.values.fold(0, (a, b) => a + b);
}

Future<CashFlow> cashFlow(Services sv, String from, String to) async {
  final out = CashFlow();
  Future<int> box(String where, String date) => sv.db.scalarInt(
    "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code='1010' AND e.date$where?",
    [date],
  );
  out.start = await box('<', from);
  out.end = await box('<=', to);
  final rows = await sv.db.q(
    "SELECT e.id,a.code,a.type,l.debit_base d,l.credit_base c,COALESCE(i.doc_type,'') doc,COALESCE(v.voucher_type,'') vt "
    'FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id '
    "LEFT JOIN invoices i ON e.source_type='invoice' AND i.id=e.source_id "
    "LEFT JOIN vouchers v ON e.source_type='voucher' AND v.id=e.source_id "
    'WHERE e.date BETWEEN ? AND ? ORDER BY e.id',
    [from, to],
  );
  final entries = <Object, List<Map<String, Object?>>>{};
  for (final r in rows) {
    (entries[r['id']!] ??= []).add(r);
  }
  var profit = 0, depreciation = 0, invAll = 0, finAll = 0;
  final working = {
    'customers': 0,
    'stock': 0,
    'workers': 0,
    'suppliers': 0,
    'other': 0,
  };
  for (final lines in entries.values) {
    var cash = 0;
    final others = <Map<String, Object?>>[];
    for (final l in lines) {
      if (l['code'] == '1010') {
        cash += (l['d'] as int) - (l['c'] as int);
      } else {
        others.add(l);
      }
    }
    final codes = {for (final l in others) '${l['code']}'};
    final opening = codes.contains('3900');
    if (cash != 0) {
      final kind = codes.isEmpty
          ? 'fx'
          : _kind(codes, '${lines.first['doc']}', '${lines.first['vt']}');
      out.lines[kind] = (out.lines[kind] ?? 0) + cash;
    }
    // balances brought in are neither a flow nor a change of the period
    if (opening) continue;
    for (final l in others) {
      final code = '${l['code']}';
      final v = (l['c'] as int) - (l['d'] as int);
      if (l['type'] == 'revenue' || l['type'] == 'expense') {
        profit += v;
      } else if (code == '1590') {
        depreciation += v;
        invAll += v;
      } else if (_fixed(code)) {
        invAll += v;
      } else if (l['type'] == 'equity' || code.startsWith('25')) {
        finAll += v;
      } else {
        final k = switch (code) {
          '1200' => 'customers',
          '1100' => 'stock',
          '1300' || '1310' || '2200' => 'workers',
          '2100' || '2150' => 'suppliers',
          _ => 'other',
        };
        working[k] = working[k]! + v;
      }
    }
  }
  // the income statement holds back freight not yet earned: start from its
  // profit and give the figure back
  final held = await deferredFreight(sv.db, from, to);
  out.bridge.addAll({
    'صافي ربح (خسارة) الفترة': profit - held,
    'يُضاف: أجرة نقل داخلي غير محققة بعد': held,
    'يُضاف: الإهلاك': depreciation,
    'التغير في ذمم الزبائن': working['customers']!,
    'التغير في المخزون': working['stock']!,
    'التغير في حسابات العمال': working['workers']!,
    'التغير في ذمم الموردين': working['suppliers']!,
    'التغير في أصول والتزامات أخرى': working['other']!,
    'عمليات غير نقدية على الاستثمار والتمويل':
        (invAll - depreciation - out.investing) + (finAll - out.financing),
    'يُطرح: فروق صرف النقد (معروضة منفصلة)': -(out.lines['fx'] ?? 0),
  });
  return out;
}

/// The period of the same length that ends the day before [from].
(String, String) _before(String from, String to) {
  final a = DateTime.tryParse('${from}T00:00:00Z'),
      b = DateTime.tryParse('${to}T00:00:00Z');
  if (a == null || b == null || b.isBefore(a)) return (from, from);
  String day(DateTime d) => d.toIso8601String().substring(0, 10);
  final end = a.subtract(const Duration(days: 1));
  return (day(end.subtract(b.difference(a))), day(end));
}

Future<RData> cashFlowStatement(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final now = await cashFlow(sv, p.from, p.to);
  final (pf, pt) = _before(p.from, p.to);
  final old = await cashFlow(sv, pf, pt);
  final rows = <List<String>>[];
  final strong = <int>{};
  String m(int v) => fmtMoney(v, base);
  void put(String text, [int? a, int? b, bool set = false]) {
    if (set) strong.add(rows.length);
    rows.add([text, a == null ? '' : m(a), b == null ? '' : m(b)]);
  }

  void section(
    String title,
    Map<String, String> kinds,
    String total,
    int a,
    int b,
  ) {
    put(title, null, null, true);
    for (final k in kinds.entries) {
      final x = now.lines[k.key] ?? 0, y = old.lines[k.key] ?? 0;
      if (x != 0 || y != 0) put('    ${k.value}', x, y);
    }
    put(total, a, b, true);
  }

  section(
    'أولاً: التدفقات النقدية من الأنشطة التشغيلية',
    _operating,
    'صافي النقد من الأنشطة التشغيلية',
    now.operating,
    old.operating,
  );
  section(
    'ثانياً: التدفقات النقدية من الأنشطة الاستثمارية',
    _investing,
    'صافي النقد من الأنشطة الاستثمارية',
    now.investing,
    old.investing,
  );
  section(
    'ثالثاً: التدفقات النقدية من الأنشطة التمويلية',
    _financing,
    'صافي النقد من الأنشطة التمويلية',
    now.financing,
    old.financing,
  );
  int change(CashFlow f) => f.operating + f.investing + f.financing;
  put('صافي الزيادة (النقص) في النقد', change(now), change(old), true);
  put('النقد في أول الفترة', now.start, old.start);
  put('أرصدة صناديق افتتاحية أُدخلت خلال الفترة', now.of(['opening']),
      old.of(['opening']));
  put('أثر فروق الصرف على النقد', now.of(['fx']), old.of(['fx']));
  put('النقد في آخر الفترة', now.end, old.end, true);

  put('تسوية الربح مع النقد التشغيلي (الطريقة غير المباشرة)', null, null, true);
  for (final k in now.bridge.keys) {
    final x = now.bridge[k]!, y = old.bridge[k] ?? 0;
    if (x != 0 || y != 0 || k.startsWith('صافي')) put('    $k', x, y);
  }
  put('صافي النقد من الأنشطة التشغيلية', now.bridged, old.bridged, true);
  return RData(
    ['البيان', '${p.from} → ${p.to}', '$pf → $pt'],
    rows,
    numeric: {1, 2},
    strong: strong,
    note: 'بالعملة المحاسبية $base • النقد: أرصدة الصناديق',
  );
}
