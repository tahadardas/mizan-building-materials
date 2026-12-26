// A print template: elements placed in millimetres on bands around the table of
// a document. It holds data only: nothing in it is ever run.
import 'dart:convert';

enum Band {
  header('رأس كل صفحة'),
  body('قبل الجدول'),
  summary('بعد الجدول'),
  footer('تذييل كل صفحة');

  const Band(this.label);
  final String label;
}

enum ElementType {
  text('نص'),
  image('صورة'),
  line('خط'),
  rect('مستطيل'),
  qr('رمز QR'),
  barcode('باركود'),
  signature('توقيع'),
  watermark('علامة مائية');

  const ElementType(this.label);
  final String label;
}

/// The values a text may name as {{key}}, filled from the printed document.
const fieldLabels = <String, String>{
  'company.name': 'اسم المركز',
  'company.address': 'العنوان',
  'company.phone': 'الهاتف',
  'company.tax': 'الرقم الضريبي',
  'document.title': 'عنوان المستند',
  'document.subtitle': 'العنوان الفرعي',
  'document.info': 'بيانات المستند',
  'document.footer': 'أسطر الخاتمة',
  'document.number': 'رقم المستند',
  'document.date': 'تاريخ المستند',
  'document.total': 'الإجمالي',
  'document.words': 'المبلغ كتابة',
  'document.notes': 'ملاحظات',
  'document.code': 'رمز التحقق',
  'customer.name': 'الطرف (اسم الحساب)',
  'customer.code': 'رمز الحساب',
  'customer.phone': 'هاتف الطرف',
  'customer.address': 'عنوان الطرف',
  'customer.balance_before': 'الرصيد السابق للطرف',
  'customer.balance_after': 'رصيد الطرف بعد الفاتورة',
  'customer.balance_currency': 'عملة الرصيد',
  'customer.balance_date': 'تاريخ الرصيد',
  'document.type': 'نوع المستند',
  'document.currency': 'العملة',
  'document.rate': 'سعر الصرف',
  'document.subtotal': 'المجموع قبل الحسم',
  'document.discount': 'الحسم',
  'document.transport': 'أجرة النقل',
  'document.paid': 'المدفوع عند الإصدار',
  'document.remaining': 'المتبقي عند الإصدار',
  'statement.from': 'الكشف من تاريخ',
  'statement.to': 'الكشف إلى تاريخ',
  'statement.opening': 'الرصيد الافتتاحي',
  'statement.debit': 'مجموع المدين',
  'statement.credit': 'مجموع الدائن',
  'statement.closing': 'الرصيد الختامي (له/عليه)',
  'issue.number': 'رقم الإصدار',
  'issue.date': 'تاريخ الإصدار',
  'user.name': 'المستخدم',
  'print.date': 'تاريخ الطباعة',
  'page': 'رقم الصفحة',
  'pages': 'عدد الصفحات',
};

class TElement {
  TElement({
    required this.type,
    required this.band,
    this.x = 0,
    this.y = 0,
    this.w = 40,
    this.h = 8,
    this.text = '',
    this.size = 10,
    this.color = 0x000000,
    this.fill,
    this.bold = false,
    this.underline = false,
    this.align = 'right',
    this.rtl = true,
    this.padding = 0,
    this.border = 0,
    this.hideIfEmpty = false,
    this.locked = false,
    this.hidden = false,
    this.asset,
    this.opacity = 1,
  });

  ElementType type;
  Band band;

  /// Millimetres from the left and top of the band, inside the margins.
  double x, y, w, h;
  String text, align;
  double size, padding, border, opacity;
  int color;
  int? fill, asset;
  bool bold, underline, rtl, hideIfEmpty, locked, hidden;

  TElement copy() => TElement.fromJson(toJson());

  Map<String, Object?> toJson() => {
    'type': type.name,
    'band': band.name,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    if (text.isNotEmpty) 'text': text,
    'size': size,
    'color': color,
    'fill': ?fill,
    if (bold) 'bold': true,
    if (underline) 'underline': true,
    'align': align,
    if (!rtl) 'rtl': false,
    if (padding != 0) 'padding': padding,
    if (border != 0) 'border': border,
    if (hideIfEmpty) 'hideIfEmpty': true,
    if (locked) 'locked': true,
    if (hidden) 'hidden': true,
    'asset': ?asset,
    if (opacity != 1) 'opacity': opacity,
  };

  static double _n(Object? v, double or, [double max = 2000]) =>
      v is num && v.isFinite ? v.toDouble().clamp(0, max) : or;

  static TElement fromJson(Map<String, Object?> j) => TElement(
    type: ElementType.values.byName('${j['type']}'),
    band: Band.values.byName('${j['band']}'),
    x: _n(j['x'], 0),
    y: _n(j['y'], 0),
    w: _n(j['w'], 40),
    h: _n(j['h'], 8),
    text: '${j['text'] ?? ''}',
    size: _n(j['size'], 10, 96).clamp(4, 96),
    color: j['color'] is int ? j['color'] as int : 0,
    fill: j['fill'] as int?,
    bold: j['bold'] == true,
    underline: j['underline'] == true,
    align: '${j['align'] ?? 'right'}',
    rtl: j['rtl'] != false,
    padding: _n(j['padding'], 0, 20),
    border: _n(j['border'], 0, 10),
    hideIfEmpty: j['hideIfEmpty'] == true,
    locked: j['locked'] == true,
    hidden: j['hidden'] == true,
    asset: j['asset'] as int?,
    opacity: _n(j['opacity'], 1, 1),
  );
}

