import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/shell.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/services.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';
import 'package:mizan/features/products/product_card.dart';
import 'support.dart';

void main() {
  /// Logical sizes of the supported screens: 1366×768 and 1920×1080 at Windows
  /// scaling 100/125/150%.
  const screens = {
    '1366x768 @100%': Size(1366, 768),
    '1366x768 @125%': Size(1093, 614),
    '1366x768 @150%': Size(911, 512),
    '1920x1080 @100%': Size(1920, 1080),
    '1920x1080 @125%': Size(1536, 864),
    '1920x1080 @150%': Size(1280, 720),
  };

  for (final screen in screens.entries) {
    testWidgets('every section and main dialogs render at ${screen.key}', (
      tester,
    ) async {
      tester.view.physicalSize = screen.value;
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
          'المدير',
          'Str0ng-pass!',
          role,
          bootstrap: true,
        );
        sv.session = await sv.auth.loadSession(uid);
        await sv.accounting.setSetting('first_run_done', '1');
      });
      final container = ProviderContainer(
        overrides: [servicesProvider.overrideWithValue(sv)],
      );
      container.read(sessionProvider.notifier).set(sv.session);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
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
            home: const Shell(),
          ),
        ),
      );
      Future<void> settle() async {
        await settleUi(tester);
      }

      await settle();
      expect(tester.takeException(), isNull);
      for (var sec = 0; sec <= Sec.settings; sec++) {
        container.read(navProvider.notifier).go(sec);
        await settle();
        final ex = tester.takeException();
        expect(ex, isNull, reason: 'section $sec');
        // every tab the section really has, read from its own tab bar
        final bars = tester.widgetList<TabBar>(find.byType(TabBar));
        final tabs = bars.isEmpty ? 1 : bars.first.tabs.length;
        for (var tab = 1; tab < tabs; tab++) {
          container.read(navProvider.notifier).go(sec, tab);
          await settle();
          final e2 = tester.takeException();
          expect(e2, isNull, reason: 'section $sec tab $tab');
        }
      }
      final ctx = tester.element(find.byType(Shell));
      var di = 0;
      final old = FlutterError.onError;
      FlutterError.onError = (d) {
        debugPrint('FE ${d.toString()}');
        old?.call(d);
      };
      for (final f in <Future<Object?> Function()>[
        () => showInvoiceDialog(ctx, 'sale'),
        () => showInvoiceDialog(ctx, 'purchase'),
        () => showVoucherDialog(ctx, 'receipt'),
        () => showProductCard(ctx),
      ]) {
        f();
        await settle();
        expect(
          find.byType(CircularProgressIndicator),
          findsNothing,
          reason: 'dialog $di still loading',
        );
        final de = tester.takeException();
        if (de is FlutterError) debugPrint('DIALOG ${di} ${de.toStringDeep()}');
        expect(de, isNull, reason: 'dialog ${di++}');
        Navigator.of(ctx, rootNavigator: true).pop();
        await settle();
      }
    });
  }
}
