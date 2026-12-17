import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/services.dart';
import 'package:mizan/features/treasury/custody_tab.dart';

void main() {
  testWidgets('custody settle dialog renders incl. goods line', (tester) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase.memory();
    final sv = Services(db, Directory.systemTemp);
    await tester.runAsync(() async {
      await db.q('SELECT 1');
      final role =
          (await db.q1("SELECT id FROM roles WHERE name='المدير'"))!['id']
              as int;
      final uid = await sv.auth.createUser(
        'admin',
        'م',
        'Str0ng-pass!',
        role,
        bootstrap: true,
      );
      sv.session = await sv.auth.loadSession(uid);
    });
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildTheme(),
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          builder: (x, ch) =>
              Directionality(textDirection: TextDirection.rtl, child: ch!),
          home: const Scaffold(
            body: Padding(padding: EdgeInsets.all(12), child: CustodyTab()),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    await tester.tap(find.textContaining('تصفية عهدة (مصاريف'));
    await settle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('مصروف').first);
    await settle();
    await tester.tap(find.text('بضاعة للبيع').last);
    await settle();
    expect(tester.takeException(), isNull);
    expect(find.text('الكمية'), findsOneWidget);
    await tester.tap(find.textContaining('صرف عهدة').first);
    await settle();
  });
}
