// The statement of cash flows (IAS 7): what came into the boxes and left them,
// by activity, and how the profit of the period became that cash. Everything
// is read from the journal in the base currency.
import '../../core/accounting/chart_service.dart';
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

/// Accounts added by hand that nobody has classified: shown apart, not guessed.
const _unknown = {'unclassified': 'حركات على حسابات غير مصنفة (صنّفها من دليل الحسابات)'};

bool _fixed(String code) => code.startsWith('1500') || code == '1590';

/// The class the user gave an account, or that it must be asked for.
String? _chosen(
  Map<String, Object?> line,
  Map<String, String> classes,
  Set<String> custom,
) {
  final code = '${line['code']}';
  return classes[code] ?? (custom.contains(code) ? 'unclassified' : null);
}

/// The line one account's money belongs to when it is not ordinary business:
/// null leaves it to what the whole entry was for.
String? _apart(
  Map<String, Object?> line,
  Map<String, String> classes,
  Set<String> custom,
) {
  final code = '${line['code']}';
  switch (_chosen(line, classes, custom)) {
    case 'unclassified':
      return 'unclassified';
    case 'investing':
      return 'assets';
    case 'financing':
      return 'loans';
    case 'operating':
      return null;
  }
  if (code == '3900') return 'opening';
  if (_fixed(code)) return 'assets';
  if (code.startsWith('31')) return 'capital';
  if (code == '3500') return 'previous';
  if (code.startsWith('3')) return 'partners';
  return null;
}

/// What the operating part of an entry was for.
String _kind(Set<String> codes, String document, String voucher) {
  bool any(bool Function(String) test) => codes.any(test);
  if (voucher == 'transfer' || voucher == 'exchange') return 'fx';
  if (document.startsWith('sale')) return 'customers';
  if (document.startsWith('purchase')) return 'suppliers';
  if (any(const {'2200', '1300', '1310', '5200'}.contains)) return 'workers';
  if (any(const {'2100', '2150', '1100'}.contains)) return 'suppliers';
  if (codes.contains('1200')) return 'customers';
  if (any((c) => c.startsWith('5') && c != '5500')) return 'expenses';
  if (any((c) => c.startsWith('4'))) return 'revenue';
  return 'other';
}

/// One entry's [cash] over the lines of the statement. When every part of the
/// entry moves the same way it is split exactly; when parts offset each other
/// (a sale with its cost) only what is not ordinary business is taken apart.
Map<String, int> _split(
  int cash,
  List<Map<String, Object?>> others,
  Map<String, String> classes,
  Set<String> custom,
) {
  final out = <String, int>{};
  final rest = <Map<String, Object?>>[];
  for (final l in others) {
    final apart = _apart(l, classes, custom);
    if (apart == null) {
      rest.add(l);
    } else {
      out[apart] = (out[apart] ?? 0) + (l['c'] as int) - (l['d'] as int);
    }
  }
  var left = cash - out.values.fold<int>(0, (a, b) => a + b);
  if (left == 0) return out;
  final doc = '${others.firstOrNull?['doc'] ?? ''}',
      vt = '${others.firstOrNull?['vt'] ?? ''}';
  if (doc.isEmpty && rest.length > 1) {
    final parts = <String, int>{};
    for (final l in rest) {
      final k = _kind({'${l['code']}'}, doc, vt);
      parts[k] = (parts[k] ?? 0) + (l['c'] as int) - (l['d'] as int);
    }
    if (parts.values.every((v) => v.sign == left.sign || v == 0)) {
      for (final e in parts.entries) {
        out[e.key] = (out[e.key] ?? 0) + e.value;
      }
      return out;
    }
  }
  final k = rest.isEmpty
      ? (others.isEmpty || vt == 'exchange' || vt == 'transfer' ? 'fx' : 'other')
      : _kind({for (final l in rest) '${l['code']}'}, doc, vt);
  out[k] = (out[k] ?? 0) + left;
  return out;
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
  int get unclassified => of(_unknown.keys);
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
  final classes = await cashClasses(sv.db);
  final groups = await accountGroups(sv.db);
  // assets and debts added by hand: nothing says what their money was for
  final custom = {
    for (final a in await sv.db.q(
      "SELECT code FROM accounts WHERE is_system=0 AND type IN ('asset','liability')",
    ))
      if (!groups.contains(a['code'])) '${a['code']}',
  };
  var profit = 0, depreciation = 0, invAll = 0, finAll = 0, unAll = 0;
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
    final opening = others.any((l) => l['code'] == '3900');
    if (cash != 0) {
      // a transfer or exchange moves no money in or out: what is left of it
      // is the difference of the rates
      final vt = '${lines.first['vt']}';
      final parts = vt == 'transfer' || vt == 'exchange'
          ? {'fx': cash}
          : _split(cash, others, classes, custom);
      for (final e in parts.entries) {
        out.lines[e.key] = (out.lines[e.key] ?? 0) + e.value;
      }
    }
    // balances brought in are neither a flow nor a change of the period
    if (opening) continue;
    for (final l in others) {
      final code = '${l['code']}';
      final v = (l['c'] as int) - (l['d'] as int);
      final chosen = _chosen(l, classes, custom);
      if (l['type'] == 'revenue' || l['type'] == 'expense') {
        profit += v;
      } else if (chosen == 'unclassified') {
        unAll += v;
      } else if (code == '1590') {
        depreciation += v;
        invAll += v;
      } else if (chosen == 'investing' || (chosen == null && _fixed(code))) {
        invAll += v;
      } else if (chosen == 'financing' ||
          (chosen == null && l['type'] == 'equity')) {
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
        (invAll - depreciation - out.investing) +
        (finAll - out.financing) +
        (unAll - out.unclassified),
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
  if (now.unclassified != 0 || old.unclassified != 0) {
    section(
      'حركات تحتاج تصنيفاً',
      _unknown,
      'صافي غير المصنف',
      now.unclassified,
      old.unclassified,
    );
  }
  int change(CashFlow f) =>
      f.operating + f.investing + f.financing + f.unclassified;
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
