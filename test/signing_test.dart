// What was issued can be checked: genuine, altered, edited, cancelled.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:image/image.dart' as img;
import 'package:mizan/core/printing/issue_service.dart';
import 'package:mizan/core/printing/qr_image.dart';
import 'package:mizan/core/printing/template.dart';
import 'package:mizan/core/printing/template_builtins.dart';
import 'package:mizan/features/sales/invoice_doc.dart';
import 'package:pdf/widgets.dart' as pw;

import 'core_test.dart' hide main;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the digits of a code survive the trip', () {
    final bytes = List<int>.generate(120, (i) => i);
    final code = encodeQr(bytes);
    expect(code, hasLength(291));
    expect(decodeQr(digitsOf(code)), bytes);
    expect(digitsOf('٧١-۲'), '712');
    expect(decodeQr('71${'9' * 289}'), isNull);
  });

  test('a picture of the code is read back', () async {
    final code = encodeQr(List<int>.generate(120, (i) => 255 - i));
    final sheet = img.Image(width: 900, height: 700);
    img.fill(sheet, color: img.ColorRgb8(255, 255, 255));
    for (final e
        in pw.Barcode.qrCode()
            .make(code, width: 360, height: 360)
            .whereType<pw.BarcodeBar>()) {
      if (!e.black) continue;
      img.fillRect(
        sheet,
        x1: 250 + e.left.round(),
        y1: 150 + e.top.round(),
        x2: 250 + (e.left + e.width).round() - 1,
        y2: 150 + (e.top + e.height).round() - 1,
        color: img.ColorRgb8(0, 0, 0),
      );
    }
    expect(await readQr(img.encodePng(sheet)), code);
    final blank = img.Image(width: 50, height: 50);
    expect(await readQr(img.encodePng(blank)), isNull);
  });

  test('a sale is signed once, and every later change is told', () async {
    await setup();
    await sv.trading.saveAndPost(purchase(sand, m3, '100', '10', paid: '1000'));
    final id = await sv.trading.saveAndPost(
      sale([
        ItemInput(
          productId: sand,
          unitId: m3,
          qty: d('10'),
          unitPrice: d('15'),
        ),
      ], paid: '150'),
    );
    final doc = await invoiceDoc(sv, id);
    final first = await sv.issues.seal(doc.seal!);
    final qr = first['document.qr']!;
    // printing again signs nothing and posts nothing
    final entries = await db.scalarInt('SELECT COUNT(*) FROM journal_entries');
    expect(await sv.issues.seal(doc.seal!), first);
    await sv.issues.printed(doc.seal!);
    expect(await db.scalarInt('SELECT COUNT(*) FROM document_issues'), 1);
    expect(await db.scalarInt('SELECT COUNT(*) FROM journal_entries'), entries);

    Future<VerifyStatus> check(String s) async =>
        (await sv.issues.verify(s)).status;
    expect(await check(qr), VerifyStatus.valid);
    final record = (await sv.issues.verify(qr)).record!;
    expect(await check(record['short_code'] as String), VerifyStatus.valid);
    expect(await check(record['number'] as String), VerifyStatus.valid);
    expect(await check('2026-999'), VerifyStatus.unknown);

    // one digit of the signature changed
    final bad =
        qr.substring(0, 290) + ((int.parse(qr[290]) + 1) % 10).toString();
    expect(await check(bad), VerifyStatus.badSignature);
    expect(await check('71${'0' * 289}'), VerifyStatus.unknownIssuer);

    // the record itself cannot be rewritten
    await expectLater(
      db.upd("UPDATE document_issues SET payload='{}'"),
      throwsA(anything),
    );

    await db.upd('UPDATE invoices SET paid=paid+1 WHERE id=?', [id]);
    expect(await check(qr), VerifyStatus.superseded);
    final again = await sv.issues.seal((await invoiceDoc(sv, id)).seal!);
    expect(again['document.qr'], isNot(qr));
    expect(await check(again['document.qr']!), VerifyStatus.valid);
    expect(await check(qr), VerifyStatus.superseded);

    await db.upd("UPDATE invoices SET status='cancelled' WHERE id=?", [id]);
    expect(await check(again['document.qr']!), VerifyStatus.cancelled);

    final old = await sv.issues.verify(qr);
    final original = sv.issues.original(old.record!, old.payload!);
    expect(original.fields['document.qr'], qr);
    expect(original.rows, hasLength(1));
    final t = builtinTemplates.first.build();
    ExportService.templateFor = (_, _) async =>
        (json: t.encode(), assets: <int, Uint8List>{});
    expect((await ExportService.pdf(original)).length, greaterThan(1000));
    ExportService.templateFor = null;
    expect((await ExportService.pdf(original)).length, greaterThan(1000));
    expect(Template.decode(t.encode()).elements, isNotEmpty);
  });

  test('keys go to a recovery file and come back only with its word', () async {
    await setup();
    await sv.trading.saveAndPost(purchase(sand, m3, '10', '10', paid: '100'));
    final sold = await sv.trading.saveAndPost(
      sale([
        ItemInput(productId: sand, unitId: m3, qty: d('1'), unitPrice: d('15')),
      ], paid: '15'),
    );
    final doc = await invoiceDoc(sv, sold);
    final qr = (await sv.issues.seal(doc.seal!))['document.qr']!;
    final file = await sv.issues.keys.export('recovery-1234');
    await expectLater(
      sv.issues.keys.restore(file, 'wrong-password'),
      throwsA(anything),
    );
    await db.upd('UPDATE signing_keys SET private_sealed=NULL');
    await sv.issues.keys.restore(file, 'recovery-1234');
    expect((await sv.issues.verify(qr)).status, VerifyStatus.valid);
    await sv.issues.keys.rotate();
    expect(await sv.issues.keys.list(), hasLength(2));
    expect((await sv.issues.verify(qr)).status, VerifyStatus.valid);
  });
}
