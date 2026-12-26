// The partners' sheet holds the whole week's work and nothing outside it.
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/weekly.dart';
import 'core_test.dart' hide main;
import 'free_entry_test.dart' show sell, pay;

void main() {
  setUp(setup);
  tearDown(() => db.close());

  test('the working week runs Friday to Thursday', () {
    for (final (now, from, to) in [
      (DateTime(2026, 12, 23), '2026-12-18', '2026-12-24'), // Wednesday
      (DateTime(2026, 12, 24), '2026-12-18', '2026-12-24'), // Thursday
      (DateTime(2026, 12, 25), '2026-12-18', '2026-12-24'), // Friday
      (DateTime(2026, 12, 26), '2026-12-25', '2026-12-31'), // Saturday
    ]) {
      expect(workWeek(now), (from: from, to: to), reason: '$now');
    }
  });

  test('sales, purchases and expenses of the week are on the sheet', () async {
    await sv.trading.saveAndPost(
      purchase(sand, m3, '10', '5', contact: supp),
    );
    await sv.trading.saveAndPost(sell('3', '2026-02-05', paid: '20'));
    await sv.trading.saveAndPost(sell('1', '2026-03-05'));
    await sv.treasury.create(pay('7', date: '2026-02-05'));

    final r = await weeklyReport(
      sv,
      RParams(from: '2026-02-01', to: '2026-02-07'),
    );
    String all(String title) => r.rows
        .where((x) => x[2] == 'مجموع $title')
        .map((x) => '${x[3]}|${x[4]}|${x[5]}')
        .join();

    expect(all('المبيعات'), '36.00|20.00|16.00');
    expect(r.rows.where((x) => x[1].startsWith('ب-')).length, 1);
    expect(r.rows.where((x) => x[2] == 'أرباح الأسبوع'), isNotEmpty);
    expect(r.rows.every((x) => x.length == r.headers.length), isTrue);
  });
}
