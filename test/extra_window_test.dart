// The second window: it reads, prints and exports, and changes nothing.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/secondary_window.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/permissions/permissions.dart';
import 'package:mizan/features/dashboard/monthly_chart.dart';
import 'core_test.dart' hide main;
import 'package:mizan/core/services.dart';

void main() {
  late Directory dir;
  late File file;
  late int uid;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mizan_window');
    file = File('${dir.path}/mizan.db');
    final main = Services(await AppDatabase.open(file), dir);
    final role = (await main.db.q1(
      "SELECT id FROM roles WHERE name='المدير'",
    ))!['id'] as int;
    uid = await main.auth.createUser(
      'admin',
      'المدير',
      'Str0ng-pass!',
      role,
      bootstrap: true,
    );
    await main.db.close();
  });
  tearDown(() => dir.delete(recursive: true));

  test('its session keeps viewing rights and drops the rest', () async {
    final sv = await openExtraWindowServices(dir, uid);
    final s = sv.session!;
    for (final p in ['sales:view', 'reports:print', 'reports:export']) {
      expect(s.can(p), true, reason: p);
    }
    for (final p in ['sales:add', 'purchases:edit', 'treasury.payment']) {
      expect(s.can(p), false, reason: p);
    }
    // exporting re-checks the live session against the stored role
    await sv.auth.validate(s);
    await sv.db.close();
  });

  test('its connection reads but the database refuses writes', () async {
    final sv = await openExtraWindowServices(dir, uid);
    expect(await sv.db.q('SELECT * FROM accounts'), isNotEmpty);
    await expectLater(
      sv.accounting.setSetting('center_name', 'x'),
      throwsA(anything),
    );
    await sv.db.close();
  });

  testWidgets('statement, reports and charts, with a way to read again', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await setup();
      final s = await sv.auth.loadSession(sv.session!.userId);
      sv.session = Session(
        userId: s.userId,
        username: s.username,
        fullName: s.fullName,
        roleId: s.roleId,
        permissions: s.permissions,
        readOnly: true,
      );
    });
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [servicesProvider.overrideWithValue(sv)],
        child: const ExtraWindowApp(),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    await settle();
    for (final t in ['كشف الحساب', 'التقارير', 'الرسوم البيانية', 'تحديث']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    await tester.tap(find.text('الرسوم البيانية'));
    await settle();
    expect(find.byType(MonthlyChart), findsOneWidget);
    await tester.tap(find.text('تحديث'));
    await settle();
    expect(tester.takeException(), isNull);
  });

  test('its arguments survive the trip', () {
    final a = extraWindowArguments(7);
    expect(extraWindowUser(a), 7);
    expect(extraWindowUser('not json'), isNull);
  });
}
