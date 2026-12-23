// The Ministry of Finance return (نموذج 2/أ) filled from the books. The blank
// workbook in assets/forms keeps its own layout and formulas; only input cells
// are written here.
import '../../core/accounting/internal_freight.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../core/accounting/accounting_service.dart';
import '../../core/fixed.dart';
import '../../core/services.dart';
import 'tax.dart';

const officialFormAsset = 'assets/forms/tax_2a.xlsx';

/// A whole number in Arabic words.
String tafqit(int n) {
  const small = [
    '', 'واحد', 'اثنان', 'ثلاثة', 'أربعة', 'خمسة', 'ستة', 'سبعة', 'ثمانية', //
    'تسعة', 'عشرة', 'أحد عشر', 'اثنا عشر', 'ثلاثة عشر', 'أربعة عشر',
    'خمسة عشر', 'ستة عشر', 'سبعة عشر', 'ثمانية عشر', 'تسعة عشر',
  ];
  const tens = [
    '', '', 'عشرون', 'ثلاثون', 'أربعون', 'خمسون', 'ستون', 'سبعون', 'ثمانون', //
    'تسعون',
  ];
  const hundreds = [
    '', 'مئة', 'مئتان', 'ثلاثمئة', 'أربعمئة', 'خمسمئة', 'ستمئة', 'سبعمئة', //
    'ثمانمئة', 'تسعمئة',
  ];
  String below1000(int v) {
    final r = v % 100;
    return [
      if (v >= 100) hundreds[v ~/ 100],
      if (r > 0 && r < 20) small[r],
      if (r >= 20 && r % 10 > 0) small[r % 10],
      if (r >= 20) tens[r ~/ 10],
    ].join(' و');
  }

  if (n == 0) return 'صفر';
  if (n < 0) return 'سالب ${tafqit(-n)}';
  final parts = <String>[];
  var rest = n;
  for (final (size, one, two, few, many) in const [
    (1000000000, 'مليار', 'ملياران', 'مليارات', 'ملياراً'),
    (1000000, 'مليون', 'مليونان', 'ملايين', 'مليوناً'),
    (1000, 'ألف', 'ألفان', 'آلاف', 'ألفاً'),
  ]) {
    final g = rest ~/ size;
    rest %= size;
    if (g == 0) continue;
    if (g == 1) {
      parts.add(one);
    } else if (g == 2) {
      parts.add(two);
    } else if (g <= 10) {
      parts.add('${tafqit(g)} $few');
    } else {
      parts.add('${tafqit(g)} ${g % 100 == 0 ? one : many}');
    }
  }
  if (rest > 0) parts.add(below1000(rest));
  return parts.join(' و');
}

/// One worksheet's XML, written cell by cell. The blank form already holds an
/// element for every cell we fill, so its style is kept.
class _Sheet {
  _Sheet(this.xml);
  String xml;

  RegExpMatch _find(String ref) {
    final m = RegExp(
      '<c r="$ref"(?![0-9])([^>]*?)(?:/>|>(.*?)</c>)',
      dotAll: true,
    ).firstMatch(xml);
    if (m == null) throw StateError('الخلية $ref غير موجودة في النموذج');
    return m;
  }

  void _put(String ref, String type, String body) {
    final m = _find(ref);
    final style = RegExp(r' s="\d+"').firstMatch(m[1]!)?[0] ?? '';
    xml = xml.replaceRange(m.start, m.end, '<c r="$ref"$style$type>$body</c>');
  }

  /// [v] is at money scale.
  void number(String ref, int v) => _put(
    ref,
    '',
    '<v>${v % Fx.mScale == 0 ? v ~/ Fx.mScale : v / Fx.mScale}</v>',
  );

  void text(String ref, String v) => _put(
    ref,
    ' t="inlineStr"',
    '<is><t xml:space="preserve">${const HtmlEscape(HtmlEscapeMode.element).convert(v)}</t></is>',
  );

  /// One digit per box. The page reads right to left, so the units digit goes
  /// in the first column.
  void digits(String firstColumn, int row, String value, int boxes) {
    var col = 0;
    for (final ch in firstColumn.codeUnits) {
      col = col * 26 + ch - 64;
    }
    final d = value.split('').reversed.take(boxes).toList();
    for (var i = 0; i < d.length; i++) {
      final c = col + i;
      final name = c > 26
          ? '${String.fromCharCode(64 + (c - 1) ~/ 26)}${String.fromCharCode(65 + (c - 1) % 26)}'
          : String.fromCharCode(64 + c);
      text('$name$row', d[i]);
    }
  }
}

