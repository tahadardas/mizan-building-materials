import 'dart:io';
import 'dart:isolate';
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
    final stamp = _stamp(DateTime.now());
    var path = p.join(dir, 'mizan-$stamp-$reason.db');
    for (var n = 2; await File(path).exists(); n++) {
      path = p.join(dir, 'mizan-$stamp-$reason-$n.db');
    }
    // written under another name: a full disk or a crash leaves no half backup
    final tmp = File('$path.tmp');
    try {
      await db.backupTo(tmp.path);
      if (!await verifyAsync(tmp.path)) {
        throw AppException('فشل التحقق من سلامة النسخة الاحتياطية');
      }
      await tmp.rename(path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
    await acc.setSetting('last_backup_at', DateTime.now().toIso8601String());
    // the safety copy before a restore must not push the chosen copy out
    if (reason != 'before-restore') await prune(dir);
    return path;
  }

  /// The same check off the UI thread, so a large file never freezes it.
  static Future<bool> verifyAsync(String path) =>
      Isolate.run(() => verify(path));

  static bool verify(String path) {
    try {
      final d = s3.sqlite3.open(path, mode: s3.OpenMode.readOnly);
      try {
        final r = d.select('PRAGMA integrity_check');
        final tbl = d.select(
          "SELECT COUNT(*) c FROM sqlite_master WHERE name IN ('invoices','journal_entries','users')",
        );
        if (r.first.values.first != 'ok' || (tbl.first['c'] as int) != 3) {
          return false;
        }
        // A backup from a NEWER app version can't be read safely by this one.
        final ver = d.select('PRAGMA user_version').first.values.first as int;
        if (ver > AppDatabase.currentVersion) return false;
        // The ledger inside the file must be balanced.
        final bad = d.select(
          'SELECT COUNT(*) c FROM (SELECT entry_id FROM journal_lines GROUP BY entry_id HAVING SUM(debit_base)<>SUM(credit_base))',
        );
        return (bad.first['c'] as int) == 0;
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
                  f.path.endsWith('.db') &&
                  // safety copies taken before a restore are never pruned
                  !f.path.contains('before-restore'),
            )
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    // only copies that can be restored count towards what is kept
    var good = 0;
    for (final f in files) {
      if (good < (keep < 1 ? 1 : keep)) {
        if (await verifyAsync(f.path)) good++;
      } else {
        await f.delete();
      }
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
    if (last.length < 10 || last.substring(0, 10) != today) {
      // the caller opens the app anyway and shows the failure
      await backupNow(reason: 'auto');
    }
  }

  /// Whether closing now would take a backup first.
  Future<bool> dueOnExit() async {
    if (await acc.setting('backup_on_exit', '1') != '1') return false;
    final change = await acc.setting('last_change_at');
    final last = await acc.setting('last_backup_at');
    return change.isNotEmpty && (last.isEmpty || change.compareTo(last) > 0);
  }

  Future<void> autoOnExit() async {
    if (!await dueOnExit()) return;
    try {
      await backupNow(reason: 'exit');
    } catch (_) {}
  }

  /// Stage a restore: verify, take a safety backup, then returns the verified path.
  /// The caller closes the DB and calls [applyRestore], then restarts the app.
  Future<String> prepareRestore(String path) async {
    if (!await verifyAsync(path))
      throw AppException(
        'ملف النسخة الاحتياطية غير سليم أو ليس قاعدة بيانات المركز',
      );
    return backupNow(reason: 'before-restore');
  }

  /// Recoverable restore: verified staging copy -> swap -> reopen + integrity
  /// check; any failure puts the ORIGINAL database file back.
  /// [closeDb] must close the live connection before the swap.
  static Future<void> restoreFile(
    File dbFile,
    String backupPath,
    Future<void> Function() closeDb,
  ) async {
    if (!await verifyAsync(backupPath)) {
      throw AppException('ملف النسخة الاحتياطية غير سليم أو من إصدار أحدث');
    }
    final staged = File('${dbFile.path}.restoring');
    if (await staged.exists()) await staged.delete();
    await File(backupPath).copy(staged.path);
    if (!await verifyAsync(staged.path)) {
      await staged.delete();
      throw AppException(
        'فشل التحقق من الملف المؤقت؛ لم يتم تغيير قاعدة البيانات',
      );
    }
    await closeDb();
    final saved = File(
      '${dbFile.path}.before-restore-${DateTime.now().millisecondsSinceEpoch}',
    );
    // the database first, then its WAL: whatever is committed but not yet
    // checkpointed stays with the file it belongs to
    await dbFile.rename(saved.path);
    for (final ext in ['-wal', '-shm']) {
      final f = File('${dbFile.path}$ext');
      if (await f.exists()) await f.rename('${saved.path}$ext');
    }
    try {
      await staged.rename(dbFile.path);
      // reopen: runs migrations when needed, then checks integrity + foreign keys
      final t = await AppDatabase.open(dbFile);
      try {
        await t.q('SELECT 1');
        final ic = await t.q('PRAGMA integrity_check');
        final fk = await t.q('PRAGMA foreign_key_check');
        if (ic.first.values.first != 'ok' || fk.isNotEmpty) {
          throw AppException('فشل فحص سلامة قاعدة البيانات بعد الاستعادة');
        }
      } finally {
        await t.close();
      }
    } catch (e) {
      // roll back to the original file
      for (final ext in ['', '-wal', '-shm']) {
        final f = File('${dbFile.path}$ext');
        if (await f.exists()) await f.delete();
      }
      await _bringBack(saved, dbFile);
      throw AppException(
        'فشلت الاستعادة وتم الرجوع إلى قاعدة البيانات الأصلية: $e',
      );
    }
    // keep the replaced file next to the backups (recoverable), not deleted
    final dir = Directory(p.join(dbFile.parent.path, 'backups'));
    await dir.create(recursive: true);
    final kept = p.join(dir.path, '${p.basename(saved.path)}.db');
    try {
      await saved.rename(kept);
      for (final ext in ['-wal', '-shm']) {
        final f = File('${saved.path}$ext');
        if (await f.exists()) await f.rename('$kept$ext');
      }
    } on FileSystemException {
      // the restore itself succeeded; the old file just stays where it is
    }
  }

  static Future<void> _bringBack(File saved, File dbFile) async {
    await saved.rename(dbFile.path);
    for (final ext in ['-wal', '-shm']) {
      final f = File('${saved.path}$ext');
      if (await f.exists()) await f.rename('${dbFile.path}$ext');
    }
  }

  /// Called before the database is opened: a restore cut between moving the old
  /// file away and putting the new one in place would otherwise start an empty
  /// database. The old one is put back.
  static Future<void> recoverInterrupted(File dbFile) async {
    if (await dbFile.exists() || !await dbFile.parent.exists()) return;
    final mark = '${p.basename(dbFile.path)}.before-restore-';
    final saved = dbFile.parent.listSync().whereType<File>().where((f) {
      final name = p.basename(f.path);
      return name.startsWith(mark) &&
          int.tryParse(name.substring(mark.length)) != null;
    }).toList()..sort((a, b) => b.path.compareTo(a.path));
    if (saved.isNotEmpty) await _bringBack(saved.first, dbFile);
  }

  static Future<void> applyRestore(File dbFile, String backupPath) async {
    for (final ext in ['-wal', '-shm']) {
      final f = File('${dbFile.path}$ext');
      if (await f.exists()) await f.delete();
    }
    // Copy next to the target and rename, so a crash never leaves a half-written DB.
    final tmp = File('${dbFile.path}.restoring');
    await File(backupPath).copy(tmp.path);
    if (!await verifyAsync(tmp.path)) {
      await tmp.delete();
      throw AppException(
        'فشل التحقق من الملف بعد النسخ؛ لم يتم تغيير قاعدة البيانات',
      );
    }
    await tmp.rename(dbFile.path);
  }
}
