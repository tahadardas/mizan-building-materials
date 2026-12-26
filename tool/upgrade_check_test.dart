// Upgrades a copy of an older database (V8_DB) and checks nothing changed,
// then backs it up and restores it: flutter test tool/upgrade_check_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/backup/backup_service.dart';
import 'package:mizan/core/services.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:sqlite3/sqlite3.dart';

/// Rows per table and the figures that must survive.
Map<String, Object?> facts(String path) {
  final db = sqlite3.open(path);
  Object? one(String sql) => db.select(sql).first.values.first;
  final out = <String, Object?>{
    for (final r in db.select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
    ))
      'rows ${r['name']}': one('SELECT COUNT(*) FROM "${r['name']}"'),
    'stock': one('SELECT SUM(qty_base) FROM inventory_movements'),
    'debit': one('SELECT SUM(debit_base) FROM journal_lines'),
    'credit': one('SELECT SUM(credit_base) FROM journal_lines'),
    'attachment bytes': one('SELECT SUM(LENGTH(data)) FROM attachments'),
    'integrity': one('PRAGMA integrity_check'),
    'broken keys': db.select('PRAGMA foreign_key_check').length,
  };
  db.close();
  return out;
}

void main() {
  test('an older database keeps everything it had', () async {
    final source = Platform.environment['V8_DB']!;
    final dir = await Directory.systemTemp.createTemp('mizan_up');
    final file = await File(source).copy('${dir.path}/mizan.db');
    final before = facts(file.path);

    var db = await AppDatabase.open(file);
    await db.q('SELECT 1');
    await db.close();
    final after = facts(file.path);
    for (final e in before.entries) {
      // the upgrade writes its own note in the settings and the audit log
      if (e.key == 'rows audit_log' || e.key == 'rows settings') {
        expect(after[e.key] as int, greaterThanOrEqualTo(e.value as int));
        continue;
      }
      expect(after[e.key], e.value, reason: e.key);
    }
    expect(after['integrity'], 'ok');
    expect(after['broken keys'], 0);
    // the file as it was is kept beside it
    expect(Directory('${dir.path}/backups').listSync(), isNotEmpty);

    db = await AppDatabase.open(file);
    final copy = await Services(db, dir).backup.backupNow(toDir: dir.path);
    await db.upd('DELETE FROM attachments');
    await BackupService.restoreFile(file, copy, db.close);
    final restored = facts(file.path);
    expect(restored['attachment bytes'], after['attachment bytes']);
    expect(restored['rows journal_lines'], after['rows journal_lines']);
    expect(restored['integrity'], 'ok');
    // ignore: avoid_print
    print('${before.length} figures kept; ${after['rows invoices']} invoices');
    await dir.delete(recursive: true);
  });
}
