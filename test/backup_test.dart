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
          "INSERT OR REPLACE INTO app_settings(skey,svalue) VALUES('marker','orig')",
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
            "SELECT svalue v FROM app_settings WHERE skey='marker'",
          ))!['v'],
          'orig',
        );
        await d1.q("VACUUM INTO '${dir.path}/good.db'");
        await d1.upd(
          "UPDATE app_settings SET svalue='changed' WHERE skey='marker'",
        );
        await BackupService.restoreFile(f, '${dir.path}/good.db', d1.close);
        final d2 = await AppDatabase.open(f);
        expect(
          (await d2.q1(
            "SELECT svalue v FROM app_settings WHERE skey='marker'",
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
