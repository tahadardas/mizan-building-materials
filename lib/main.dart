import 'dart:io';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'app/view_prefs.dart';
import 'app/instance_lock.dart';
import 'app/providers.dart';
import 'app/recovery.dart';
import 'app/root.dart';
import 'app/secondary_window.dart';
import 'app/theme.dart';
import 'app/window_title.dart';
import 'core/backup/backup_service.dart';
import 'core/database/app_database.dart';
import 'core/services.dart';
import 'core/widgets/busy.dart';
import 'core/widgets/unsaved.dart';
import 'core/widgets/windows.dart';

/// Empty for the program's own window, null if an extra window cannot tell.
/// The answer comes from the running engine: the command line, which anyone can
/// type, only says that it is worth waiting for one.
Future<String?> _windowArguments(List<String> argv) async {
  // an extra window's engine can start before the plugin is attached to it
  final extra = argv.firstOrNull == 'multi_window';
  for (var i = 0; i < (extra ? 100 : 1); i++) {
    try {
      return (await WindowController.fromCurrentEngine()).arguments;
    } catch (_) {
      if (extra) await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  return extra ? null : '';
}

Future<void> main(List<String> argv) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Data lives next to the program: <install folder>\Mizan\mizan.db
  final dir = Directory(
    p.join(File(Platform.resolvedExecutable).parent.path, 'Mizan'),
  );
  await dir.create(recursive: true);
  // a second window of this same program: no lock, no upgrade, no sign-in
  final extra = await _windowArguments(argv);
  // no answer: show the window's own error rather than a second sign-in screen
  if (extra != '') return runExtraWindow(dir, extra ?? '');
  // single instance: a second copy (or a restore in progress) must not open the DB
  if (await lockInstance(File(p.join(dir.path, 'mizan.lock'))) == null) {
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
  // upgrading, checking and the daily backup take a moment: say so instead of
  // showing nothing
  runApp(const _Opening());
  final dbFile = File(p.join(dir.path, 'mizan.db'));
  await BackupService.recoverInterrupted(dbFile);
  await _migrateOldData(dir);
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

class _Opening extends StatelessWidget {
  const _Opening();
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildTheme(),
    home: const Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('جارٍ فتح البرنامج وفحص البيانات…'),
            ],
          ),
        ),
      ),
    ),
  );
}

class MizanApp extends ConsumerStatefulWidget {
  const MizanApp({super.key, required this.firstRun, this.centerName = ''});
  final bool firstRun;
  final String centerName;
  @override
  ConsumerState<MizanApp> createState() => _MizanAppState();
}

class _MizanAppState extends ConsumerState<MizanApp> {
  final _nav = GlobalKey<NavigatorState>();
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.read(firstRunProvider.notifier).set(widget.firstRun);
      ref.read(centerNameProvider.notifier).set(widget.centerName);
    });
    AppExit.closing = _shutDown;
  }

  Future<void> _shutDown() async {
    final sv = ref.read(servicesProvider);
    final screen = _nav.currentContext;
    try {
      if (screen != null && await sv.backup.dueOnExit()) {
        if (!screen.mounted) return;
        await blocking(
          screen,
          'جارٍ حفظ نسخة احتياطية… سيُغلق البرنامج تلقائياً.',
          sv.backup.autoOnExit,
        );
      }
    } catch (_) {}
    await sv.db.close();
  }

  @override
  void dispose() {
    AppExit.closing = null;
    super.dispose();
  }

  String? _titled;

  @override
  Widget build(BuildContext context) {
    // signing out signs out every window
    ref.listen(sessionProvider, (_, s) {
      if (s == null) closeExtraWindows();
    });
    // the business's own name from its settings, never a hard-coded one
    final title = appTitle(ref.watch(centerNameProvider) ?? widget.centerName);
    if (title != _titled) setWindowTitle(_titled = title);
    return _app(title);
  }

  Widget _app(String title) => MaterialApp(
    title: title,
    navigatorKey: _nav,
    navigatorObservers: [Windows.i.observer],
    debugShowCheckedModeBanner: false,
    theme: buildTheme(),
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: (c, child) => Directionality(
      textDirection: TextDirection.rtl,
      child: ZoomScope(child: WindowLayer(child: child!)),
    ),
    home: const RootGate(),
  );
}
