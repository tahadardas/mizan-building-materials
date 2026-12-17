import '../permissions/permissions.dart';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

/// What a column holds; export decides by this, never by how a cell looks.
enum ColType { text, identifier, phone, date, number }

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
  });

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
  final min = d.typeOf(i) == ColType.text ? 6 : 9;
  return w.clamp(w <= 3 ? 3 : min, 32).toDouble();
}

Future<Uint8List> _buildPdf((Uint8List, TableDoc) a) async {
  final font = pw.Font.ttf(a.$1.buffer.asByteData());
  final d = a.$2;
  final doc = pw.Document();
  final base = pw.TextStyle(font: font, fontSize: 9);
  pw.Widget cell(
    String t,
    int col, {
    bool bold = false,
    bool head = false,
    PdfColor? color,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
    child: _pdfText(
      t,
      direction: d.numeric.contains(col) && !head
          ? pw.TextDirection.ltr
          : pw.TextDirection.rtl,
      align: d.numeric.contains(col) ? pw.TextAlign.left : pw.TextAlign.right,
      style: base.copyWith(
        fontWeight: bold ? pw.FontWeight.bold : null,
        color: color,
      ),
    ),
  );
  // RTL: first column must appear at the right => reverse physical order.
  List<T> rtl<T>(List<T> l) => l.reversed.toList();
  final n = d.headers.length;
  List<pw.Widget> rowCells(
    List<String> r, {
    bool bold = false,
    bool head = false,
    PdfColor? color,
  }) => rtl([
    for (var i = 0; i < n; i++)
      cell(i < r.length ? r[i] : '', i, bold: bold, head: head, color: color),
  ]);
  doc.addPage(
    pw.MultiPage(
      pageTheme: pw.PageTheme(
        pageFormat: d.landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        textDirection: pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(base: font),
      ),
      build: (_) => [
        pw.Align(
          alignment: pw.Alignment.centerRight,
          child: _pdfText(
            d.title,
            style: pw.TextStyle(
              font: font,
              fontSize: 16,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ),
        if (d.subtitle.isNotEmpty)
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: _pdfText(d.subtitle, style: base),
          ),
        for (final l in d.info)
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: _pdfText(l, style: base),
          ),
        pw.SizedBox(height: 8),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey500, width: .4),
          // by content: a wide name column, narrow numbers; index is physical
          // (the columns are mirrored for right-to-left)
          columnWidths: {
            for (var i = 0; i < n; i++)
              n - 1 - i: pw.FlexColumnWidth(_weight(d, i)),
          },
          children: [
            pw.TableRow(
              repeat: true, // column titles on every page
              decoration: const pw.BoxDecoration(
                color: PdfColor.fromInt(0xFF111111),
              ),
              children: rowCells(
                d.headers,
                bold: true,
                head: true,
                color: PdfColors.white,
              ),
            ),
            for (var i = 0; i < d.rows.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: d.strong.contains(i)
                      ? PdfColors.grey300
                      : (i.isOdd ? PdfColors.grey100 : PdfColors.white),
                ),
                children: rowCells(d.rows[i], bold: d.strong.contains(i)),
              ),
            if (d.totals != null)
              pw.TableRow(
                decoration: const pw.BoxDecoration(color: PdfColors.grey300),
                children: rowCells(d.totals!, bold: true),
              ),
          ],
        ),
        pw.SizedBox(height: 8),
        for (final l in d.footer)
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: _pdfText(l, style: base),
          ),
      ],
      footer: (c) => pw.Align(
        alignment: pw.Alignment.center,
        child: pw.Text('${c.pageNumber} / ${c.pagesCount}', style: base),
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

Uint8List _buildXlsx(TableDoc d) {
  final ex = xl.Excel.createExcel();
  final sheet = ex[ex.getDefaultSheet()!];
  sheet.isRTL = true;
  var r = 0;
  // the cell TYPE depends on the column and the content, never on the styling:
  // totals must stay numbers; phones and codes stay text with their zeros
  void put(List<String> row, {bool bold = false, bool data = false}) {
    for (var c = 0; c < row.length; c++) {
      final cell = sheet.cell(
        xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: r),
      );
      cell.value = data
          ? _xlsxValue(row[c], d.typeOf(c))
          : xl.TextCellValue(row[c]);
      if (bold) cell.cellStyle = xl.CellStyle(bold: true);
    }
    r++;
  }

  put([d.title], bold: true);
  for (final l in d.info) {
    put([l]);
  }
  r++;
  put(d.headers, bold: true);
  for (final row in d.rows) {
    put(row, data: true);
  }
  if (d.totals != null) put(d.totals!, bold: true, data: true);
  for (var c = 0; c < d.headers.length; c++) {
    var w = d.headers[c].length;
    for (final row in d.rows) {
      if (c < row.length && row[c].length > w) w = row[c].length;
    }
    sheet.setColumnWidth(c, (w + 4).clamp(8, 48).toDouble());
  }
  for (final l in d.footer) {
    put([l]);
  }
  return Uint8List.fromList(ex.encode()!);
}

class ExportService {
  /// Heavy encoding runs in a background isolate so the UI never freezes.
  static Future<Uint8List> pdf(TableDoc d) async {
    final font = await _loadFont();
    return Isolate.run(() => _buildPdf((font, d)));
  }

  static Future<Uint8List> xlsx(TableDoc d) => Isolate.run(() => _buildXlsx(d));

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
  static Future<bool> print(TableDoc d) async {
    await _auth(d, 'print');
    final bytes = await pdf(d);
    return Printing.layoutPdf(onLayout: (_) async => bytes, name: d.title);
  }

  /// Returns saved path or null if cancelled.
  static Future<String?> savePdf(TableDoc d, String fileName) async {
    await _auth(d, 'export');
    final bytes = await pdf(d);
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
