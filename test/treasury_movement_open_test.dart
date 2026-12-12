import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/services.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/features/treasury/treasury_screen.dart';

void main() {
  testWidgets(
    'double-clicking a cashbox movement opens its voucher for editing',
    (tester) async {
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
        final cust = await db.ins(
          "INSERT INTO contacts(code,name,is_customer,is_supplier) VALUES('C1','طه',1,0)",
        );
        final box =
            (await db.q1(
                  "SELECT id FROM cashboxes WHERE currency_code='USD'",
                ))!['id']
                as int;
        await sv.treasury.create(
          VoucherInput(
            type: 'receipt',
            date: DateTime.now().toIso8601String().substring(0, 10),
            cashboxId: box,
            amount: 500 * Fx.mScale,
            contactId: cust,
            prepayment: true,
            description: 'دفعة طه',
          ),
        );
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
            home: const Scaffold(body: TreasuryScreen()),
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
      final row = find.textContaining('دفعة طه');
      expect(row, findsOneWidget);
      await tester.tap(row);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(row);
      await settle();
      expect(find.textContaining('تعديل: '), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      await tester.tap(find.textContaining('Ctrl+S'));
      await settle();
      await tester.runAsync(() async {
        final v = await db.q('SELECT status,amount FROM vouchers ORDER BY id');
        expect(v.map((r) => r['status']).toList(), ['cancelled', 'posted']);
      });
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10)); // toast timer
    },
  );
}
