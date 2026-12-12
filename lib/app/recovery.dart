import 'dart:io';
import 'dart:isolate';
import 'package:flutter/material.dart';
import '../core/backup/backup_service.dart';
import 'theme.dart';

/// Shown INSTEAD of the program when the database is structurally damaged or
/// could not be upgraded. Nothing is written to it from here; the only action
/// is restoring a verified backup (the damaged file is kept for diagnosis).
class RecoveryApp extends StatelessWidget {
  const RecoveryApp({super.key, required this.dbFile, required this.problems});
  final File dbFile;
  final List<String> problems;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'ميزان — استرداد قاعدة البيانات',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(),
    builder: (c, child) =>
        Directionality(textDirection: TextDirection.rtl, child: child!),
    home: _Recovery(dbFile, problems),
  );
}

class _Recovery extends StatefulWidget {
  const _Recovery(this.dbFile, this.problems);
  final File dbFile;
  final List<String> problems;
  @override
  State<_Recovery> createState() => _S();
}

class _S extends State<_Recovery> {
  String message = '';
  bool busy = false;

  // checking every copy reads each file: once, away from the screen's thread
  late final Future<List<File>> backups = _findBackups(
    widget.dbFile.parent.path,
  );

  static Future<List<File>> _findBackups(String parent) => Isolate.run(() {
    final d = Directory('$parent${Platform.pathSeparator}backups');
    if (!d.existsSync()) return <File>[];
    return d
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.db') && BackupService.verify(f.path))
        .toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
  });

  Future<void> _restore(File f) async {
    setState(() => busy = true);
    try {
      await BackupService.restoreFile(widget.dbFile, f.path, () async {});
      message = 'تمت الاستعادة. أغلق البرنامج وافتحه من جديد.';
    } catch (e) {
      message = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'تعذر فتح قاعدة البيانات بأمان — لن يُسجَّل أي شيء عليها',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: C.danger,
            ),
          ),
          const SizedBox(height: 8),
          for (final p in widget.problems.take(6)) Text('• $p'),
          const SizedBox(height: 12),
          SelectableText('ملف القاعدة: ${widget.dbFile.path}'),
          const SizedBox(height: 12),
          if (message.isNotEmpty)
            Text(message, style: const TextStyle(fontWeight: FontWeight.w800)),
          const Text('النسخ السليمة المتوفرة (الأحدث أولاً):'),
          Expanded(
            child: FutureBuilder<List<File>>(
              future: backups,
              builder: (_, snap) => !snap.hasData
                  ? Center(
                      child: snap.hasError
                          ? Text('تعذر فحص النسخ: ${snap.error}')
                          : const CircularProgressIndicator(),
                    )
                  : ListView(
                      children: [
                        for (final f in snap.data!)
                          ListTile(
                            title: Text(
                              f.uri.pathSegments.last,
                              textDirection: TextDirection.ltr,
                            ),
                            subtitle: Text('${f.lastModifiedSync()}'),
                            trailing: FilledButton(
                              onPressed: busy ? null : () => _restore(f),
                              child: const Text('استعادة'),
                            ),
                          ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    ),
  );
}
