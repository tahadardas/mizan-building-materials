
import '../money_ink.dart';import '../permissions/permissions.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'print_settings.dart';
import 'template.dart';

part 'template_pdf.dart';

/// What a column holds; export decides by this, never by how a cell looks.
enum ColType { text, identifier, phone, date, number }

/// What makes a document one that can be signed. [number] may be empty for the
/// next one of its type; [body] is what the signature covers, null to read it
/// from the books.
typedef DocSeal = ({
  String type,
  String ref,
  String number,
  int year,
  Map<String, Object?>? body,
});

/// Tabular document used for printing / PDF / Excel (invoices, statements, reports).
class TableDoc {
  TableDoc({
    required this.title,
    this.subtitle = '',
    this.info = const [],
    required this.headers,
    required this.rows,
    this.totals,
    this.footer = const [],
    this.numeric = const {},
    this.landscape = false,
    this.module,
    this.needs = const {},
    this.types = const {},
    this.strong = const {},
    this.signatures = const [],
    this.fields = const {},
    this.seal,
    this.screenColors = false,
  });

  final DocSeal? seal;

  /// Headed in the program's black, as on screen.
  final bool screenColors;

  TableDoc withFields(Map<String, String> extra) => TableDoc(
    title: title,
    subtitle: subtitle,
    info: info,
    headers: headers,
    rows: rows,
    totals: totals,
    footer: footer,
    numeric: numeric,
    landscape: landscape,
    module: module,
    needs: needs,
    types: types,
    strong: strong,
    signatures: signatures,
    fields: {...fields, ...extra},
    seal: seal,
    screenColors: screenColors,
  );

  /// Named values of this document for a print template.
  final Map<String, String> fields;

  /// Who signs the printed page, e.g. the receiver and the accountant.
  final List<String> signatures;

  /// Rows that are a previous balance or a total: printed bold and shaded.
  final Set<int> strong;

  /// Columns whose kind the heading does not already say.
  final Map<int, ColType> types;

  ColType typeOf(int i) {
    final set = types[i];
    if (set != null) return set;
    if (numeric.contains(i)) return ColType.number;
    final h = i < headers.length ? headers[i] : '';
    if (h.contains('تاريخ')) return ColType.date;
    if (h.contains('هاتف')) return ColType.phone;
    if (RegExp('رقم|رمز|كود|باركود|#').hasMatch(h)) return ColType.identifier;
    return ColType.text;
  }

  final String title, subtitle;
  final List<String> info; // header lines (center name, party, period ...)
  final List<String> headers;
  final List<List<String>> rows;
  final List<String>? totals;
  final List<String> footer;
  final Set<int> numeric; // column indexes right-aligned LTR
  final bool landscape;

  /// Access scope of the data inside: print/export need `module:print|export`
  /// plus every right in [needs] (view, cost.view, profit.view), re-checked at
  /// execution time by [ExportService.authorizer].
  final String? module;
  final Set<String> needs;
}

/// The kind of a document, from its title without its number or name: print
/// choices are remembered for each.
String printKind(TableDoc d) => d.title
    .split(RegExp(r'[:#0-9]| - '))
    .first
    .replaceFirst(RegExp(r'\s*رقم\s*$'), '')
    .trim();

/// The center's name, phone and address, at the head of every file.
typedef Letterhead = ({String name, String phone, String address});

const Letterhead _noHead = (name: '', phone: '', address: '');

const _navy = PdfColor.fromInt(0xFF1F3A5F);
const _black = PdfColor.fromInt(0xFF18181B);
const _muted = PdfColor.fromInt(0xFF5F6B7A);
const _line = PdfColor.fromInt(0xFFC9D2DD);
const _band = PdfColor.fromInt(0xFFF4F7FA);
const _strong = PdfColor.fromInt(0xFFFFF3D6);
const _total = PdfColor.fromInt(0xFFDCE6F2);

String _stamp() =>
    DateTime.now().toIso8601String().substring(0, 16).replaceFirst('T', '  ');

Uint8List? _font;
Future<Uint8List> _loadFont() async => _font ??= (await rootBundle.load(
  'assets/fonts/Cairo.ttf',
)).buffer.asUint8List();

/// Numbers with a sign or inner separators (-1,250 or 2026-125) are split and
/// mirrored by the right-to-left layout, and the font has no direction marks:
/// each one is laid out as its own left-to-right piece inside the line.
final _ltrRun = RegExp(
  r'(?<![A-Za-z0-9-])-?\d+(?:[,.]\d+)*(?:[-–]\d+)+|(?<![A-Za-z0-9])-\d+(?:[,.]\d+)*',
);

