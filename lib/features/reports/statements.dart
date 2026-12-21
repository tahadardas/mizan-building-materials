// Year-end statements built from the journal: income statement, balance sheet
// and the annual tax return.
import '../../core/fixed.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';
import 'report_defs.dart';
import 'tax.dart';

export 'tax.dart';

/// Lines of a statement laid out in a partial column and a total column.
class _Sheet {
  _Sheet(this.money);
  final String Function(int v) money;
  final rows = <List<String>>[];
  final strong = <int>{};

  void title(String text) => _put([text, '', ''], true);
  void part(String text, int v) => _put([text, money(v), ''], false);
  void total(String text, int v) => _put([text, '', money(v)], true);
  void _put(List<String> row, bool set) {
    if (set) strong.add(rows.length);
    rows.add(row);
  }
}

/// Revenue and expense accounts with their movement in the period, each as a
/// positive amount on its natural side.
Future<List<DRow>> _results(Services sv, String from, String to) => sv.db.q(
  "SELECT a.code,a.name,a.type,SUM(CASE WHEN a.type='revenue' THEN l.credit_base-l.debit_base ELSE l.debit_base-l.credit_base END) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.type IN ('revenue','expense') AND e.date BETWEEN ? AND ? GROUP BY a.id HAVING v<>0 ORDER BY a.code",
  [from, to],
);

int _sum(Iterable<DRow> rows) =>
    rows.fold<int>(0, (a, r) => a + (r['v'] as int));

Future<RData> incomeStatement(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final rows = await _results(sv, p.from, p.to);
  final sales = rows.where((r) => r['code'] == '4100');
  final cost = rows.where((r) => r['code'] == '5100');
  final other = rows.where(
    (r) => r['type'] == 'revenue' && r['code'] != '4100',
  );
  final spent = rows.where(
    (r) => r['type'] == 'expense' && r['code'] != '5100',
  );
  final gross = _sum(sales) - _sum(cost);
  final net = gross + _sum(other) - _sum(spent);
  final sheet = _Sheet((v) => fmtMoney(v, base));
  if (rows.isNotEmpty) {
    sheet.part('صافي المبيعات', _sum(sales));
    sheet.part('يُطرح: تكلفة البضاعة المباعة', _sum(cost));
    sheet.total('مجمل الربح', gross);
    if (other.isNotEmpty) {
      sheet.title('إيرادات أخرى');
      for (final r in other) {
        sheet.part('${r['name']}', r['v'] as int);
      }
      sheet.total('مجموع الإيرادات الأخرى', _sum(other));
    }
    if (spent.isNotEmpty) {
      sheet.title('المصاريف');
      for (final r in spent) {
        sheet.part('${r['name']}', r['v'] as int);
      }
      sheet.total('مجموع المصاريف', _sum(spent));
    }
    sheet.total('صافي الربح (الخسارة)', net);
  }
  return RData(
    ['البيان', 'جزئي ($base)', 'كلي ($base)'],
    sheet.rows,
    numeric: {1, 2},
    strong: sheet.strong,
    note: 'بالعملة المحاسبية $base',
  );
}

/// The balance sheet at the end of [asOf], in the base currency.
class Balances {
  final assets = <String, int>{},
      liabilities = <String, int>{},
      equity = <String, int>{};

  static int total(Map<String, int> m) => m.values.fold(0, (a, b) => a + b);
  int get totalAssets => total(assets);
  int get totalClaims => total(liabilities) + total(equity);
}

