import 'dart:io';
import 'package:excel/excel.dart' as xl;
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/core/printing/print_settings.dart';

TableDoc sample({int count = 3}) => TableDoc(
  module: 'sales',
  needs: const {},
  title: 'سند قبض رقم 2026-125',
  subtitle: 'مركز الرحمن لمواد البناء',
  info: const ['رصيد الصندوق -1,250 USD', 'الهاتف: 0987080330  INV-2026-18'],
  headers: const ['التاريخ', 'البيان', 'الهاتف', 'المبلغ'],
  numeric: const {3},
  rows: [
    for (var i = 0; i < count; i++)
      ['2026-02-01', 'إسمنت 50 kg محمد أحمد', '0987080330', '-1,250.50'],
  ],
  totals: const ['الإجمالي', '', '', '-3,751.50'],
  footer: const ['محمد أحمد — 125.50 دولار'],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Excel keeps numbers, totals, dates and phones in their types',
    () async {
      final book = xl.Excel.decodeBytes(await ExportService.xlsx(sample()));
      final cells = [
        for (final row in book.tables.values.first.rows)
          for (final c in row)
            if (c != null) c.value,
      ];
      final numbers = cells
          .map(
            (v) => v is xl.DoubleCellValue
                ? v.value
                : (v is xl.IntCellValue ? v.value.toDouble() : null),
          )
          .whereType<double>()
          .toList();
      expect(numbers, containsAll(<double>[-1250.5, -3751.5]));
      expect(cells.whereType<xl.DateCellValue>(), hasLength(3));
      expect(
        cells.whereType<xl.TextCellValue>().map((v) => '${v.value}'),
        contains('0987080330'),
      );
    },
  );

  test('the column decides the cell type, not how the text looks', () async {
    final book = xl.Excel.decodeBytes(
      await ExportService.xlsx(
        TableDoc(
          title: 't',
          headers: const ['رقم المستند', 'البيان', 'المبلغ'],
          numeric: const {2},
          rows: const [
            ['2026-02-01', '2026-03-04', '5'],
          ],
        ),
      ),
    );
    final row = book.tables.values.first.rows.last;
    expect(row[0]!.value, isA<xl.TextCellValue>());
    expect(row[1]!.value, isA<xl.TextCellValue>());
    expect(
      row[2]!.value,
      anyOf(isA<xl.IntCellValue>(), isA<xl.DoubleCellValue>()),
    );
  });

  test('PDF builds for one and for many pages', () async {
    final dir = Directory('build/samples')..createSync(recursive: true);
    for (final n in [3, 120]) {
      final bytes = await ExportService.pdf(sample(count: n));
      expect(bytes.length, greaterThan(1000));
      File('${dir.path}/sample_$n.pdf').writeAsBytesSync(bytes);
    }
  });

  test('the paper chosen shapes the pages, in colour or not', () async {
    Future<int> pages(PrintSettings p) async {
      final bytes = await ExportService.pdf(sample(count: 60), p);
      return RegExp(
        r'/Type\s*/Page\b',
      ).allMatches(String.fromCharCodes(bytes)).length;
    }

    final a4 = await pages(PrintSettings(landscape: false));
    expect(a4, greaterThan(1));
    expect(await pages(PrintSettings(paper: Paper.a5)), greaterThanOrEqualTo(a4));
    expect(await pages(PrintSettings(paper: Paper.roll80)), greaterThan(0));
    expect(await pages(PrintSettings(paper: Paper.roll58)), greaterThan(0));
    expect(await pages(PrintSettings(grayscale: true, landscape: false)), a4);
    final kept = PrintSettings.decode(
      PrintSettings(paper: Paper.a5, copies: 3, printer: 'x').encode(),
    );
    expect([kept.paper, kept.copies, kept.printer], [Paper.a5, 3, 'x']);
    expect(PrintSettings(pages: '2-3, 1، 9').selected(4), [0, 1, 2]);
    expect(PrintSettings(pages: 'x').selected(4), isNull);
    expect(printKind(sample()), 'سند قبض');
  });
}
