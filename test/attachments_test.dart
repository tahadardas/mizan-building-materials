import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'core_test.dart' hide main;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('a picture comes back as it went in', () async {
    final data = Uint8List.fromList([1, 2, 3, 0, 255]);
    final a = await sv.attachments.add(
      'voucher:receipt',
      '2026-1',
      'c:/x/وصل.jpg',
      data,
    );
    final rows = await sv.attachments.list('voucher:receipt', '2026-1');
    expect(rows.single['name'], 'وصل.jpg');
    final out = await sv.attachments.export(a);
    expect(await File(out).readAsBytes(), data);
    await File(out).delete();
    await sv.attachments.remove(a);
    expect(await sv.attachments.list('voucher:receipt', '2026-1'), isEmpty);
  });

  test('programs are not accepted', () async {
    await expectLater(
      sv.attachments.add('contact', '1', 'a.exe', Uint8List(1)),
      throwsA(anything),
    );
  });
}