pw.Widget _pdfText(
  String t, {
  pw.TextDirection direction = pw.TextDirection.rtl,
  pw.TextAlign? align,
  pw.TextStyle? style,
}) {
  t = t.replaceAll(RegExp('[\u2066-\u2069]'), '');
  if (direction != pw.TextDirection.rtl ||
      !RegExp(r'[؀-ۿ]').hasMatch(t) ||
      !_ltrRun.hasMatch(t)) {
    return pw.Text(t, textDirection: direction, textAlign: align, style: style);
  }
  final spans = <pw.InlineSpan>[];
  var from = 0;
  for (final m in _ltrRun.allMatches(t)) {
    if (m.start > from) {
      spans.add(pw.TextSpan(text: t.substring(from, m.start)));
    }
    spans.add(
      pw.WidgetSpan(
        // sit on the same line as the surrounding words
        baseline: -(style?.fontSize ?? 12) * .62,
        child: pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 2),
          child: pw.Text(
            m[0]!,
            textDirection: pw.TextDirection.ltr,
            style: style,
          ),
        ),
      ),
    );
    from = m.end;
  }
  if (from < t.length) spans.add(pw.TextSpan(text: t.substring(from)));
  return pw.RichText(
    textDirection: direction,
    textAlign: align,
    text: pw.TextSpan(style: style, children: spans),
  );
}

/// The font has one weight only, so bold text is also outlined in its own
/// colour: style it with [_heavy] and wrap it in [_Outline].
pw.TextStyle _heavy(pw.TextStyle s) =>
    s.copyWith(renderingMode: PdfTextRenderingMode.fillAndStroke);

class _Outline extends pw.SingleChildWidget {
  _Outline(this.color, pw.Widget child) : super(child: child);
  final PdfColor color;

  @override
  void paint(pw.Context context) {
    super.paint(context);
    context.canvas
      ..saveContext()
      ..setStrokeColor(color)
      ..setLineWidth(.25);
    paintChild(context);
    context.canvas.restoreContext();
  }
}

/// Bold text, laid word by word: with the outline, and in right-to-left text,
/// the package's own spaces close up.
pw.Widget _boldText(
  String t,
  pw.TextStyle style, {
  pw.WrapAlignment align = pw.WrapAlignment.start,
}) {
  final words = t
      .replaceAll(RegExp('[\u2066-\u2069]'), '')
      .split(' ')
      .where((w) => w.isNotEmpty);
  final arabic = RegExp(r'[\u0600-\u06FF]');
  return _Outline(
    style.color ?? PdfColors.black,
    pw.Wrap(
      alignment: align,
      // some Arabic words draw past their measured width: give them room
      spacing: (style.fontSize ?? 9) * .4,
      children: [
        for (final w in words)
          pw.Text(
            w,
            textDirection: arabic.hasMatch(w)
                ? pw.TextDirection.rtl
                : pw.TextDirection.ltr,
            style: _heavy(style),
          ),
      ],
    ),
  );
}

/// Relative width of a column: its longest text, within sensible limits.
double _weight(TableDoc d, int i) {
  var w = d.headers[i].length;
  for (final row in d.rows.take(200)) {
    if (i < row.length && row[i].length > w) w = row[i].length;
  }
  if (d.totals != null && i < d.totals!.length && d.totals![i].length > w) {
    w = d.totals![i].length;
  }
  // figures and dates must not wrap
  final date = RegExp(r'^\W?\d{4}-\d{2}-\d{2}\W?$');
  if (d.rows.any((r) => i < r.length && date.hasMatch(r[i])) && w < 15) {
    w = 15;
  }
  final min = d.typeOf(i) == ColType.text ? 6 : 9;
  return w.clamp(w <= 3 ? 3 : min, 32).toDouble();
}

