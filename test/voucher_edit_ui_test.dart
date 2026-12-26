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
import 'package:mizan/core/tafqeet.dart';
import 'package:mizan/features/reports/doc_opener.dart';
import 'support.dart';

void main() {
  testWidgets('a posted voucher opens as the editable form and saves', (
    tester,
  ) async {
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
          date: '2026-02-01',
          cashboxId: box,
          amount: 500 * Fx.mScale,
          contactId: cust,
          prepayment: true,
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
          home: Scaffold(
            body: Consumer(
              builder: (ctx, ref, _) => TextButton(
                onPressed: () => openDocument(ctx, ref, 'voucher:1'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      await settleUi(tester);
    }

    await tester.tap(find.text('open'));
    await settle();
    expect(find.textContaining('تعديل: '), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    // the amount is spelled out under its field
    expect(find.text(amountWords(500 * Fx.mScale, 'USD')), findsOneWidget);
    // copying opens a new voucher filled like this one, storing nothing
    await tester.tap(find.text('نسخ إلى سند جديد'));
    await settle();
    expect(find.text('جديد'), findsOneWidget);
    expect(find.textContaining('تعديل: '), findsNothing);
    expect(find.text(amountWords(500 * Fx.mScale, 'USD')), findsOneWidget);
    await tester.tap(find.text('إغلاق (Esc)'));
    await settle();
    // the copy is not stored yet, so leaving it asks first
    await tester.tap(find.text('تأكيد'));
    await settle();
    await tester.tap(find.text('open'));
    await settle();
    await tester.tap(find.textContaining('Ctrl+S'));
    await settle();
    await tester.runAsync(() async {
      final v = await db.q('SELECT status,amount FROM vouchers ORDER BY id');
      expect(v.map((r) => r['status']).toList(), ['cancelled', 'posted']);
    });
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 10)); // toast timer
  });
}
