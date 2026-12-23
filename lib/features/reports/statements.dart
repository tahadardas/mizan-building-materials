// Year-end statements built from the journal: income statement, balance sheet
// and the annual tax return.
import '../../core/accounting/internal_freight.dart';
import '../../core/accounting/partner_service.dart';
import '../../core/accounting/stock_outlook.dart';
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
Future<List<DRow>> _results(Services sv, String from, String to) async {
  final rows = await sv.db.q(
    "SELECT a.code,a.name,a.type,SUM(CASE WHEN a.type='revenue' THEN l.credit_base-l.debit_base ELSE l.debit_base-l.credit_base END) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.type IN ('revenue','expense') AND e.date BETWEEN ? AND ? GROUP BY a.id HAVING v<>0 ORDER BY a.code",
    [from, to],
  );
  final held = await deferredFreight(sv.db, from, to);
  return [
    ...rows,
    if (held != 0)
      {'code': '4900', 'name': unrealizedLabel, 'type': 'revenue', 'v': -held},
  ];
}

int _sum(Iterable<DRow> rows) =>
    rows.fold<int>(0, (a, r) => a + (r['v'] as int));

/// [expected] adds what the stock on hand would earn, apart from the result.
Future<RData> incomeStatement(
  Services sv,
  RParams p, {
  bool expected = true,
}) async {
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
  final stock = expected
      ? await stockExpectation(sv.db, p.to)
      : (cost: 0, profit: 0);
  if (stock.cost != 0) {
    sheet.title('للعلم: المخزون الموجود (ليس ربحاً محققاً)');
    sheet.part('كلفة المخزون', stock.cost);
    sheet.part('قيمته لو بيع بالسعر الوسطي', stock.cost + stock.profit);
    sheet.part('الربح المتوقع منه', stock.profit);
    sheet.total('صافي الربح لو بيع المخزون كله', net + stock.profit);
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

/// How the net profit is reached and what falls to each partner: one column
/// per partner beside the total, then the money that moved without being part
/// of the profit. [RParams.q] narrows the partner columns to matching names.
Future<RData> partnersReport(Services sv, RParams p) async {
  final base = await sv.accounting.baseCurrency();
  final s = await sv.partners.statement(p.from, p.to);
  Future<int> debit(
    String where, [
    List<Object?> args = const [],
  ]) => sv.db.scalarInt(
    'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l '
    'JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id '
    'WHERE $where',
    args,
  );
  var bought = 0;
  for (final r in await sv.db.q(
    "SELECT doc_type,total,rate FROM invoices WHERE doc_type IN ('purchase','purchase_return') AND status='posted' AND date BETWEEN ? AND ?",
    [p.from, p.to],
  )) {
    final v = Fx.toBase(r['total'] as int, r['rate'] as int);
    bought += r['doc_type'] == 'purchase' ? v : -v;
  }
  final period = [p.from, p.to];
  final stock =
      await debit("a.code='1100' AND e.date<=?", [p.to]) -
      await unrealizedFreight(sv.db, p.to);
  final advances = await debit(
    "a.code='1300' AND e.source_type='voucher' AND e.date BETWEEN ? AND ?",
    period,
  );
  final paid = await debit(
    "a.code='2100' AND e.source_type='voucher' AND e.date BETWEEN ? AND ?",
    period,
  );
  final loose = await debit("a.code='3200' AND e.date BETWEEN ? AND ?", period);
  final former = await debit(
    "a.code='3500' AND e.date BETWEEN ? AND ?",
    period,
  );

  final only = p.q.trim();
  final shown = [
    for (final d in s.partners)
      if (only.isEmpty || d.partner.name.contains(only)) d,
  ];
  String money(int v) => fmtMoney(v, base);
  String percent(int v) => '${Fx.qty(v)}%';
  final rows = <List<String>>[];
  final strong = <int>{};
  void put(String text, String total, List<String>? each, bool set) {
    if (set) strong.add(rows.length);
    rows.add([text, total, ...each ?? List.filled(shown.length, '')]);
  }

  void title(String text) => put(text, '', null, true);
  void line(String text, int v, {bool set = false}) =>
      put(text, money(v), null, set);
  void split(
    String text,
    int total,
    int Function(PartnerDue d) of, {
    bool set = false,
  }) => put(text, money(total), [for (final d in shown) money(of(d))], set);
  int all(int Function(PartnerDue d) of) =>
      s.partners.fold(0, (a, d) => a + of(d));

  title('أولاً: كيف حُسب صافي الربح');
  for (final (name, v) in s.revenue) {
    line(name, v);
  }
  line('مجموع الإيرادات', s.totalRevenue, set: true);
  for (final (name, v) in s.expenses) {
    line('يُطرح: $name', v);
  }
  line('الربح قبل الضرائب والمخالفات', s.beforeLevies, set: true);
  line('يُطرح: الضرائب والرسوم', s.taxes);
  line('يُطرح: المخالفات والغرامات', s.fines);
  line('صافي الربح (الخسارة)', s.netProfit, set: true);
  final margin = s.netMargin;
  put(
    'نسبة صافي الربح من الإيرادات',
    margin == null ? '—' : percent(margin),
    null,
    false,
  );

  if (s.partners.isNotEmpty) {
    title('ثانياً: حصة كل شريك');
    put('نسبته', percent(all((d) => d.partner.share)), [
      for (final d in shown) percent(d.partner.share),
    ], false);
    split('حصته من الربح قبل الضرائب', s.beforeLevies, (d) => d.profit);
    split(
      s.equalLevies
          ? 'يُطرح: نصيبه من الضرائب والمخالفات (بالتساوي)'
          : 'يُطرح: نصيبه من الضرائب والمخالفات (حسب النسبة)',
      s.levies,
      (d) => d.levy,
    );
    split('ربح كل شريك', all((d) => d.net), (d) => d.net, set: true);
    split('يُطرح: مسحوباته في الفترة', all((d) => d.drawn), (d) => d.drawn);
    split(
      'الباقي له من ربح الفترة',
      all((d) => d.net - d.drawn),
      (d) => d.net - d.drawn,
      set: true,
    );
    split('ما أضافه في الفترة', all((d) => d.added), (d) => d.added);
    split(
      'رصيد حسابه الجاري (ما بقي له عند المركز)',
      all((d) => d.balance),
      (d) => d.balance,
    );
    if (s.unallocated != 0) {
      line('ربح غير موزع (مجموع النسب أقل من 100%)', s.unallocated, set: true);
    }
  }

  final expected = await stockExpectation(sv.db, p.to);
  if (stock != 0) {
    title('لو بيع المخزون الموجود بالسعر الوسطي (ليس ربحاً محققاً بعد)');
    line('كلفة المخزون', expected.cost);
    line('قيمته لو بيع', expected.cost + expected.profit);
    int share(PartnerDue d) =>
        Fx.mulDiv(expected.profit, d.partner.share, 100 * Fx.qScale);
    split('الربح المتوقع منه', expected.profit, share);
    if (s.partners.isNotEmpty) {
      split(
        'ربح كل شريك لو بيع المخزون',
        all((d) => d.net) + expected.profit,
        (d) => d.net + share(d),
        set: true,
      );
    } else {
      line(
        'صافي الربح لو بيع المخزون كله',
        s.netProfit + expected.profit,
        set: true,
      );
    }
  }

  title('ثالثاً: مبالغ لا تدخل في حساب الربح');
  line('مشتريات الفترة (تُحسب تكلفتها عند بيعها فقط)', bought);
  line('بضاعة في المخزن لم تُبَع بعد (آخر الفترة)', stock);
  line('دفعات للموردين (تسديد دين)', paid);
  line('سلف العمال (دين عليهم حتى تُحسم من أجورهم)', advances);
  line('مسحوبات غير منسوبة لشريك', loose);
  line('مصاريف إدارة سابقة (خارج الأرباح)', former);

  return RData(
    [
      'البيان',
      'المجموع ($base)',
      for (final d in shown) '${d.partner.name} ($base)',
    ],
    rows,
    numeric: {for (var i = 1; i <= shown.length + 1; i++) i},
    strong: strong,
    note: s.partners.isEmpty
        ? 'لا يوجد شركاء بعد؛ أضفهم من «الحسابات ← الشركاء».'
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
  // own-truck charges still in stock are neither profit nor stock value
  final held = await unrealizedFreight(sv.db, asOf);
  final heldBefore = held == 0
      ? 0
      : held - await deferredFreight(sv.db, year, asOf);
  if (held != 0) {
    final stock = await sv.db.q1("SELECT name FROM accounts WHERE code='1100'");
    add(out.assets, '${stock!['name']}', -held);
  }
  add(out.equity, 'أرباح سنوات سابقة', (profit!['past'] as int) - heldBefore);
  add(
    out.equity,
    'ربح السنة الحالية',
    (profit['cur'] as int) - (held - heldBefore),
  );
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