Future<Uint8List> _buildPdf((Uint8List, TableDoc, Letterhead, String) a) async {
  final font = pw.Font.ttf(a.$1.buffer.asByteData());
  final d = a.$2;
  final head = a.$3;
  final set = PrintSettings.decode(a.$4);
  // black and white keeps each colour's lightness
  PdfColor tone(PdfColor c) {
    if (!set.grayscale) return c;
    final l = .3 * c.red + .59 * c.green + .11 * c.blue;
    return PdfColor(l, l, l);
  }

  final navy = tone(d.screenColors ? _black : _navy),
      muted = tone(_muted),
      rule = tone(_line),
      band = tone(_band),
      strong = tone(_strong),
      total = tone(_total);
  final format = set.format(wide: d.landscape);
  // narrow paper needs smaller letters
  final mm = format.width / PdfPageFormat.mm;
  final size = mm < 70 ? 6.0 : (mm < 100 ? 7.0 : (mm < 160 ? 8.0 : 9.0));
  final doc = pw.Document(title: d.title, author: head.name);
  final base = pw.TextStyle(font: font, fontSize: size);
  final small = base.copyWith(fontSize: size - 1, color: muted);
  final printed = _stamp();
  final n = d.headers.length;
  // RTL: first column must appear at the right => reverse physical order.
  List<T> rtl<T>(List<T> l) => l.reversed.toList();

  PdfColor inkOf(String t, int col) {
    final ink = col < d.headers.length ? moneyInk(d.headers[col], t) : null;
    return ink == null ? PdfColors.black : PdfColor.fromInt(0xFF000000 | ink);
  }

  pw.Widget cell(String t, int col, {bool bold = false, bool header = false}) =>
      pw.Padding(
        padding: pw.EdgeInsets.symmetric(
          horizontal: size < 8 ? 2 : 6,
          vertical: 1.8,
        ),
        child: bold || header
            ? _boldText(
                t,
                base.copyWith(
                  color: header ? PdfColors.white : inkOf(t, col),
                ),
                align: header
                    ? pw.WrapAlignment.center
                    : (d.numeric.contains(col)
                          ? pw.WrapAlignment.end
                          : pw.WrapAlignment.start),
              )
            : _pdfText(
                t,
                direction: d.numeric.contains(col)
                    ? pw.TextDirection.ltr
                    : pw.TextDirection.rtl,
                align: d.numeric.contains(col)
                    ? pw.TextAlign.left
                    : pw.TextAlign.right,
                style: base.copyWith(color: inkOf(t, col)),
              ),
      );
  List<pw.Widget> rowCells(
    List<String> r, {
    bool bold = false,
    bool header = false,
  }) => rtl([
    for (var i = 0; i < n; i++)
      cell(i < r.length ? r[i] : '', i, bold: bold, header: header),
  ]);
  pw.Widget right(String t, pw.TextStyle style) => pw.Align(
    alignment: pw.Alignment.centerRight,
    child: _pdfText(t, style: style),
  );
  pw.Widget box(List<String> lines, pw.TextStyle style) => pw.Container(
    width: double.infinity,
    padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: pw.BoxDecoration(
      color: band,
      border: pw.Border.all(color: rule, width: .6),
      borderRadius: pw.BorderRadius.circular(3),
    ),
    child: pw.Column(children: [for (final l in lines) right(l, style)]),
  );

  // the center's name at the right, the printing date at the left
  pw.Widget letterhead() => pw.Column(
    children: [
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              if (head.name.isNotEmpty)
                pw.SizedBox(
                  width: format.availableWidth * .7,
                  child: _boldText(
                    head.name,
                    base.copyWith(fontSize: size + 6, color: navy),
                  ),
                ),
              if (head.address.isNotEmpty) _pdfText(head.address, style: small),
              if (head.phone.isNotEmpty) pw.Text(head.phone, style: small),
            ],
          ),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'تاريخ الطباعة',
                style: small,
                textDirection: pw.TextDirection.rtl,
              ),
              pw.Text(printed, style: small),
            ],
          ),
        ],
      ),
      pw.SizedBox(height: 5),
      pw.Container(height: 1.6, color: navy),
      pw.SizedBox(height: 8),
    ],
  );

  doc.addPage(
    pw.MultiPage(
      maxPages: 500,
      pageTheme: pw.PageTheme(
        pageFormat: format,
        textDirection: pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(base: font),
      ),
      header: (_) => letterhead(),
      build: (_) => [
        pw.SizedBox(
          width: double.infinity,
          child: _boldText(
            d.title,
            base.copyWith(fontSize: size + 6, color: navy),
            align: pw.WrapAlignment.center,
          ),
        ),
        if (d.subtitle.isNotEmpty && d.subtitle != head.name)
          pw.Center(child: _pdfText(d.subtitle, style: small)),
        pw.SizedBox(height: 8),
        if (d.info.isNotEmpty) ...[box(d.info, base), pw.SizedBox(height: 8)],
        pw.Table(
          border: pw.TableBorder(
            top: pw.BorderSide(color: navy, width: .8),
            bottom: pw.BorderSide(color: navy, width: .8),
            left: pw.BorderSide(color: rule, width: .5),
            right: pw.BorderSide(color: rule, width: .5),
            horizontalInside: pw.BorderSide(color: rule, width: .5),
            verticalInside: pw.BorderSide(color: rule, width: .5),
          ),
          // by content: a wide name column, narrow numbers; index is physical
          // (the columns are mirrored for right-to-left)
          columnWidths: {
            for (var i = 0; i < n; i++)
              n - 1 - i: pw.FlexColumnWidth(_weight(d, i)),
          },
          children: [
            pw.TableRow(
              repeat: true, // column titles on every page
              decoration: pw.BoxDecoration(color: navy),
              children: rowCells(d.headers, bold: true, header: true),
            ),
            for (var i = 0; i < d.rows.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: d.strong.contains(i)
                      ? strong
                      : (i.isOdd ? band : PdfColors.white),
                ),
                children: rowCells(d.rows[i], bold: d.strong.contains(i)),
              ),
            if (d.totals != null)
              pw.TableRow(
                decoration: pw.BoxDecoration(color: total),
                children: rowCells(d.totals!, bold: true),
              ),
          ],
        ),
        if (d.footer.isNotEmpty) ...[
          pw.SizedBox(height: 10),
          box(d.footer, base.copyWith(fontSize: size + 1)),
        ],
        if ((d.fields['document.qr'] ?? '').isNotEmpty ||
            (d.fields['document.code'] ?? '').isNotEmpty) ...[
          pw.SizedBox(height: 10),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.end,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              _pdfText(d.fields['document.code'] ?? '', style: small),
              if ((d.fields['document.qr'] ?? '').isNotEmpty) ...[
                pw.SizedBox(width: 10),
                pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: d.fields['document.qr']!,
                  drawText: false,
                  width: 30 * PdfPageFormat.mm,
                  height: 30 * PdfPageFormat.mm,
                ),
              ],
            ],
          ),
        ],
        if (d.signatures.isNotEmpty) ...[
          pw.SizedBox(height: 36),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
            children: rtl([
              for (final who in d.signatures)
                pw.Column(
                  children: [
                    pw.Container(width: 120, height: .6, color: muted),
                    pw.SizedBox(height: 3),
                    _pdfText(who, style: small),
                  ],
                ),
            ]),
          ),
        ],
      ],
      footer: (c) => pw.Column(
        children: [
          pw.SizedBox(height: 6),
          pw.Container(height: .6, color: rule),
          pw.SizedBox(height: 3),
          pw.Center(
            child: pw.Text(
              'صفحة ${c.pageNumber} من ${c.pagesCount}',
              textDirection: pw.TextDirection.rtl,
              style: small,
            ),
          ),
        ],
      ),
    ),
  );
  return doc.save();
}

