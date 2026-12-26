// A backup or a restore must never cost data: not the copy chosen, not the
// entries still in the WAL, not the database after a power cut.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/backup/backup_service.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/services.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late File file;
  late AppDatabase db;
  late Services sv;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mzrestore');
    file = File(p.join(dir.path, 'mizan.db'));
    db = await AppDatabase.open(file);
    await db.q('SELECT 1');
    sv = Services(db, dir);
    await sv.accounting.setSetting('center_name', 'original');
  });
  tearDown(() async => db.close());

  Future<String> center(File f) async {
    final d = await AppDatabase.open(f);
    try {
      final r = await d.q1(
        "SELECT svalue AS value FROM app_settings WHERE skey='center_name'",
      );
      return '${r?['value']}';
    } finally {
      await d.close();
    }
  }

  test('two backups in the same second are two files', () async {
    final a = await sv.backup.backupNow();
    final b = await sv.backup.backupNow();
    expect(a, isNot(b));
    expect(await File(a).exists(), isTrue);
  });

  test('preparing a restore never prunes the copy that was chosen', () async {
    await sv.accounting.setSetting('backup_keep', '1');
    final folder = await sv.backup.backupDir();
    final old = p.join(folder, 'mizan-20250101-000000-manual.db');
    await db.backupTo(old);
    await db.backupTo(p.join(folder, 'mizan-20260101-000000-manual.db'));
    await sv.backup.prepareRestore(old);
    expect(await File(old).exists(), isTrue);
  });

  test('damaged files do not push good backups out', () async {
    await sv.accounting.setSetting('backup_keep', '2');
    final folder = await sv.backup.backupDir();
    final good = p.join(folder, 'mizan-20260101-000000-manual.db');
    await db.backupTo(good);
    for (final n in ['20260102', '20260103']) {
      await File(p.join(folder, 'mizan-$n-000000-auto.db')).writeAsString('x');
    }
    await sv.backup.prune(folder);
    expect(await File(good).exists(), isTrue);
  });

  test('a restore keeps what the replaced database had in its WAL', () async {
    final copy = p.join(dir.path, 'copy.db');
    await db.backupTo(copy);
    await sv.accounting.setSetting('center_name', 'only in the wal');
    // as a crash leaves it: the database and its WAL, never checkpointed
    final crash = await Directory.systemTemp.createTemp('mzcrash');
    final broken = File(p.join(crash.path, 'mizan.db'));
    await file.copy(broken.path);
    await File('${file.path}-wal').copy('${broken.path}-wal');

    await BackupService.restoreFile(broken, copy, () async {});

    expect(await center(broken), 'original');
    final kept = Directory(
      p.join(crash.path, 'backups'),
    ).listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.db'));
    expect(await center(kept), 'only in the wal');
  });

  test('a restore cut between its two renames is undone at start', () async {
    await db.close();
    await file.rename('${file.path}.before-restore-5');
    await File('${file.path}.restoring').writeAsString('half');
    await BackupService.recoverInterrupted(file);
    expect(await center(file), 'original');
    db = await AppDatabase.open(file);
  });
}
