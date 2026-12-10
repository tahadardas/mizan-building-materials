import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'app/providers.dart';
import 'app/recovery.dart';
import 'app/root.dart';
import 'app/theme.dart';
import 'core/database/app_database.dart';
import 'core/services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Data lives next to the program: <install folder>\Mizan\mizan.db
  final dir = Directory(
    p.join(File(Platform.resolvedExecutable).parent.path, 'Mizan'),
  );
  await dir.create(recursive: true);
  // single instance: a second copy (or a restore in progress) must not open the DB
  final lockFile = await File(
    p.join(dir.path, 'mizan.lock'),
  ).open(mode: FileMode.write);
  try {
    await lockFile.lock(FileLock.exclusive);
  } catch (_) {
    runApp(
      const Directionality(
        textDirection: TextDirection.rtl,
        child: Center(
          child: Text(
            'البرنامج يعمل مسبقاً. أغلق النسخة الأخرى ثم أعد المحاولة.',
          ),
        ),
      ),
    );
    return;
  }
  await _migrateOldData(dir);
  final dbFile = File(p.join(dir.path, 'mizan.db'));
  AppDatabase? opened;
  List<String> problems;
  try {
    opened = await AppDatabase.open(dbFile);
    // opening runs any upgrade (after its safety copy); then check the file
    problems = await opened.structuralProblems();
  } catch (e) {
    problems = ['$e'];
  }
  if (problems.isNotEmpty) {
    await opened?.close();
    runApp(RecoveryApp(dbFile: dbFile, problems: problems));
    return;
  }
  final db = opened!;
  final sv = Services(db, dir);
  var first = (await sv.accounting.setting('first_run_done', '0')) != '1';
  if (first && await sv.auth.hasUsers()) {
    // an earlier incomplete setup already created the manager: just sign in
    await sv.accounting.setSetting('first_run_done', '1');
    first = false;
  }
  try {
    await sv.backup.autoOnStart();
    await sv.accounting.setSetting('backup_error', '');
  } catch (e) {
    // never silent: shown as a banner on the dashboard until a backup succeeds
    await sv.accounting.setSetting(
      'backup_error',
      '${DateTime.now().toIso8601String().substring(0, 16)} $e',
    );
  }
  final center = await sv.accounting.setting('center_name', '');
  runApp(
    ProviderScope(
      overrides: [servicesProvider.overrideWithValue(sv)],
      child: MizanApp(firstRun: first, centerName: center),
    ),
  );
}

/// Versions before 1.0.1 kept the database under %APPDATA%; copy it once.
Future<void> _migrateOldData(Directory dir) async {
  try {
    final target = File(p.join(dir.path, 'mizan.db'));
    if (await target.exists()) return;
    final old = Directory(
      p.join((await getApplicationSupportDirectory()).path, 'data'),
    );
    final src = File(p.join(old.path, 'mizan.db'));
    if (!await src.exists()) return;
    for (final ext in ['', '-wal', '-shm']) {
      final f = File('${src.path}$ext');
      if (await f.exists()) await f.copy('${target.path}$ext');
    }
  } catch (_) {}
}

class MizanApp extends ConsumerStatefulWidget {
  const MizanApp({super.key, required this.firstRun, this.centerName = ''});
  final bool firstRun;
  final String centerName;
  @override
  ConsumerState<MizanApp> createState() => _MizanAppState();
}

class _MizanAppState extends ConsumerState<MizanApp> {
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref.read(firstRunProvider.notifier).set(widget.firstRun),
    );
    _life = AppLifecycleListener(
      onExitRequested: () async {
        final sv = ref.read(servicesProvider);
        try {
          await sv.backup.autoOnExit();
        } catch (_) {}
        await sv.db.close();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    // the business's own name from its settings, never a hard-coded one
    title:
        'ميزان — ${widget.centerName.isEmpty ? 'مركز الرحمن لمواد البناء' : widget.centerName}',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(),
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: (c, child) =>
        Directionality(textDirection: TextDirection.rtl, child: child!),
    home: const RootGate(),
  );
}
