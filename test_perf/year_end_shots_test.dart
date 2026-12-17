// The year-end statements on screen and as PDF:
// flutter test test_perf/year_end_shots_test.dart  ->  build/year_end/
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/printing/export_service.dart';
import 'package:mizan/features/reports/official_form.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/reports/reports_screen.dart';

import '../test/core_test.dart' hide main;
import 'audit_shots_test.dart' show font, seedData;

void main() {
  testWidgets('year end', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    Directory('build/year_end').createSync(recursive: true);
    await tester.runAsync(() async {
      await font('Cairo', 'assets/fonts/Cairo.ttf');
      final flutter = Platform.environment['FLUTTER_ROOT']!;
      await font(
        'MaterialIcons',
        '$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      );
      await setup();
      await seedData();
      await sv.accounting.setSetting('center_name', 'مركز التجربة');
      await sv.accounting.setSetting('tax.2026.rate', '15000');
      await sv.accounting.setSetting('tax.number', '123456');
      File('build/year_end/form.xlsx').writeAsBytesSync(
        await fillOfficialForm(
          sv,
          2026,
          File(officialFormAsset).readAsBytesSync(),
        ),
      );
      // the same table the print button sends
      final r = await reportDefs2
          .firstWhere((x) => x.id == 'tax_return')
          .build(sv, RParams(from: '2026-01-01', to: '2026-12-31'));
      File('build/year_end/tax.pdf').writeAsBytesSync(
        await ExportService.pdf(
          TableDoc(
            title: 'البيان الضريبي',
            subtitle: 'مركز التجربة • السنة المالية 2026',
            info: [r.note],
            headers: r.headers,
            rows: r.rows,
            numeric: r.numeric,
            strong: r.strong,
            footer: r.footer,
          ),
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
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.all(14),
                child: ReportsScreen(),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    Future<void> shot(String name) => tester.runAsync(() async {
      final b = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final png = await (await b.toImage()).toByteData(
        format: ui.ImageByteFormat.png,
      );
      File(
        'build/year_end/$name.png',
      ).writeAsBytesSync(png!.buffer.asUint8List());
    });

    await settle();
    for (final (file, title) in [
      ('income', 'قائمة الدخل (الأرباح والخسائر)'),
      ('balance', 'الميزانية العمومية'),
      ('tax', 'البيان الضريبي'),
    ]) {
      final item = find.widgetWithText(ListTile, title);
      await tester.scrollUntilVisible(
        item,
        200,
        scrollable: find
            .descendant(
              of: find.byType(Card).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(item);
      await settle();
      await shot(file);
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.text('بيانات البيان'));
    await settle();
    await shot('dialog');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