xl.CellValue _xlsxValue(String text, ColType type) {
  final date = type == ColType.date
      ? RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(text)
      : null;
  if (date != null) {
    return xl.DateCellValue(
      year: int.parse(date[1]!),
      month: int.parse(date[2]!),
      day: int.parse(date[3]!),
    );
  }
  final raw = text.replaceAll(',', '').replaceAll('\u2212', '-').trim();
  // beyond 15 digits Excel would silently round: keep the exact text
  if (type == ColType.number &&
      RegExp(r'^-?\d+(\.\d+)?$').hasMatch(raw) &&
      raw.replaceAll(RegExp(r'[-.]'), '').length <= 15) {
    return xl.DoubleCellValue(double.parse(raw));
  }
  return xl.TextCellValue(text);
}

const _xNavy = '#1F3A5F';
const _xBand = '#F4F7FA';
const _xStrong = '#FFF3D6';
const _xTotal = '#DCE6F2';

/// Digits after the point that the column's figures need (0, 2 or 3).
int _decimals(TableDoc d, int c) {
  var most = 0;
  for (final row in [...d.rows, ?d.totals]) {
    if (c >= row.length) continue;
    final dot = row[c].lastIndexOf('.');
    if (dot < 0) continue;
    final n = row[c].length - dot - 1;
    if (n > most && n <= 6) most = n;
  }
  return most == 0 ? 0 : (most < 2 ? 2 : most);
}

