// A second window, for another screen. Each window is its own Flutter engine,
// so it opens the database again: for reading only.
import 'dart:convert';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../core/database/app_database.dart';
import '../core/permissions/permissions.dart';
import '../core/services.dart';
import '../core/widgets/common.dart';
import '../core/widgets/fields.dart';
import '../features/contacts/accounts_screen.dart';
import '../features/dashboard/monthly_chart.dart';
import '../features/reports/reports_screen.dart';
import 'providers.dart';
import 'theme.dart';
import 'view_prefs.dart';
import 'window_title.dart';

/// What the main window tells a new one: who is signed in.
String extraWindowArguments(int userId) => jsonEncode({'user': userId});

int? extraWindowUser(String arguments) {
  try {
    return (jsonDecode(arguments) as Map)['user'] as int?;
  } catch (_) {
    return null;
  }
}

Future<void> openExtraWindow(int userId) async {
  final window = await WindowController.create(
    WindowConfiguration(arguments: extraWindowArguments(userId)),
  );
  await window.show();
}

/// Services over a connection that cannot write, signed in as [userId] with
/// viewing rights only. The main window has already upgraded and checked the
/// file.
Future<Services> openExtraWindowServices(Directory dir, int userId) async {
  final db = await AppDatabase.open(File(p.join(dir.path, 'mizan.db')));
  await db.q('SELECT 1'); // run the opening steps before locking writes out
  await db.customStatement('PRAGMA query_only = ON');
  final sv = Services(db, dir);
  final s = await sv.auth.loadSession(userId);
  sv.session = Session(
    userId: s.userId,
    username: s.username,
    fullName: s.fullName,
    roleId: s.roleId,
    permissions: s.permissions,
    readOnly: true,
  );
  return sv;
}

/// The entry point of a second window's engine.
Future<void> runExtraWindow(Directory dir, String arguments) async {
  try {
    final sv = await openExtraWindowServices(dir, extraWindowUser(arguments)!);
    final center = await sv.accounting.setting('center_name', '');
    setWindowTitle('${appTitle(center)} (نافذة إضافية للقراءة)');
    runApp(
      ProviderScope(
        overrides: [servicesProvider.overrideWithValue(sv)],
        child: const ExtraWindowApp(),
      ),
    );
  } catch (e) {
    runApp(
      Directionality(
        textDirection: TextDirection.rtl,
        child: ColoredBox(
          color: Colors.white,
          child: Center(
            child: Text(
              'تعذّر فتح النافذة: $e',
              style: const TextStyle(color: Colors.black),
            ),
          ),
        ),
      ),
    );
  }
}

class ExtraWindowApp extends ConsumerStatefulWidget {
  const ExtraWindowApp({super.key});
  @override
  ConsumerState<ExtraWindowApp> createState() => _ExtraWindowAppState();
}

class _ExtraWindowAppState extends ConsumerState<ExtraWindowApp> {
  int _loaded = 0;

  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref
          .read(sessionProvider.notifier)
          .set(ref.read(servicesProvider).session),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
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
      child: ZoomScope(child: child!),
    ),
    home: _home(ref.watch(sessionProvider)),
  );

  Widget _home(Session? s) {
    if (s == null) return const Scaffold();
    final tabs = <(String, Widget)>[
      if (s.can('contacts:view')) ('كشف الحساب', const StatementView()),
      if (s.can('reports:view')) ...[
        ('التقارير', const ReportsScreen()),
        ('الرسوم البيانية', const _Charts()),
      ],
    ];
    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        body: Column(
          children: [
            Material(
              color: Colors.white,
              child: Row(
                children: [
                  Expanded(
                    child: TabBar(
                      tabs: [for (final t in tabs) Tab(text: t.$1)],
                    ),
                  ),
                  gap(),
                  // the other window posts; this one reads again on request
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _loaded++),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('تحديث'),
                  ),
                  gap(),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: TabBarView(
                  key: ValueKey(_loaded),
                  children: [for (final t in tabs) t.$2],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Charts extends ConsumerWidget {
  const _Charts();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sv = ref.watch(servicesProvider);
    final s = sv.session!;
    return AsyncBox<(String, List<MonthFigures>)>(
      future: () async {
        return (
          await sv.accounting.baseCurrency(),
          await monthlyFigures(sv, today()),
        );
      }(),
      builder: (_, d) => SingleChildScrollView(
        child: MonthlyChart(
          months: d.$2,
          base: d.$1,
          showProfit: s.canSeeProfit,
        ),
      ),
    );
  }
}