/// A year's figures in the currency the form is stated in.
class _Year {
  final sales = <String, int>{}; // by account code, positive on its side
  int openingStock = 0, closingStock = 0, salesReturns = 0, buyReturns = 0;
  final balance = <String, int>{}; // debit minus credit
  int customerAdvances = 0, supplierAdvances = 0, pastProfit = 0;

  int get(String code) => sales[code] ?? 0;
}

Future<_Year> _read(Services sv, int year, int Function(int) conv) async {
  final from = '$year-01-01', to = '$year-12-31';
  final out = _Year();
  const join =
      'FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id';
  for (final r in await sv.db.q(
    "SELECT a.code,a.type,SUM(CASE WHEN a.type='revenue' THEN l.credit_base-l.debit_base ELSE l.debit_base-l.credit_base END) v $join WHERE a.type IN ('revenue','expense') AND e.date BETWEEN ? AND ? GROUP BY a.id HAVING v<>0",
    [from, to],
  )) {
    // a sub-account of the chart counts on the line of its account
    final code = '${r['code']}'.substring(0, 4);
    // an account the form has no line for still has to be counted
    const known = [
      '4100', '4200', '4300', '4900', '5100', '5200', '5300', '5400', //
      '5500', '5600', '5700',
    ];
    final key = known.contains(code)
        ? code
        : (r['type'] == 'revenue' ? '4900' : 'other');
    out.sales[key] = (out.sales[key] ?? 0) + conv(r['v'] as int);
  }

  // stock: what the ledger held, and what opening entries brought in
  Future<int> one(String sql, List<Object?> args) async =>
      conv((await sv.db.q1(sql, args))!['v'] as int);
  const stock =
      "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) v $join WHERE a.code='1100'";
  out.openingStock =
      await one('$stock AND e.date<?', [from]) +
      await one(
        "$stock AND e.date BETWEEN ? AND ? AND EXISTS(SELECT 1 FROM journal_lines x JOIN accounts y ON y.id=x.account_id WHERE x.entry_id=e.id AND y.code='3900')",
        [from, to],
      );
  out.closingStock = await one('$stock AND e.date<=?', [to]);
  Future<int> returns(String type, String code) => one(
    "SELECT COALESCE(SUM(ABS(l.debit_base-l.credit_base)),0) v $join JOIN invoices i ON e.source_type='invoice' AND i.id=e.source_id WHERE a.code=? AND i.doc_type=? AND i.status='posted' AND e.date BETWEEN ? AND ?",
    [code, type, from, to],
  );
  out.salesReturns = await returns('sale_return', '4100');
  out.buyReturns = await returns('purchase_return', '1100');

  // the balance sheet, with what a party paid in advance on the other side
  for (final r in await sv.db.q(
    "SELECT a.code,a.type,SUM(l.debit_base-l.credit_base) v $join WHERE a.type IN ('asset','liability','equity') AND e.date<=? GROUP BY a.id, CASE WHEN a.code IN ('1200','2100') THEN l.contact_id END",
    [to],
  )) {
    final v = conv(r['v'] as int), code = '${r['code']}';
    if (code == '1200' && v < 0) {
      out.customerAdvances -= v;
    } else if (code == '2100' && v > 0) {
      out.supplierAdvances += v;
    } else {
      const known = [
        '1010', '1100', '1200', '1300', '1310', '2100', '2150', '2200', //
        '3100', '3200', '3900',
      ];
      final key = known.contains(code) ? code : '${r['type']}';
      out.balance[key] = (out.balance[key] ?? 0) + v;
    }
  }
  out.pastProfit = await one(
    "SELECT COALESCE(SUM(l.credit_base-l.debit_base),0) v $join WHERE a.type IN ('revenue','expense') AND e.date<?",
    [from],
  );
  // own-truck charges still in stock are neither income nor stock value
  final before = conv(await unrealizedFreight(sv.db, '${year - 1}-12-31'));
  final after = conv(await unrealizedFreight(sv.db, to));
  if (before != 0 || after != 0) {
    out.sales['4900'] = (out.sales['4900'] ?? 0) - (after - before);
    out.openingStock -= before;
    out.closingStock -= after;
    out.balance['1100'] = (out.balance['1100'] ?? 0) - after;
    out.pastProfit -= before;
  }
  return out;
}

