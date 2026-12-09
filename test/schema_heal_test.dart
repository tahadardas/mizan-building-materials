import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/database/app_database.dart';

void main() {
  test('open heals missing columns of an older database', () async {
    final dir = await Directory.systemTemp.createTemp('mzheal');
    final f = File('${dir.path}/m.db');
    var d = await AppDatabase.open(f);
    await d.q('SELECT 1');
    await d.customStatement('ALTER TABLE contacts DROP COLUMN currency_code');
    await d.customStatement(
      'ALTER TABLE equipment_trips DROP COLUMN stock_state',
    );
    await d.close();
    d = await AppDatabase.open(f);
    await d.q('SELECT currency_code FROM contacts');
    await d.q('SELECT stock_state FROM equipment_trips');
    await d.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
}
