// The ministry form 2/أ, filled from the books.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/reports/official_form.dart';
import 'core_test.dart' hide main;

late Archive book;

String? cell(int sheet, String ref) {
  final file = book.findFile('xl/worksheets/sheet$sheet.xml')!;
  final xml = utf8.decode(file.content as List<int>);
  final m = RegExp(
    '<c r="$ref"(?![0-9])[^>]*?(?:/>|>(.*?)</c>)',
    dotAll: true,
  ).firstMatch(xml);
  if (m == null) throw StateError('no cell $ref in sheet$sheet');
  return RegExp(
    r'<(?:v|t)[^>]*>(.*?)</(?:v|t)>',
    dotAll: true,
  ).firstMatch(m[1] ?? '')?[1];
}

num amount(int sheet, String ref) => num.parse(cell(sheet, ref) ?? '0');

Uint8List template() => File('assets/forms/tax_2a.xlsx').readAsBytesSync();

Future<void> fill(int year) async => book = ZipDecoder().decodeBytes(
  await fillOfficialForm(sv, year, template()),
);

void main() {
  setUp(() async {
    await setup(); // 10,000 USD of capital in the box
    await sv.trading.saveAndPost(
      purchase(sand, m3, '50', '8', contact: supp), // 400 on credit
    );
    await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
        ),
      ], contact: cust), // 150 on credit, cost 80
    );
    await sv.accounting.setSetting('tax.2026.rate', '100');
    await sv.accounting.setSetting('tax.number', '123');
    await sv.accounting.setSetting('tax.name', 'مكلف <تجريبي>');
  });
  tearDown(() => db.close());

  test('income statement carries sales and the goods account', () async {
    await fill(2026);
    expect(amount(7, 'D7'), 15000);
    expect(amount(7, 'D15'), 0); // opening stock
    expect(amount(7, 'D16'), 40000); // purchases
    expect(amount(7, 'D20'), 32000); // closing stock
  });

  test('balance sheet lines', () async {
    await fill(2026);
    expect(amount(5, 'D101'), 1000000);
    expect(amount(5, 'D60'), 32000);
    expect(amount(5, 'D69'), 15000);
    expect(amount(5, 'D157'), 40000);
    expect(amount(5, 'D122'), 1000000);
  });

  test('cover: year, tax number digits, escaped name, words', () async {
    await fill(2026);
    expect(cell(1, 'S7'), '2026');
    expect([cell(1, 'P10'), cell(1, 'Q10'), cell(1, 'R10')], ['3', '2', '1']);
    expect(cell(1, 'Y17'), 'مكلف &lt;تجريبي&gt;');
    // turnover 15,000 new pounds, units digit first
    expect([cell(1, 'U27'), cell(1, 'X27'), cell(1, 'Y27')], ['0', '5', '1']);
    expect(cell(1, 'C28'), contains('خمسة عشر ألف'));
  });

  test('a 2025 return is stated in old pounds', () async {
    await sv.accounting.setSetting('tax.2025.rate', '100');
    await fill(2025);
    expect(cell(1, 'S7'), '2025');
    expect(amount(5, 'D101'), 0); // nothing existed yet
  });

  test('no rate, no form', () async {
    expect(() => fill(2024), throwsA(isA<Exception>()));
  });

  test('numbers in words', () {
    expect(tafqit(0), 'صفر');
    expect(tafqit(12), 'اثنا عشر');
    expect(tafqit(225405), 'مئتان وخمسة وعشرون ألفاً وأربعمئة وخمسة');
    expect(tafqit(2000000), 'مليونان');
    expect(tafqit(9377550).split(' ').first, 'تسعة');
  });
}