/// The income statement and balance sheet in column [col] (D this year, E the
/// one before).
void _statements(_Sheet income, _Sheet position, _Year y, String col) {
  void inc(int row, int v) {
    if (v != 0) income.number('$col$row', v);
  }

  void pos(int row, int v) {
    if (v != 0) position.number('$col$row', v);
  }

  inc(7, y.get('4100') + y.salesReturns);
  inc(9, y.salesReturns);
  // stock losses belong to the cost of goods; purchases then close the identity
  final cost = y.get('5100') + y.get('5600');
  final purchases = cost - y.openingStock + y.closingStock;
  inc(15, y.openingStock);
  inc(16, purchases + y.buyReturns);
  inc(18, y.buyReturns);
  inc(20, y.closingStock);
  inc(57, y.get('4200') + y.get('4300') + y.get('4900')); // services
  inc(58, y.get('5300')); // equipment, their direct cost
  inc(90, y.get('5200'));
  final fx = y.get('5500');
  if (fx < 0) inc(81, -fx);
  if (fx > 0) inc(116, fx);
  inc(119, y.get('5400'));
  inc(120, y.get('5700'));
  inc(121, y.get('other'));

  int b(String code) => y.balance[code] ?? 0;
  pos(60, b('1100'));
  pos(69, b('1200'));
  pos(78, b('1300') + b('1310') + b('asset'));
  pos(82, y.supplierAdvances);
  pos(101, b('1010'));
  pos(122, -(b('3100') + b('3900')));
  pos(136, y.pastProfit);
  pos(139, -b('equity'));
  pos(140, b('3200'));
  pos(157, -b('2100'));
  pos(165, -b('2150'));
  pos(167, -b('2200'));
  pos(168, y.customerAdvances);
  pos(173, -b('liability'));
}