/// One column of the table, chosen by the heading of the document's column.
class TColumn {
  TColumn(this.header, {this.title = '', this.width = 0, this.hidden = false});
  String header, title;

  /// Relative width; 0 sizes by content.
  double width;
  bool hidden;

  Map<String, Object?> toJson() => {
    'header': header,
    if (title.isNotEmpty) 'title': title,
    if (width != 0) 'width': width,
    if (hidden) 'hidden': true,
  };

  static TColumn fromJson(Map<String, Object?> j) => TColumn(
    '${j['header']}',
    title: '${j['title'] ?? ''}',
    width: TElement._n(j['width'], 0, 100),
    hidden: j['hidden'] == true,
  );
}

class Template {
  Template({
    this.width = 210,
    this.height = 297,
    this.margin = 10,
    Map<Band, double>? bands,
    List<TElement>? elements,
    List<TColumn>? columns,
    this.tableSize = 9,
    this.headColor = 0x1F3A5F,
    this.stripes = true,
  }) : bands = bands ?? {Band.header: 30, Band.footer: 12},
       elements = elements ?? [],
       columns = columns ?? [];

  double width, height, margin, tableSize;
  Map<Band, double> bands;
  List<TElement> elements;

  /// Empty prints every column of the document.
  List<TColumn> columns;
  int headColor;
  bool stripes;

  double band(Band b) => bands[b] ?? 0;

  String encode() => jsonEncode({
    'v': 1,
    'width': width,
    'height': height,
    'margin': margin,
    'bands': {for (final e in bands.entries) e.key.name: e.value},
    'elements': [for (final e in elements) e.toJson()],
    'columns': [for (final c in columns) c.toJson()],
    'tableSize': tableSize,
    'headColor': headColor,
    'stripes': stripes,
  });

  /// Throws [FormatException] for anything that is not a template.
  static Template decode(String s) {
    try {
      final j = jsonDecode(s) as Map<String, Object?>;
      if (j['v'] != 1) throw const FormatException('version');
      return Template(
        width: TElement._n(j['width'], 210).clamp(40, 500),
        height: TElement._n(j['height'], 297).clamp(60, 1000),
        margin: TElement._n(j['margin'], 10, 40),
        bands: {
          for (final e in (j['bands'] as Map).entries)
            Band.values.byName('${e.key}'): TElement._n(e.value, 0, 250),
        },
        elements: [
          for (final e in j['elements'] as List)
            TElement.fromJson((e as Map).cast()),
        ],
        columns: [
          for (final c in j['columns'] as List? ?? const [])
            TColumn.fromJson((c as Map).cast()),
        ],
        tableSize: TElement._n(j['tableSize'], 9, 24).clamp(4, 24),
        headColor: j['headColor'] as int? ?? 0x1F3A5F,
        stripes: j['stripes'] != false,
      );
    } catch (e) {
      throw const FormatException('الملف ليس قالب طباعة صالحاً');
    }
  }
}

/// The kinds of template whose paper is signed.
const signedKinds = {'فاتورة مبيعات', 'مرتجع مبيعات', 'كشف حساب'};

/// Why paper printed with [t] could not be checked afterwards, or null: the
/// code and its short text must be there, large and dark enough, inside the
/// page and clear of pictures.
String? officialProblem(Template t) {
  final inner = t.width - 2 * t.margin;
  bool inside(TElement e) =>
      !e.hidden &&
      e.x + e.w <= inner + .5 &&
      e.y + e.h <= t.band(e.band) + .5;
  final codes = t.elements.where((e) => e.type == ElementType.qr && !e.hidden);
  if (codes.isEmpty) return 'لا يحوي رمز التحقق (QR)';
  final qr = codes.where(inside).firstOrNull;
  if (qr == null) return 'رمز التحقق (QR) خارج حدود الصفحة';
  if (qr.w < 18 || qr.h < 18) return 'رمز التحقق (QR) أصغر من 18 مم';
  final r = (qr.color >> 16) & 255,
      g = (qr.color >> 8) & 255,
      b = qr.color & 255;
  if (qr.opacity < .9 || .3 * r + .59 * g + .11 * b > 110) {
    return 'رمز التحقق (QR) باهت لا يُقرأ';
  }
  bool covers(TElement e) =>
      e != qr &&
      !e.hidden &&
      e.band == qr.band &&
      (e.type == ElementType.image || (e.fill != null && e.y >= qr.y)) &&
      e.x < qr.x + qr.w &&
      qr.x < e.x + e.w &&
      e.y < qr.y + qr.h &&
      qr.y < e.y + e.h;
  if (t.elements.any(covers)) return 'رمز التحقق (QR) تغطيه صورة أو خلفية';
  if (!t.elements.any(
    (e) => inside(e) && e.text.contains('{{document.code}}'),
  )) {
    return 'لا يحوي نص رمز التحقق';
  }
  const amounts = ['document.footer', 'document.total', 'statement.closing'];
  if (!t.elements.any(
    (e) => inside(e) && amounts.any((k) => e.text.contains('{{$k}}')),
  )) {
    return 'لا يظهر فيه الإجمالي أو أسطر الخاتمة';
  }
  return null;
}

/// [text] with every {{key}} replaced; an unknown or missing key leaves nothing.
String fill(String text, Map<String, String> fields) => text.replaceAllMapped(
  RegExp(r'\{\{\s*([a-z.]+)\s*\}\}'),
  (m) => fields[m[1]] ?? '',
);
