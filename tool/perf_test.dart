// Timings on a made-up large database. Run by hand:
//   flutter test tool/perf_test.dart
// The numbers are of a debug build: a release build is faster.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/features/sales/invoice_doc.dart';

import '../test/core_test.dart' hide main;
import '../test/export_test.dart' show sample;

Future<void> timed(String name, Future<void> Function() run) async {
  final watch = Stopwatch()..start();
  await run();
  print('PERF $name: ${watch.elapsedMilliseconds} ms');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('timings', () async {
    await setup();
    await db.transaction(() async {
      for (var i = 0; i < 20000; i++) {
        await db.ins(
          'INSERT INTO contacts(code,name) VALUES(?,?)',
          ['P$i', 'زبون تجريبي رقم $i'],
        );
      }
    });
    await timed('search in 20000 contacts', () {
      return db.q(
        "SELECT id,name FROM contacts WHERE has(name,?) ORDER BY name LIMIT 100",
        ['رقم 1999'],
      );
    });
    await sv.trading.saveAndPost(
      purchase(sand, m3, '1000', '10', paid: '10000'),
    );
    ItemInput line() => ItemInput(
      productId: sand,
      unitId: m3,
      qty: d('1'),
      unitPrice: d('15'),
    );
    var last = 0;
    await timed('post 200 sales', () async {
      for (var i = 0; i < 200; i++) {
        last = await sv.trading.saveAndPost(sale([line()], paid: '15'));
      }
    });
    final doc = await invoiceDoc(sv, last);
    await timed('first signature (creates the key)', () {
      return sv.issues.seal(doc.seal!);
    });
    final other = await invoiceDoc(sv, last - 1);
    late String qr;
    await timed('sign one invoice', () async {
      qr = (await sv.issues.seal(other.seal!))['document.qr']!;
    });
    await timed('verify a code', () => sv.issues.verify(qr));
    await timed('PDF of 1 page', () => ExportService.pdf(sample(count: 10)));
    await timed(
      'PDF of 1000 rows',
      () => ExportService.pdf(sample(count: 1000)),
    );
  });
}
