import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/database/app_database.dart';

void main() {
  for (final from in [3, 6]) {
    test('a V$from database upgrades to V8 keeping its data', () async {
      final dir = await Directory.systemTemp.createTemp('mzv7');
      final f = File('${dir.path}/m.db');
      var d = await AppDatabase.open(f);
      await d.q('SELECT 1');
      await d.customStatement("INSERT INTO units(name) VALUES('م3x')");
      await d.customStatement(
        "INSERT INTO products(code,name,base_unit_id) SELECT 'PX','رمل قديم',id FROM units WHERE name='م3x'",
      );
      await d.customStatement('DROP TABLE trip_allocations');
      await d.customStatement('DROP TABLE cost_reprices');
      for (final c in [
        'cost_adjustments DROP COLUMN account',
        'equipment_trips DROP COLUMN request_key',
        'equipment_trips DROP COLUMN request_hash',
        'equipment_expenses DROP COLUMN request_key',
        'equipment_expenses DROP COLUMN request_hash',
      ]) {
        await d.customStatement('ALTER TABLE $c');
      }
      await d.customStatement('PRAGMA user_version = $from');
      await d.close();
      d = await AppDatabase.open(f);
      expect(
        (await d.q1("SELECT name FROM products WHERE code='PX'"))!['name'],
        'رمل قديم',
      );
      expect(
        (await d.q1('PRAGMA user_version'))!.values.first,
        AppDatabase.currentVersion,
      );
      await d.q('SELECT account FROM cost_adjustments');
      await d.q('SELECT request_key,request_hash FROM equipment_trips');
      await d.q('SELECT request_key,request_hash FROM equipment_expenses');
      await d.q('SELECT * FROM trip_allocations');
      await d.q('SELECT * FROM cost_reprices');
      expect((await d.q('PRAGMA integrity_check')).first.values.first, 'ok');
      expect(await d.q('PRAGMA foreign_key_check'), isEmpty);
      // the pre-upgrade safety copy exists
      expect(
        Directory('${dir.path}/backups').listSync().length,
        greaterThan(0),
      );
      await d.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
  }
}
