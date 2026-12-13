// The account statement with a party on both sides:
// flutter test test_perf/statement_shots_test.dart  ->  build/statement/
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/accounting/treasury_service.dart';
import 'package:mizan/features/contacts/accounts_screen.dart';

import '../test/core_test.dart' hide main;
import 'audit_shots_test.dart' show font;

void main() {
  for (final (name, size) in [
    ('wide', const Size(1920, 990)),
    ('small', const Size(1280, 720)),
  ]) {
    testWidgets('statement $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await font('Cairo', 'assets/fonts/Cairo.ttf');
        final flutter = Platform.environment['FLUTTER_ROOT']!;
        await font(
          'MaterialIcons',
          '$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        );
        await setup();
        await sv.accounting.setSetting('allow_negative_stock', '1');
        for (final m in [sand, gravel]) {
          await sv.trading.saveAndPost(
            purchase(m, m3, '100', '8', contact: supp),
          );
        }
        await sv.trading.saveAndPost(
          purchase(sand, m3, '25', '1400', contact: cust),
        );
        await sv.trading.saveAndPost(
          sale([
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('10'),
              unitPrice: d('15'),
            ),
            ItemInput(
              productId: gravel,
              unitId: m3,
              qty: d('12'),
              unitPrice: d('10'),
            ),
          ], contact: cust),
        );
        await sv.treasury.create(
          VoucherInput(
            type: 'payment',
            date: '2026-06-01',
            cashboxId: usdBox,
            contactId: cust,
            amount: d('1500'),
            description: 'تسديد دفعة',
          ),
        );
      });
      final c = ProviderContainer(
        overrides: [servicesProvider.overrideWithValue(sv)],
      );
      c.read(sessionProvider.notifier).set(sv.session);
      c.read(statementTargetProvider.notifier).set(cust);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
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
                body: Padding(
                  padding: EdgeInsets.all(14),
                  child: StatementView(),
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 80));
      }
      // the combined view, as the party is both customer and supplier
      Future<void> settle() async {
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(
            () => Future.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 80));
        }
      }

      await tester.tap(find.text('كشف كزبون'));
      await settle();
      await tester.tap(find.text('مجمّع (صافٍ)').last);
      await settle();
      await tester.runAsync(() async {
        final b =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final png = await (await b.toImage()).toByteData(
          format: ui.ImageByteFormat.png,
        );
        Directory('build/statement').createSync(recursive: true);
        File(
          'build/statement/$name.png',
        ).writeAsBytesSync(png!.buffer.asUint8List());
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }
}