Uint8List _buildXlsx((TableDoc, Letterhead) a) {
  final d = a.$1, head = a.$2;
  final ex = xl.Excel.createExcel();
  final sheet = ex[ex.getDefaultSheet()!];
  sheet.isRTL = true;
  final cols = d.headers.length;
  var r = 0;
  xl.ExcelColor hex(String h) => xl.ExcelColor.fromHexString(h);
  xl.Border thin([String color = '#C9D2DD']) =>
      xl.Border(borderStyle: xl.BorderStyle.Thin, borderColorHex: hex(color));
  xl.CellIndex at(int c, int row) =>
      xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: row);

  // one line across the whole table
  void banner(
    String text, {
    int size = 11,
    bool bold = false,
    String color = '#000000',
    String? fill,
    bool centre = true,
    double? height,
  }) {
    final style = xl.CellStyle(
      bold: bold,
      fontSize: size,
      fontColorHex: hex(color),
      backgroundColorHex: fill == null ? xl.ExcelColor.none : hex(fill),
      horizontalAlign: centre
          ? xl.HorizontalAlign.Center
          : xl.HorizontalAlign.Right,
      verticalAlign: xl.VerticalAlign.Center,
    );
    sheet.cell(at(0, r))
      ..value = xl.TextCellValue(text)
      ..cellStyle = style;
    if (cols > 1) {
      sheet.merge(at(0, r), at(cols - 1, r));
      for (var c = 1; c < cols; c++) {
        sheet.cell(at(c, r)).cellStyle = style;
      }
    }
    if (height != null) sheet.setRowHeight(r, height);
    r++;
  }

  // the cell TYPE depends on the column and the content, never on the styling:
  // totals must stay numbers; phones and codes stay text with their zeros
  final formats = [
    for (var c = 0; c < cols; c++)
      switch (_decimals(d, c)) {
        0 => '#,##0',
        final n => '#,##0.${'0' * n}',
      },
  ];
  void line(List<String> row, {String? fill, bool bold = false}) {
    for (var c = 0; c < cols; c++) {
      final text = c < row.length ? row[c] : '';
      final value = _xlsxValue(text, d.typeOf(c));
      final numberFormat = switch (value) {
        xl.DoubleCellValue() => xl.CustomNumericNumFormat(
          formatCode: formats[c],
        ),
        xl.DateCellValue() => const xl.CustomDateTimeNumFormat(
          formatCode: 'yyyy-mm-dd',
        ),
        _ => xl.NumFormat.standard_0,
      };
      sheet.cell(at(c, r))
        ..value = value
        ..cellStyle = xl.CellStyle(
          bold: bold,
          fontSize: 11,
          fontColorHex: switch (c < d.headers.length
              ? moneyInk(d.headers[c], text)
              : null) {
            final int ink => hex('#${ink.toRadixString(16).padLeft(6, '0')}'),
            null => xl.ExcelColor.black,
          },
          backgroundColorHex: fill == null ? xl.ExcelColor.none : hex(fill),
          horizontalAlign: d.numeric.contains(c)
              ? xl.HorizontalAlign.Left
              : xl.HorizontalAlign.Right,
          verticalAlign: xl.VerticalAlign.Center,
          leftBorder: thin(),
          rightBorder: thin(),
          topBorder: thin(),
          bottomBorder: thin(),
          numberFormat: numberFormat,
        );
    }
    sheet.setRowHeight(r, 19);
    r++;
  }

  if (head.name.isNotEmpty) {
    banner(
      head.name,
      size: 17,
      bold: true,
      color: '#FFFFFF',
      fill: _xNavy,
      height: 30,
    );
  }
  final contact = [
    head.address,
    if (head.phone.isNotEmpty) '\u200E${head.phone}',
  ].where((x) => x.isNotEmpty).join('   •   ');
  if (contact.isNotEmpty) banner(contact, size: 10, color: '#5F6B7A');
  banner(d.title, size: 14, bold: true, color: _xNavy, height: 26);
  if (d.subtitle.isNotEmpty && d.subtitle != head.name) {
    banner(d.subtitle, size: 10, color: '#5F6B7A');
  }
  for (final l in d.info) {
    banner(l, centre: false, fill: _xBand);
  }
  r++;
  final headerRow = r;
  for (var c = 0; c < cols; c++) {
    sheet.cell(at(c, r))
      ..value = xl.TextCellValue(d.headers[c])
      ..cellStyle = xl.CellStyle(
        bold: true,
        fontSize: 11,
        fontColorHex: hex('#FFFFFF'),
        backgroundColorHex: hex(_xNavy),
        horizontalAlign: xl.HorizontalAlign.Center,
        verticalAlign: xl.VerticalAlign.Center,
        leftBorder: thin(_xNavy),
        rightBorder: thin(_xNavy),
        topBorder: thin(_xNavy),
        bottomBorder: thin(_xNavy),
      );
  }
  sheet.setRowHeight(r, 24);
  r++;
  for (var i = 0; i < d.rows.length; i++) {
    final strong = d.strong.contains(i);
    line(
      d.rows[i],
      bold: strong,
      fill: strong ? _xStrong : (i.isOdd ? _xBand : null),
    );
  }
  final lastRow = r - 1;
  if (d.totals != null) line(d.totals!, bold: true, fill: _xTotal);
  if (d.footer.isNotEmpty) r++;
  for (final l in d.footer) {
    banner(l, centre: false, bold: true);
  }
  for (var c = 0; c < cols; c++) {
    var w = d.headers[c].length;
    for (final row in [...d.rows, ?d.totals]) {
      if (c < row.length && row[c].length > w) w = row[c].length;
    }
    sheet.setColumnWidth(c, (w * 1.15 + 4).clamp(10, 55).toDouble());
  }
  return _finishSheet(
    Uint8List.fromList(ex.encode()!),
    headerRow: headerRow,
    lastRow: lastRow,
    cols: cols,
    landscape: d.landscape || cols > 6,
  );
}

