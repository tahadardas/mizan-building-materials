// Manual visual audit: flutter test test_perf/shots_test.dart
// Renders the real screens with the app font into build/shots/*.png
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/shell.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/contacts/accounts_screen.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';

import '../test/core_test.dart' hide main;

Future<void> font(String family, String path) async {
  final l = FontLoader(family)
    ..addFont(
      Future.value(
        ByteData.view(Uint8List.fromList(File(path).readAsBytesSync()).buffer),
      ),
    );
  await l.load();
}

void main() {
  for (final (name, size) in [
    ('1280', const Size(1280, 720)),
    ('1366', const Size(1366, 768)),
    ('1920', const Size(1920, 1080)),
    ('150pct', const Size(910, 512)),
  ]) {
    testWidgets('screens $name', (tester) async {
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
        await sv.accounting.setSetting(
          'center_name',
          'مركز الرحمن لمواد البناء',
        );
        await sv.accounting.setSetting('first_run_done', '1');
        await sv.trading.saveAndPost(
          purchase(sand, m3, '50', '8', paid: '100', contact: supp),
        );
        await sv.trading.saveAndPost(
          sale(
            [
              ItemInput(
                productId: sand,
                unitId: m3,
                qty: d('7'),
                unitPrice: d('15'),
              ),
            ],
            paid: '20',
            contact: cust,
          ),
        );
      });
      final c = ProviderContainer(
        overrides: [servicesProvider.overrideWithValue(sv)],
      );
      c.read(sessionProvider.notifier).set(sv.session);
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
              home: const Shell(),
            ),
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(
            () => Future.delayed(const Duration(milliseconds: 120)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> shot(String n) => tester.runAsync(() async {
        final b =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final img = await b.toImage();
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        Directory('build/shots').createSync(recursive: true);
        File(
          'build/shots/$name-$n.png',
        ).writeAsBytesSync(png!.buffer.asUint8List());
      });

      for (var sec = 0; sec < 10; sec++) {
        c.read(navProvider.notifier).go(sec);
        await settle();
        await shot('sec$sec');
      }
      c.read(statementTargetProvider.notifier).set(cust);
      c.read(navProvider.notifier).go(Sec.accounts, 1);
      await settle();
      await shot('statement');
      final posted = await tester.runAsync(
        () => id("SELECT id FROM invoices WHERE doc_type='sale'"),
      );
      showInvoiceDialog(
        tester.element(find.byType(Shell)),
        'sale',
        editId: posted,
        correct: true,
      );
      await settle();
      await shot('invoice-posted');
      Navigator.of(
        tester.element(find.byType(Shell)),
        rootNavigator: true,
      ).pop();
      await settle();
      showInvoiceDialog(tester.element(find.byType(Shell)), 'sale');
      await settle();
      await shot('invoice');
      final product = find.widgetWithText(TextField, 'المادة');
      await tester.tap(product);
      await tester.enterText(product, 'الرمل');
      await settle();
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await settle();
      await tester.enterText(find.widgetWithText(TextField, 'الكمية'), '60');
      await tester.enterText(find.widgetWithText(TextField, 'السعر'), '15');
      await settle();
      await shot('invoice-filled');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }
}
