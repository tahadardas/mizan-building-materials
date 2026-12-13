// Cognitive walkthrough of "create a sales invoice", one picture per step:
// flutter test test_perf/walk_shots_test.dart  ->  build/walk/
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

import '../test/core_test.dart' hide main;
import 'audit_shots_test.dart' show font, seedData;

void main() {
  testWidgets('a newcomer makes a sales invoice', (tester) async {
    tester.view.physicalSize = const Size(1366, 768);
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
      await sv.accounting.setSetting('first_run_done', '1');
      await seedData();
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
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> shot(String n) async {
      await settle();
      await tester.runAsync(() async {
        final b =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final png = await (await b.toImage()).toByteData(
          format: ui.ImageByteFormat.png,
        );
        Directory('build/walk').createSync(recursive: true);
        File('build/walk/$n.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    Future<void> type(String label, String text) async {
      final f = find
          .byWidgetPredicate(
            (w) =>
                w is TextField &&
                (w.decoration?.labelText ?? '').startsWith(label),
          )
          .first;
      await tester.tap(f);
      await tester.enterText(f, text);
      await settle();
    }

    Future<void> next() async {
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await settle();
    }

    await shot('1-home');
    await tester.tap(find.text('المبيعات').first);
    await shot('2-sales');
    await tester.tap(find.textContaining('فاتورة بيع جديدة').first);
    await shot('3-empty');
    // the mistake a newcomer makes first: saving before filling anything
    await tester.tap(find.textContaining('حفظ وترحيل'));
    await shot('4-save-empty');
    await type('الزبون', 'أ');
    await shot('5-customer-list');
    await next();
    await type('المادة', 'الرمل');
    await shot('6-product-list');
    await next();
    await shot('7-product-chosen');
    await type('الكمية', '3');
    await type('السعر', '15');
    await shot('8-line-filled');
    await type('المقبوض', '45');
    await shot('9-paid');
    await tester.tap(find.textContaining('حفظ وترحيل'));
    await shot('10-unknown-customer');
    await type('الزبون', '');
    await tester.tap(find.textContaining('حفظ وترحيل'));
    await shot('11-saved');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
