import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as s3;
import '../accounting/accounting_service.dart';
import '../database/app_database.dart';

class BackupService {
  BackupService(this.db, this.acc, this.dataDir);
  final AppDatabase db;
  final AccountingService acc;
  final Directory dataDir;

  Future<String> backupDir() async {
    final s = await acc.setting('backup_dir');
    final d = s.isEmpty ? p.join(dataDir.path, 'backups') : s;
    await Directory(d).create(recursive: true);
    return d;
  }

  static String _stamp(DateTime d) =>
      '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}-${d.hour.toString().padLeft(2, '0')}${d.minute.toString().padLeft(2, '0')}${d.second.toString().padLeft(2, '0')}';

  /// Consistent snapshot (VACUUM INTO) + integrity verification + retention.
  Future<String> backupNow({String reason = 'manual', String? toDir}) async {
    final dir = toDir ?? await backupDir();
    await Directory(dir).create(recursive: true);
    final path = p.join(dir, 'mizan-${_stamp(DateTime.now())}-$reason.db');
    await db.backupTo(path);
    final ok = verify(path);
    if (!ok) {
      await File(path).delete();
      throw AppException('فشل التحقق من سلامة النسخة الاحتياطية');
    }
    await acc.setSetting('last_backup_at', DateTime.now().toIso8601String());
    await prune(dir);
    return path;
  }

  static bool verify(String path) {
    try {
      final d = s3.sqlite3.open(path, mode: s3.OpenMode.readOnly);
      try {
        final r = d.select('PRAGMA integrity_check');
        final tbl = d.select(
          "SELECT COUNT(*) c FROM sqlite_master WHERE name IN ('invoices','journal_entries','users')",
        );
        return r.first.values.first == 'ok' && (tbl.first['c'] as int) == 3;
      } finally {
        d.close();
      }
    } catch (_) {
      return false;
    }
  }

  Future<void> prune(String dir) async {
    final keep = int.tryParse(await acc.setting('backup_keep', '14')) ?? 14;
    final files =
        Directory(dir)
            .listSync()
            .whereType<File>()
            .where(
              (f) =>
                  p.basename(f.path).startsWith('mizan-') &&
                  f.path.endsWith('.db'),
            )
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    for (final f in files.skip(keep < 1 ? 1 : keep)) {
      await f.delete();
    }
  }

  Future<List<File>> list() async {
    final dir = await backupDir();
    return Directory(dir)
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.db'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
  }

  /// Daily automatic backup on startup; and on exit when changes exist.
  Future<void> autoOnStart() async {
    if (await acc.setting('backup_daily', '1') != '1') return;
    final last = await acc.setting('last_backup_at');
    final today = DateTime.now().toIso8601String().substring(0, 10);
    if (last.length < 10 || last.substring(0, 10) != today)
      await backupNow(reason: 'auto');
  }

  Future<void> autoOnExit() async {
    if (await acc.setting('backup_on_exit', '1') != '1') return;
    final change = await acc.setting('last_change_at');
    final last = await acc.setting('last_backup_at');
    if (change.isNotEmpty && (last.isEmpty || change.compareTo(last) > 0))
      await backupNow(reason: 'exit');
  }

  /// Stage a restore: verify, take a safety backup, then returns the verified path.
  /// The caller closes the DB and calls [applyRestore], then restarts the app.
  Future<String> prepareRestore(String path) async {
    if (!verify(path))
      throw AppException(
        'ملف النسخة الاحتياطية غير سليم أو ليس قاعدة بيانات المركز',
      );
    return backupNow(reason: 'before-restore');
  }

  static Future<void> applyRestore(File dbFile, String backupPath) async {
    for (final ext in ['-wal', '-shm']) {
      final f = File('${dbFile.path}$ext');
      if (await f.exists()) await f.delete();
    }
    await File(backupPath).copy(dbFile.path);
  }
}