/// Sales, purchases, expenses, levies, the net profit and what falls to each
/// partner. [RParams.q] narrows the partner blocks to matching names.
Future<RData> partnersReport(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final s = await sv.partners.statement(p.from, p.to);
  var bought = 0;
  for (final r in await sv.db.q(
    "SELECT doc_type,total,rate FROM invoices WHERE doc_type IN ('purchase','purchase_return') AND status='posted' AND date BETWEEN ? AND ?",
    [p.from, p.to],
  )) {
    final v = Fx.toBase(r['total'] as int, r['rate'] as int);
    bought += r['doc_type'] == 'purchase' ? v : -v;
  }
  String percent(int v) => '${Fx.qty(v)}%';
  final sheet = _Sheet((v) => fmtMoney(v, base));
  sheet.title('المبيعات والإيرادات');
  for (final (name, v) in s.revenue) {
    sheet.part(name, v);
  }
  sheet.total('مجموع الإيرادات', s.totalRevenue);
  sheet.title('المشتريات');
  sheet.part('صافي فواتير المشتريات في الفترة (للعلم)', bought);
  sheet.title('التكاليف والمصاريف');
  for (final (name, v) in s.expenses) {
    sheet.part(name, v);
  }
  sheet.total('مجموع التكاليف والمصاريف', s.totalExpenses);
  sheet.total('مجمل الربح (المبيعات - تكلفتها)', s.grossProfit);
  sheet.total('الربح قبل الضرائب والمخالفات', s.beforeLevies);
  sheet.part('يُطرح: الضرائب والرسوم', s.taxes);
  sheet.part('يُطرح: المخالفات والغرامات', s.fines);
  sheet.total('صافي الربح (الخسارة)', s.netProfit);
  final margin = s.netMargin;
  sheet._put([
    'نسبة صافي الربح من الإيرادات',
    '',
    margin == null ? '—' : percent(margin),
  ], true);
  final only = p.q.trim();
  for (final d in s.partners) {
    if (only.isNotEmpty && !d.partner.name.contains(only)) continue;
    sheet.title(
      'الشريك ${d.partner.name} - نسبته ${percent(d.partner.share)}',
    );
    sheet.part('حصته من الربح قبل الضرائب والمخالفات', d.profit);
    sheet.part(
      s.equalLevies
          ? 'يُطرح: حصته من الضرائب والمخالفات (بالتساوي)'
          : 'يُطرح: حصته من الضرائب والمخالفات (حسب النسبة)',
      d.levy,
    );
    sheet.total('ربح الشريك ${d.partner.name}', d.net);
    sheet.part('مسحوباته في الفترة', d.drawn);
    sheet.part('ما أضافه في الفترة', d.added);
    sheet.total('الباقي له من ربح الفترة بعد المسحوبات', d.net - d.drawn);
    sheet.part('رصيد حسابه الجاري (إضافات - مسحوبات)', d.balance);
  }
  if (s.partners.isNotEmpty && s.unallocated != 0) {
    sheet.total('ربح غير موزع (النسب أقل من 100%)', s.unallocated);
  }
  return RData(
    ['البيان', 'جزئي ($base)', 'كلي ($base)'],
    sheet.rows,
    numeric: {1, 2},
    strong: sheet.strong,
    note: s.partners.isEmpty
        ? 'لا يوجد شركاء بعد؛ أضفهم من «المحاسبة ← الشركاء».'
        : 'بالعملة المحاسبية $base • النسب هي الحالية في بطاقات الشركاء',
  );
}

Future<Balances> balancesAt(Services sv, String asOf) async {
  final out = Balances();
  void add(Map<String, int> to, String name, int v) {
    if (v != 0) to[name] = (to[name] ?? 0) + v;
  }

  // party accounts are split by party: what a customer paid in advance is a
  // debt of ours, never a smaller receivable
  for (final r in await sv.db.q(
    "SELECT a.code,a.name,a.type,SUM(l.debit_base-l.credit_base) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.type IN ('asset','liability','equity') AND e.date<=? GROUP BY a.id, CASE WHEN a.code IN ('1200','2100') THEN l.contact_id END ORDER BY a.code",
    [asOf],
  )) {
    final v = r['v'] as int, code = '${r['code']}', name = '${r['name']}';
    if (code == '1200' && v < 0) {
      add(out.liabilities, 'دفعات مقدمة من الزبائن', -v);
    } else if (code == '2100' && v > 0) {
      add(out.assets, 'دفعات مقدمة للموردين', v);
    } else if (r['type'] == 'asset') {
      add(out.assets, name, v);
    } else if (r['type'] == 'liability') {
      add(out.liabilities, name, -v);
    } else {
      add(out.equity, name, -v);
    }
  }
  // nothing closes the year in the journal: profit is shown under equity
  final year = '${asOf.substring(0, 4)}-01-01';
  final profit = await sv.db.q1(
    "SELECT COALESCE(SUM(CASE WHEN e.date<? THEN l.credit_base-l.debit_base ELSE 0 END),0) past,COALESCE(SUM(CASE WHEN e.date>=? THEN l.credit_base-l.debit_base ELSE 0 END),0) cur FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.type IN ('revenue','expense') AND e.date<=?",
    [year, year, asOf],
  );
  add(out.equity, 'أرباح سنوات سابقة', profit!['past'] as int);
  add(out.equity, 'ربح السنة الحالية', profit['cur'] as int);
  return out;
}

Future<RData> balanceSheet(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final b = await balancesAt(sv, p.to);
  final sheet = _Sheet((v) => fmtMoney(v, base));
  void side(String title, Map<String, int> m, String totalText) {
    sheet.title(title);
    for (final e in m.entries) {
      sheet.part(e.key, e.value);
    }
    sheet.total(totalText, Balances.total(m));
  }

  if (b.assets.isNotEmpty || b.totalClaims != 0) {
    side('الموجودات', b.assets, 'مجموع الموجودات');
    side('المطاليب', b.liabilities, 'مجموع المطاليب');
    side('حقوق الملكية', b.equity, 'مجموع حقوق الملكية');
    sheet.total('مجموع المطاليب وحقوق الملكية', b.totalClaims);
  }
  return RData(
    ['البيان', 'جزئي ($base)', 'كلي ($base)'],
    sheet.rows,
    numeric: {1, 2},
    strong: sheet.strong,
    note:
        '${b.totalAssets == b.totalClaims ? 'الميزانية متوازنة' : 'الميزانية غير متوازنة!'} • لا يسجّل البرنامج الأصول الثابتة (الآليات والعقارات) ولا استهلاكها',
  );
}

