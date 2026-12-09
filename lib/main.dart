import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'app/providers.dart';
import 'app/root.dart';
import 'app/theme.dart';
import 'core/database/app_database.dart';
import 'core/services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final base = await getApplicationSupportDirectory();
  final dir = Directory(p.join(base.path, 'data'));
  await dir.create(recursive: true);
  final db = await AppDatabase.open(File(p.join(dir.path, 'mizan.db')));
  final sv = Services(db, dir);
  final first = (await sv.accounting.setting('first_run_done', '0')) != '1';
  try {
    await sv.backup.autoOnStart();
  } catch (_) {}
  runApp(
    ProviderScope(
      overrides: [servicesProvider.overrideWithValue(sv)],
      child: MizanApp(firstRun: first),
    ),
  );
}

class MizanApp extends ConsumerStatefulWidget {
  const MizanApp({super.key, required this.firstRun});
  final bool firstRun;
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
    title: 'ميزان - مركز المليحة لمواد البناء',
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