/// What the excel package cannot say: frozen column titles, a filter on them
/// and a page set up to print on A4, fitted to its width.
Uint8List _finishSheet(
  Uint8List bytes, {
  required int headerRow,
  required int lastRow,
  required int cols,
  required bool landscape,
}) {
  final source = ZipDecoder().decodeBytes(bytes);
  final out = Archive();
  for (final f in source.files) {
    if (!f.name.startsWith('xl/worksheets/sheet')) {
      out.addFile(f);
      continue;
    }
    var x = utf8.decode(f.content as List<int>);
    var last = '';
    for (var n = cols - 1; n >= 0; n = n ~/ 26 - 1) {
      last = '${String.fromCharCode(65 + n % 26)}$last';
    }
    final top = headerRow + 1; // Excel counts rows from 1
    final view =
        '<sheetViews><sheetView workbookViewId="0" rightToLeft="1" showGridLines="0">'
        '<pane ySplit="$top" topLeftCell="A${top + 1}" activePane="bottomLeft" state="frozen"/>'
        '</sheetView></sheetViews>';
    x = x
        .replaceAll(RegExp(r'<sheetPr\b[^>]*/>|<sheetPr\b.*?</sheetPr>'), '')
        .replaceAll(RegExp(r'<pageMargins\b[^>]*/>|<pageSetup\b[^>]*/>'), '');
    final views = RegExp(r'<sheetViews>.*?</sheetViews>', dotAll: true);
    x = views.hasMatch(x)
        ? x.replaceFirst(views, view)
        : x.replaceFirst(
            RegExp(r'<sheetFormatPr|<cols|<sheetData'),
            '$view${RegExp(r'<sheetFormatPr|<cols|<sheetData').firstMatch(x)![0]}',
          );
    x = x.replaceFirstMapped(
      RegExp(r'<worksheet\b[^>]*>'),
      (m) => '${m[0]}<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>',
    );
    if (lastRow > headerRow) {
      x = x.replaceFirstMapped(
        RegExp(r'</sheetData>|<sheetData\s*/>'),
        (m) => '${m[0]}<autoFilter ref="A$top:$last${lastRow + 1}"/>',
      );
    }
    final page =
        '<pageMargins left="0.4" right="0.4" top="0.5" bottom="0.5" header="0.3" footer="0.3"/>'
        '<pageSetup paperSize="9" orientation="${landscape ? 'landscape' : 'portrait'}" fitToWidth="1" fitToHeight="0"/>';
    // the page setup stands after the merged cells and before any drawing
    final after = RegExp(r'<headerFooter|<drawing|<legacyDrawing|</worksheet>');
    x = x.replaceFirstMapped(after, (m) => '$page${m[0]}');
    final data = utf8.encode(x);
    out.addFile(ArchiveFile(f.name, data.length, data));
  }
  return Uint8List.fromList(ZipEncoder().encode(out)!);
}

/// What became of a print job. [success] means the printer or the system dialog
/// took it, not that paper came out.
enum PrintStatus { success, cancelled, failed, partial, unavailable }

typedef PrintResult = ({PrintStatus status, String message});

extension PrintResultOk on PrintResult {
  bool get ok => status == PrintStatus.success;
}