/// The blank [template] filled for [year]. The exchange rate and the figures
/// the books do not hold are those of «بيانات البيان».
Future<Uint8List> fillOfficialForm(
  Services sv,
  int year,
  Uint8List template,
) async {
  final form = await TaxForm.load(sv, year);
  if (form.rate <= 0) {
    throw AppException('أدخل سعر صرف سنة $year من زر «بيانات البيان» أولاً');
  }
  // two zeros left the pound on 1/1/2026: earlier years were kept in the old one
  final scale = year < 2026 ? 100 : 1;
  int conv(int v) => Fx.mulDiv(v, form.rate, Fx.mScale) * scale;

  final y = await _read(sv, year, conv);
  final files = ZipDecoder().decodeBytes(template);
  final sheets = <int, _Sheet>{
    for (var i = 1; i <= 8; i++)
      i: _Sheet(
        utf8.decode(
          files.findFile('xl/worksheets/sheet$i.xml')!.content as List<int>,
        ),
      ),
  };
  final cover = sheets[1]!,
      notes = sheets[2]!,
      calc = sheets[3]!,
      adjust = sheets[4]!,
      position = sheets[5]!,
      income = sheets[7]!;

  _statements(income, position, y, 'D');
  if ((await TaxForm.load(sv, year - 1)).rate > 0) {
    final prior = (await TaxForm.load(sv, year - 1)).rate;
    final before = await _read(
      sv,
      year - 1,
      (v) => Fx.mulDiv(v, prior, Fx.mScale) * scale,
    );
    _statements(income, position, before, 'E');
  }

  // tax: the law's figures are new pounds, the sheets may be in old ones
  final revenue = [
    '4100',
    '4200',
    '4300',
    '4900',
  ].fold(0, (a, c) => a + y.get(c));
  final spent = [
    '5100', '5200', '5300', '5400', '5500', '5600', '5700', 'other', //
  ].fold(0, (a, c) => a + y.get(c));
  final t = computeTax(
    form.basis,
    (revenue - spent) ~/ scale,
    form.amounts,
    gross: revenue ~/ scale,
  );
  int out(int v) => v * scale;

  void adj(int row, int v, [String? label]) {
    if (v == 0) return;
    adjust.number('D$row', out(v));
    if (label != null) adjust.text('B$row', label);
  }

  adj(24, t.disallowed, 'نفقات غير مقبولة أخرى');
  adj(25, t.hospitalityExcess, 'ضيافة تزيد على 1% من الإيرادات');
  adj(36, t.depreciation, 'استهلاكات غير مسجلة في الدفاتر');
  adj(37, t.donations, 'تبرعات مقبولة غير مسجلة في الدفاتر');
  adj(52, t.losses);
  adj(59, t.exemptIncome, 'إيرادات معفاة');

  if (form.basis.id == 'person') {
    calc.number('F4', out(t.exempt));
    for (var i = 0; i < t.slices.length && i < 5; i++) {
      final (part, rate, tax) = t.slices[i];
      calc.number('E${6 + i}', out(part));
      calc.text('F${6 + i}', '$rate%');
      calc.number('G${6 + i}', out(tax));
    }
    calc.number('G11', out(t.tax));
    calc.number('G12', out(t.surcharge));
  } else {
    calc.number('E17', out(t.taxable));
    calc.text('E18', '${form.basis.bands.last.$2}%');
    calc.number('E19', out(t.tax));
    calc.number('E20', out(t.surcharge));
  }
  calc.number('D25', out(t.tax));
  calc.number('E25', out(t.surcharge));
  calc.number('F25', out(t.tax + t.surcharge));
  calc.number('F26', out(t.prepaid));
  calc.number('F28', out(t.due));

  // cover
  Future<String> who(String key, [String? fallback]) async {
    final v = await sv.accounting.setting('tax.$key');
    return v.isEmpty && fallback != null
        ? await sv.accounting.setting(fallback)
        : v;
  }

  cover.text('S7', '$year');
  cover.text(
    'A25',
    'نتقدم /  أتقدم ببيان الأعمال عن عام $year حيث بلغ رقم العمل السنوي *',
  );
  cover.text(
    'A27',
    'نتقدم /  أتقدم ببيان الأعمال عن عام $year حيث بلغ رقم العمل السنوي *',
  );
  cover.digits(
    'P',
    10,
    (await who('number')).replaceAll(RegExp(r'\s'), ''),
    12,
  );
  cover.text('L12', await who('activity'));
  cover.text('D15', await who('address', 'center_address'));
  cover.text('X15', await who('cr'));
  cover.text('AE15', await sv.accounting.setting('center_phone'));
  cover.text('Y17', await who('name', 'center_name'));
  cover.text('V22', '☑ تجاري');
  if (y.get('4200') + y.get('4300') + y.get('4900') != 0) {
    cover.text('AE22', '☑ خدمي');
  }

  // turnover and result, in the old pound and in the new one
  int whole(int v) => (v + Fx.mScale ~/ 2) ~/ Fx.mScale;
  final turnover = whole(revenue ~/ scale), result = whole(t.profit.abs());
  cover.digits('U', 25, '${turnover * 100}', 12);
  cover.text('C26', '${tafqit(turnover * 100)} ليرة سورية قديمة');
  cover.digits('U', 27, '$turnover', 12);
  cover.text('C28', '${tafqit(turnover)} ليرة سورية جديدة');
  cover.digits('K', 30, '${result * 100}', 12);
  cover.text('A31', '${tafqit(result * 100)} ليرة سورية قديمة لا غير');
  cover.digits('K', 32, '$result', 10);
  cover.text('A33', '${tafqit(result)} ليرة سورية جديدة لا غير');
  cover.text(
    t.profit > 0 ? 'J29' : (t.profit < 0 ? 'P29' : 'V29'),
    t.profit > 0 ? '☑ ربح' : (t.profit < 0 ? '☑ خسارة' : '☑ لا ربح ولا خسارة'),
  );

  final accountant = await who('accountant');
  if (accountant.isNotEmpty) {
    notes.text('A39', 'اسم المحاسب القانوني الثلاثي: $accountant');
  }

  final end = '31/12/$year';
  income.text('A1', 'قائمة الدخل كما تظهر في $end');
  for (final ref in ['A37', 'A72', 'A111']) {
    income.text(ref, 'تابع قائمة الدخل كما تظهر في $end');
  }
  position.text('A1', 'قائمــــة المركــــز المـــالـــي موقوفة بتاريخ $end');
  for (final ref in ['A39', 'A75', 'A112', 'A148']) {
    position.text(ref, 'تابع قائمة المركز المالي موقوفة بتاريخ $end');
  }

  final done = Archive();
  for (final f in files) {
    final m = RegExp(r'^xl/worksheets/sheet(\d)\.xml$').firstMatch(f.name);
    final sheet = m == null ? null : sheets[int.parse(m[1]!)];
    final bytes = sheet == null
        ? f.content as List<int>
        : utf8.encode(sheet.xml);
    done.addFile(ArchiveFile(f.name, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(done)!);
}
