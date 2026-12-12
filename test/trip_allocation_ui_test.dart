import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/services.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/fixed.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';

void main() {
  testWidgets('D03: trip quantities chosen in the dialog reach the invoice draft', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase.memory();
    var draft = 0;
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
      Future<int> one(String sql) async => (await db.q1(sql))!['id'] as int;
      final tr = await one("SELECT id FROM equipment WHERE name='التريلا'");
      final m3 = await one("SELECT id FROM units WHERE name='متر مكعب'");
      final sand = await one("SELECT id FROM products WHERE name='الرمل'");
      final trips = [
        for (var i = 0; i < 2; i++)
          await sv.equipment.addTrip(
            equipmentId: tr,
            date: '2026-02-01',
            kind: 'inbound',
            productId: sand,
            qtyActual: 30 * Fx.qScale,
            estUnitCost: 5 * Fx.mScale,
          ),
      ];
      draft = await sv.trading.saveDraft(
        InvoiceInput(
          docType: 'purchase',
          date: '2026-02-10',
          currency: 'USD',
          contactId: cust,
          freightMode: 'own',
          freightEquipmentId: tr,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: 30 * Fx.qScale,
              unitPrice: 8 * Fx.mScale,
            ),
          ],
          trips: [TripAllocation(trips[0], 30 * Fx.qScale)],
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
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () =>
                    showInvoiceDialog(ctx, 'purchase', editId: draft),
                child: const Text('open'),
              ),
            ),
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

    await tester.tap(find.text('open'));
    await settle();
    await tester.tap(find.text('احتساب من النقلات'));
    await settle();
    // take 10 from the first trip and 20 from the second
    await tester.tap(find.byType(Checkbox).at(1));
    await settle();
    final fields = find.widgetWithText(TextField, 'كمية الفوترة');
    await tester.enterText(fields.at(0), '10');
    await tester.enterText(fields.at(1), '20');
    await tester.tap(find.text('تأكيد'));
    await settle();
    await tester.tap(find.textContaining('مسودة').last);
    await settle();
    await tester.runAsync(() async {
      final r = await db.q(
        'SELECT a.qty FROM trip_allocations a JOIN invoices v ON v.id=a.invoice_id ORDER BY a.trip_id',
      );
      expect(r.map((e) => e['qty']).toList(), [10 * Fx.qScale, 20 * Fx.qScale]);
    });
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 10)); // toast timer
  });
}