/// What a posted document says until it could be signed.
const pendingSeal = 'مرحّلة — بانتظار التوثيق';

class ExportService {
  /// The two ways a job leaves the program; replaced in tests.
  static Future<bool> Function(Uint8List bytes, String name) systemJob =
      (bytes, name) async =>
          Printing.layoutPdf(onLayout: (_) async => bytes, name: name);
  static Future<bool> Function(
    Printer printer,
    Uint8List bytes,
    String name,
    PdfPageFormat format,
  )
  directJob = (printer, bytes, name, format) async => Printing.directPrintPdf(
    printer: printer,
    onLayout: (_) async => bytes,
    name: name,
    format: format,
  );

  /// Heavy encoding runs in a background isolate so the UI never freezes.
  /// The template [d] prints with: [chosen] by id, else the default of its
  /// kind; null prints the built-in layout. Wired by Services.
  static Future<PrintTemplate?> Function(TableDoc d, int? chosen)? templateFor;

  /// Wired by Services: signs a document and records that one was printed.
  static Future<Map<String, String>> Function(DocSeal s)? sealer;
  static Future<void> Function(DocSeal s)? printLog;

  static Future<void> _logPrint(TableDoc d, bool sent) async {
    if (!sent || d.seal == null) return;
    try {
      await printLog?.call(d.seal!);
    } catch (_) {
      // the paper has left: a count that could not be kept is no print failure
    }
  }

  static Future<Uint8List> pdf(
    TableDoc d, [
    PrintSettings? settings,
    PrintTemplate? unsaved,
  ]) async {
    // the isolate takes the settings as text
    if (d.seal != null && sealer != null && unsaved == null) {
      // a paper that could not be signed says so; it never claims otherwise
      Map<String, String> signed;
      try {
        signed = await sealer!(d.seal!);
      } catch (_) {
        signed = const {'document.code': pendingSeal};
      }
      final unsigned = (signed['document.qr'] ?? '').isEmpty;
      d = d.withFields({
        ...signed,
        if (unsigned && signed.isNotEmpty)
          'document.mark': signed['document.code'] ?? pendingSeal,
      });
    }
    final options = (settings ?? PrintSettings()).encode();
    final template = unsaved ?? await templateFor?.call(d, settings?.template);
    // a template that cannot carry the code never passes for the official one
    if (d.seal != null &&
        template != null &&
        unsaved == null &&
        officialProblem(Template.decode(template.json)) != null) {
      d = d.withFields(const {
        'document.mark': 'نسخة غير رسمية: لا يمكن التحقق منها',
      });
    }
    final font = await _loadFont();
    final head = await _head();
    return Isolate.run(
      () => template == null
          ? _buildPdf((font, d, head, options))
          : _buildTemplate((
              font,
              d,
              head,
              options,
              template.json,
              template.assets,
            )),
    );
  }

  /// Wired by Services: the center's name, phone and address.
  static Future<Letterhead> Function()? letterhead;

  static Future<Letterhead> _head() async =>
      await letterhead?.call() ?? _noHead;

  static Future<Uint8List> xlsx(TableDoc d) async {
    final head = await _head();
    return Isolate.run(() => _buildXlsx((d, head)));
  }

  /// Wired by Services: validates the live session and the document's rights.
  static Future<void> Function(TableDoc d, String action)? authorizer;

  static Future<void> _auth(TableDoc d, String action) async {
    final a = authorizer;
    // not wired means nothing is allowed, never everything
    if (a == null) throw PermissionDenied('${d.module ?? 'reports'}:export');
    await a(d, action);
  }

  /// Copy of document data to the clipboard (same right as export).
  static Future<String> copyText(TableDoc d) async {
    await _auth(d, 'copy');
    return [
      d.headers.join('\t'),
      for (final r in d.rows) r.join('\t'),
    ].join('\n').replaceAll(RegExp('[\u2066-\u2069]'), '');
  }

  /// False when the print dialog was cancelled or the job was refused.
  /// Where print choices are kept; wired by Services.
  static Future<String> Function(String key)? loadSettings;
  static Future<void> Function(String key, String value)? saveSettings;

  static Future<PrintSettings> settingsFor(TableDoc d) async =>
      PrintSettings.decode(
        await loadSettings?.call('print:${printKind(d)}') ?? '',
      );

  static Future<void> remember(TableDoc d, PrintSettings s) async =>
      saveSettings?.call('print:${printKind(d)}', s.encode());