Future<RData> taxReturn(Services sv, RParams p) async {
  const headers = ['#', 'البيان', 'المبلغ (ل.س)'];
  final year = int.parse(p.to.substring(0, 4));
  final form = await TaxForm.load(sv, year);
  final rate = form.rate;
  if (rate <= 0) {
    return RData(
      headers,
      const [],
      numeric: {2},
      note:
          'أدخل سعر صرف سنة $year من زر «بيانات البيان» لتحويل الدفاتر إلى الليرة السورية.',
    );
  }
  int conv(int v) => Fx.mulDiv(v, rate, Fx.mScale);
  String money(int v) => fmtMoney(v, 'SYP');

  final results = await _results(sv, p.from, p.to);
  final revenue = [
    for (final r in results)
      if (r['type'] == 'revenue') ('${r['name']}', conv(r['v'] as int)),
  ];
  final expense = [
    for (final r in results)
      if (r['type'] == 'expense') ('${r['name']}', conv(r['v'] as int)),
  ];
  int total(List<(String, int)> x) => x.fold(0, (a, e) => a + e.$2);
  final gross = total(revenue), spent = total(expense);
  final t = computeTax(form.basis, gross - spent, form.amounts, gross: gross);

  final rows = <List<String>>[];
  final strong = <int>{};
  var n = 0;
  void title(String text) {
    strong.add(rows.length);
    rows.add(['', text, '']);
  }

  void line(String text, int v, {bool set = false}) {
    if (set) strong.add(rows.length);
    rows.add(['${++n}', text, money(v)]);
  }

  title('أولاً: الدخل الإجمالي');
  for (final (name, v) in revenue) {
    line(name, v);
  }
  line('مجموع الدخل الإجمالي', gross, set: true);
  title('ثانياً: التكاليف والمصاريف');
  for (final (name, v) in expense) {
    line(name, v);
  }
  line('مجموع التكاليف والمصاريف', spent, set: true);
  line('صافي الربح المحاسبي', gross - spent, set: true);
  title('ثالثاً: التعديلات الضريبية');
  line('يُضاف: نفقات غير مقبولة', t.disallowed);
  line('يُضاف: ضيافة تزيد على 1% من الدخل الإجمالي', t.hospitalityExcess);
  line('يُطرح: استهلاكات غير مسجلة في الدفاتر', t.depreciation);
  line('يُطرح: إيرادات معفاة', t.exemptIncome);
  line('يُطرح: خسائر مدورة', t.losses);
  line('يُطرح: تبرعات مقبولة', t.donations);
  line('الربح الضريبي', t.profit, set: true);
  line('يُطرح: الحد المعفى', t.exempt);
  line('يُطرح: إعفاءات عائلية', t.family);
  line('الدخل الخاضع للضريبة', t.taxable, set: true);
  title('رابعاً: احتساب الضريبة (${form.basis.label})');
  for (final (name, v) in t.bands) {
    line(name, v);
  }
  line('ضريبة الدخل', t.tax, set: true);
  line('إضافات على الضريبة', t.surcharge);
  line('يُطرح: سلف ودفعات مسددة', t.prepaid);
  line('الضريبة المستحقة للدفع', t.due, set: true);

  final b = await balancesAt(sv, p.to);
  title('مرفق: الميزانية العمومية في $year-12-31');
  void side(String head, Map<String, int> m, String totalText) {
    title(head);
    for (final e in m.entries) {
      rows.add(['', e.key, money(conv(e.value))]);
    }
    strong.add(rows.length);
    rows.add(['', totalText, money(conv(Balances.total(m)))]);
  }

  side('الموجودات', b.assets, 'مجموع الموجودات');
  side('المطاليب', b.liabilities, 'مجموع المطاليب');
  side('حقوق الملكية', b.equity, 'مجموع حقوق الملكية');
  strong.add(rows.length);
  rows.add(['', 'مجموع المطاليب وحقوق الملكية', money(conv(b.totalClaims))]);

  return RData(
    headers,
    rows,
    numeric: {2},
    strong: strong,
    note: [
      'سعر الصرف المعتمد: ${Fx.fmt(rate, Fx.mScale, trim: true)} ل.س',
      ...form.taxpayer,
      'تحقق من الأحكام النافذة مع محاسب قانوني قبل التقديم',
    ].join(' • '),
    footer: const [
      'أصرّح بأن المعلومات الواردة في هذا البيان مطابقة للدفاتر والمستندات.',
      'المكلف: ........................    المحاسب القانوني: ........................    التاريخ: ....................',
    ],
  );
}
