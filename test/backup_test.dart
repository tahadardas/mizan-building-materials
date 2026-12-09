import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/accounting_service.dart';
import 'package:mizan/core/backup/backup_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'core_test.dart' hide main;

void main() {
  test(
    'restoreFile: bad backup leaves the original untouched; good one swaps',
    () async {
      final dir = await Directory.systemTemp.createTemp('mzrestore');
      try {
        final f = File('${dir.path}/mizan.db');
        final d0 = await AppDatabase.open(f);
        await d0.upd(
          "INSERT INTO settings(key,value) VALUES('marker','orig') ON CONFLICT(key) DO UPDATE SET value='orig'",
        );
        await d0.close();
        final bad = File('${dir.path}/bad.db')
          ..writeAsStringSync('not a database');
        await expectLater(
          () => BackupService.restoreFile(f, bad.path, () async {}),
          throwsA(isA<AppException>()),
        );
        final d1 = await AppDatabase.open(f);
        expect(
          (await d1.q1(
            "SELECT value v FROM settings WHERE key='marker'",
          ))!['v'],
          'orig',
        );
        await d1.q("VACUUM INTO '${dir.path}/good.db'");
        await d1.upd("UPDATE settings SET value='changed' WHERE key='marker'");
        await BackupService.restoreFile(f, '${dir.path}/good.db', d1.close);
        final d2 = await AppDatabase.open(f);
        expect(
          (await d2.q1(
            "SELECT value v FROM settings WHERE key='marker'",
          ))!['v'],
          'orig',
        );
        await d2.close();
      } finally {
        try {
        await dir.delete(recursive: true);
      } catch (_) {}
      }
    },
  );
}