  static PrintResult _failed(Object e) => (
    status: PrintStatus.failed,
    message:
        'تعذرت الطباعة: $e. لم يتغير شيء في الدفاتر، ويمكنك إعادة الطباعة.',
  );

  /// Through the system's print dialog. Printing only reads: it posts nothing.
  static Future<PrintResult> print(
    TableDoc d, [
    PrintSettings? settings,
  ]) async {
    await _auth(d, 'print');
    final bool sent;
    try {
      final bytes = await pdf(d, settings ?? await settingsFor(d));
      sent = await systemJob(bytes, d.title);
    } catch (e) {
      return _failed(e);
    }
    await _logPrint(d, sent);
    return sent
        ? (status: PrintStatus.success, message: 'أُرسلت الوثيقة إلى الطباعة')
        : (status: PrintStatus.cancelled, message: 'أُلغيت الطباعة');
  }

  static Future<List<Printer>> printers() => Printing.listPrinters();

  /// Sends [d] to [printer] as set.
  static Future<PrintResult> printDirect(
    TableDoc d,
    PrintSettings settings,
    Printer printer,
  ) async {
    await _auth(d, 'print');
    if (!printer.isAvailable) {
      return (
        status: PrintStatus.unavailable,
        message: 'الطابعة ${printer.name} غير متاحة: اختر غيرها وأعد الطباعة.',
      );
    }
    var sent = 0;
    Object? error;
    try {
      var bytes = await pdf(d, settings);
      if (settings.pages.trim().isNotEmpty) {
        bytes = await _onlyPages(bytes, settings);
      }
      while (sent < settings.copies) {
        final ok = await directJob(
          printer,
          bytes,
          d.title,
          settings.format(wide: d.landscape),
        );
        if (!ok) break;
        sent++;
      }
    } catch (e) {
      error = e;
    }
    await _logPrint(d, sent > 0);
    if (sent == settings.copies && error == null) {
      return (
        status: PrintStatus.success,
        message: 'أُرسلت إلى ${printer.name}',
      );
    }
    if (sent > 0) {
      return (
        status: PrintStatus.partial,
        message:
            'أُرسلت $sent من ${settings.copies} نسخ ثم توقفت الطباعة. راجع الطابعة قبل إعادة طباعة الباقي.',
      );
    }
    return _failed(error ?? 'رفضت الطابعة ${printer.name} المهمة');
  }

  /// The chosen pages, redrawn at printing resolution.
  static Future<Uint8List> _onlyPages(Uint8List bytes, PrintSettings s) async {
    final drawn = await Printing.raster(bytes, dpi: 200).toList();
    final wanted = s.selected(drawn.length);
    if (wanted == null || wanted.isEmpty) {
      throw const FormatException('نطاق الصفحات غير صالح: مثل 1-3 أو 2');
    }
    final out = pw.Document();
    for (final i in wanted) {
      final page = drawn[i];
      final image = pw.MemoryImage(await page.toPng());
      out.addPage(
        pw.Page(
          pageFormat: PdfPageFormat(
            page.width * 72 / 200,
            page.height * 72 / 200,
          ),
          build: (_) => pw.Image(image),
        ),
      );
    }
    return out.save();
  }

  static Future<String?> savePdf(TableDoc d, String fileName) async {
    await _auth(d, 'export');
    final bytes = await pdf(d, await settingsFor(d));
    return _save(bytes, fileName, 'pdf');
  }

  static Future<String?> saveXlsx(TableDoc d, String fileName) async {
    await _auth(d, 'export');
    final bytes = await xlsx(d);
    return _save(bytes, fileName, 'xlsx');
  }

  /// A workbook filled elsewhere (the ministry's form), under [d]'s rights.
  static Future<String?> saveFilled(
    TableDoc d,
    Uint8List bytes,
    String fileName,
  ) async {
    await _auth(d, 'export');
    return _save(bytes, fileName, 'xlsx');
  }

  static String _safeName(String n) =>
      n.replaceAll(RegExp(r'[<>:"/|?*]'), '-').replaceAll(r'\', '-').trim();

  static Future<String?> _save(Uint8List bytes, String name, String ext) async {
    final uri = await FilePicker.saveFile(
      dialogTitle: 'حفظ الملف',
      fileName: '${_safeName(name)}.$ext',
      type: FileType.custom,
      allowedExtensions: [ext],
      bytes: bytes,
    );
    if (uri == null) return null;
    final f = File.fromUri(uri);
    if (!await f.exists() || await f.length() == 0) await f.writeAsBytes(bytes);
    return f.path;
  }
}
