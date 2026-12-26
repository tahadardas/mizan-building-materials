// The ready templates. A user's copy of one is stored; these stay as shipped.
import 'template.dart';

/// The kind of a template that fits every document.
const anyKind = '*';

typedef Builtin = ({String name, String kind, Template Function() build});

TElement _t(
  Band band,
  double x,
  double y,
  double w,
  double h,
  String text, {
  double size = 9,
  bool bold = false,
  String align = 'right',
  int color = 0,
  bool hideIfEmpty = false,
}) => TElement(
  type: ElementType.text,
  band: band,
  x: x,
  y: y,
  w: w,
  h: h,
  text: text,
  size: size,
  bold: bold,
  align: align,
  color: color,
  hideIfEmpty: hideIfEmpty,
);

/// A page [width] × [height] with the usual letterhead, the document's data
/// above the table and its closing lines and signatures below.
Template _page(
  double width,
  double height,
  double margin, {
  List<String> signers = const [],
  bool words = false,
  double size = 9,
}) {
  final inner = width - 2 * margin;
  final roll = width < 100;
  final half = inner / 2;
  const navy = 0x1F3A5F;
  return Template(
    width: width,
    height: height,
    margin: margin,
    tableSize: size,
    bands: {
      Band.header: roll ? 20 : 26,
      Band.body: roll ? 30 : 26,
      Band.summary: (roll ? 70 : 36) + (signers.isEmpty ? 0 : 18),
      Band.footer: roll ? 0 : 8,
    },
    elements: [
      _t(
        Band.header,
        roll ? 0 : half,
        0,
        roll ? inner : half,
        8,
        '{{company.name}}',
        size: size + 5,
        bold: true,
        color: navy,
        align: roll ? 'center' : 'right',
      ),
      _t(
        Band.header,
        roll ? 0 : half,
        8,
        roll ? inner : half,
        5,
        '{{company.address}}',
        size: size - 1,
        hideIfEmpty: true,
        align: roll ? 'center' : 'right',
      ),
      _t(
        Band.header,
        roll ? 0 : half,
        13,
        roll ? inner : half,
        5,
        '{{company.phone}}',
        size: size - 1,
        hideIfEmpty: true,
        align: roll ? 'center' : 'right',
      ),
      _t(
        Band.header,
        roll ? 0 : half,
        17,
        roll ? inner : half,
        4,
        '{{company.tax}}',
        size: size - 2,
        hideIfEmpty: true,
        align: roll ? 'center' : 'right',
      ),
      if (!roll)
        _t(
          Band.header,
          0,
          0,
          45,
          5,
          '{{print.date}}',
          size: size - 1,
          align: 'left',
        ),
      TElement(
        type: ElementType.line,
        band: Band.header,
        y: roll ? 19 : 22,
        w: inner,
        h: .6,
        color: navy,
      ),
      _t(
        Band.body,
        0,
        0,
        inner,
        8,
        '{{document.title}}',
        size: size + 5,
        bold: true,
        align: 'center',
        color: navy,
      ),
      _t(
        Band.body,
        0,
        9,
        inner,
        roll ? 20 : 16,
        '{{document.info}}',
        size: size,
      ),
      // the signature code of what was issued, with its short form under it
      TElement(
        type: ElementType.qr,
        band: Band.summary,
        x: roll ? (inner - 30) / 2 : 0,
        y: roll ? 34 : 2,
        w: roll ? 30 : 28,
        h: roll ? 30 : 28,
      ),
      _t(
        Band.summary,
        0,
        roll ? 65 : 31,
        roll ? inner : 60,
        5,
        '{{document.code}}',
        size: size - 2,
        align: roll ? 'center' : 'left',
        hideIfEmpty: true,
      ),
      _t(
        Band.summary,
        roll ? 0 : 32,
        2,
        roll ? inner : inner - 32,
        roll ? 16 : 10,
        '{{document.footer}}',
        size: size + 1,
        hideIfEmpty: true,
      ),
      if (words)
        _t(
          Band.summary,
          roll ? 0 : 32,
          roll ? 19 : 13,
          roll ? inner : inner - 32,
          8,
          '{{document.words}}',
          size: size,
          hideIfEmpty: true,
        ),
      for (var i = 0; i < signers.length; i++)
        TElement(
          type: ElementType.signature,
          band: Band.summary,
          x: inner - (i + 1) * inner / signers.length + 4,
          y: roll ? 72 : 38,
          w: inner / signers.length - 8,
          h: 12,
          text: signers[i],
          size: size - 1,
          align: 'center',
        ),
      if (!roll)
        _t(
          Band.footer,
          0,
          2,
          inner,
          5,
          'صفحة {{page}} من {{pages}}',
          size: size - 1,
          align: 'center',
        ),
    ],
  );
}

final builtinTemplates = <Builtin>[
  (name: 'A4 قياسي', kind: anyKind, build: () => _page(210, 297, 10)),
  (name: 'A5', kind: anyKind, build: () => _page(148, 210, 7, size: 8)),
  (name: 'حراري 80 مم', kind: anyKind, build: () => _page(80, 297, 3, size: 7)),
  (
    name: 'سند قبض',
    kind: 'سند قبض',
    build: () => _page(
      210,
      148,
      8,
      words: true,
      signers: ['الدافع', 'أمين الصندوق', 'المدير'],
    ),
  ),
  (
    name: 'سند دفع',
    kind: 'سند دفع',
    build: () => _page(
      210,
      148,
      8,
      words: true,
      signers: ['المستلم', 'أمين الصندوق', 'المدير'],
    ),
  ),
  (name: 'كشف حساب مختصر', kind: 'كشف حساب', build: () => _page(210, 297, 10)),
  (
    name: 'كشف حساب تفصيلي',
    kind: 'كشف حساب',
    build: () => _page(210, 297, 7, size: 8, signers: ['المحاسب', 'الزبون']),
  ),
  (
    name: 'إذن تسليم',
    kind: 'إذن تسليم',
    build: () => _page(148, 210, 8, size: 8, signers: ['المستلم', 'السائق']),
  ),
  (
    name: 'فاتورة تأجير',
    kind: anyKind,
    build: () => _page(148, 210, 8, size: 8, signers: ['المستأجر', 'المركز']),
  ),
];
