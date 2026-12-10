import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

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
  });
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

Future<Uint8List> _buildPdf((Uint8List, TableDoc) a) async {
  final font = pw.Font.ttf(a.$1.buffer.asByteData());
  final d = a.$2;
  final doc = pw.Document();
  final base = pw.TextStyle(font: font, fontSize: 9);
  pw.Widget cell(String t, int col, {bool bold = false, PdfColor? color}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: pw.Text(
          t,
          textDirection: d.numeric.contains(col)
              ? pw.TextDirection.ltr
              : pw.TextDirection.rtl,
          textAlign: d.numeric.contains(col)
              ? pw.TextAlign.left
              : pw.TextAlign.right,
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
    PdfColor? color,
  }) => rtl([
    for (var i = 0; i < n; i++)
      cell(i < r.length ? r[i] : '', i, bold: bold, color: color),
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
          child: pw.Text(
            d.title,
            textDirection: pw.TextDirection.rtl,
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
            child: pw.Text(
              d.subtitle,
              textDirection: pw.TextDirection.rtl,
              style: base,
            ),
          ),
        for (final l in d.info)
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(l, textDirection: pw.TextDirection.rtl, style: base),
          ),
        pw.SizedBox(height: 8),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey500, width: .4),
          columnWidths: {
            for (var i = 0; i < n; i++) i: const pw.FlexColumnWidth(),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(
                color: PdfColor.fromInt(0xFF164E63),
              ),
              children: rowCells(d.headers, bold: true, color: PdfColors.white),
            ),
            for (var i = 0; i < d.rows.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: i.isOdd ? PdfColors.grey100 : PdfColors.white,
                ),
                children: rowCells(d.rows[i]),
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
            child: pw.Text(l, textDirection: pw.TextDirection.rtl, style: base),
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

Uint8List _buildXlsx(TableDoc d) {
  final ex = xl.Excel.createExcel();
  final sheet = ex[ex.getDefaultSheet()!];
  sheet.isRTL = true;
  var r = 0;
  void put(List<String> row, {bool bold = false}) {
    for (var c = 0; c < row.length; c++) {
      final cell = sheet.cell(
        xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: r),
      );
      final raw = row[c].replaceAll(',', '');
      if (!bold && d.numeric.contains(c) && double.tryParse(raw) != null) {
        cell.value = xl.DoubleCellValue(double.parse(raw));
      } else {
        cell.value = xl.TextCellValue(row[c]);
      }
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
    put(row);
  }
  if (d.totals != null) put(d.totals!, bold: true);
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
    if (a != null) await a(d, action);
  }

  /// Copy of document data to the clipboard (same right as export).
  static Future<String> copyText(TableDoc d) async {
    await _auth(d, 'copy');
    return [
      d.headers.join('\t'),
      for (final r in d.rows) r.join('\t'),
    ].join('\n');
  }

  static Future<void> print(TableDoc d) async {
    await _auth(d, 'print');
    final bytes = await pdf(d);
    await Printing.layoutPdf(onLayout: (_) async => bytes, name: d.title);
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
