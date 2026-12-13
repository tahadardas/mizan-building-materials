// Full visual audit: flutter test test_perf/audit_shots_test.dart
// Every section, tab, report and dialog, empty and filled, into build/audit/.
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
import 'package:mizan/app/view_memory.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/features/authentication/login_screen.dart';
import 'package:mizan/features/authentication/wizard_screen.dart';
import 'package:mizan/features/employees/attendance_dialogs.dart';
import 'package:mizan/features/equipment/equipment_dialogs.dart';
import 'package:mizan/features/products/product_card.dart';
import 'package:mizan/features/reports/report_defs.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'package:mizan/features/treasury/batch_voucher_dialog.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';

import '../test/core_test.dart' hide main;

const tabs = [1, 5, 1, 1, 3, 5, 4, 4, 1, 8];

Future<void> font(String family, String path) async {
  final l = FontLoader(family)
    ..addFont(
      Future.value(
        ByteData.view(Uint8List.fromList(File(path).readAsBytesSync()).buffer),
      ),
    );
  await l.load();
}

Future<void> seedData() async {
  await sv.trading.saveAndPost(
    purchase(sand, m3, '50', '8', paid: '100', contact: supp),
  );
  await sv.trading.saveAndPost(
    sale(
      [ItemInput(productId: sand, unitId: m3, qty: d('7'), unitPrice: d('15'))],
      paid: '20',
      contact: cust,
    ),
  );
}

void main() {
  for (final (mode, size) in [
    ('empty', const Size(1366, 768)),
    ('full', const Size(1366, 768)),
    ('small', const Size(1280, 720)),
  ]) {
    testWidgets('audit $mode', (tester) async {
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
        if (mode != 'empty') await seedData();
      });
      final c = ProviderContainer(
        overrides: [servicesProvider.overrideWithValue(sv)],
      );
      c.read(sessionProvider.notifier).set(sv.session);
      final key = GlobalKey();
      final home = ValueNotifier<Widget>(const Shell());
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
              home: ValueListenableBuilder(
                valueListenable: home,
                builder: (_, w, _) => w,
              ),
            ),
          ),
        ),
      );
      final problems = <String>[];
      var at = '';
      final old = FlutterError.onError;
      FlutterError.onError = (e) =>
          problems.add('$at: ${e.exceptionAsString()}');
      Future<void> settle() async {
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future.delayed(const Duration(milliseconds: 80)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> shot(String n) async {
        at = n;
        await settle();
        await tester.runAsync(() async {
          final b =
              key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final img = await b.toImage();
          final png = await img.toByteData(format: ui.ImageByteFormat.png);
          Directory('build/audit').createSync(recursive: true);
          File(
            'build/audit/$mode-$n.png',
          ).writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      for (var sec = 0; sec < tabs.length; sec++) {
        for (var t = 0; t < tabs[sec]; t++) {
          at = 's$sec-t$t';
          c.read(navProvider.notifier).go(sec, t);
          await shot('s$sec-t$t');
        }
      }

      // every report: remembered as the last one, so the screen runs it
      for (final r in [...reportDefs, ...reportDefs2]) {
        at = 'report-${r.id}';
        c.read(navProvider.notifier).go(Sec.home);
        await tester.pump();
        c.read(viewMemoryProvider)
          ..['reports.report'] = r.id
          ..['reports.from'] = '2026-01-01';
        c.read(navProvider.notifier).go(Sec.reports);
        await shot('report-${r.id}');
      }

      BuildContext ctx() => tester.element(find.byType(Shell));
      Future<void> dialog(String n, void Function(BuildContext) open) async {
        at = 'dlg-$n';
        open(ctx());
        await shot('dlg-$n');
        final nav = Navigator.of(ctx(), rootNavigator: true);
        while (nav.canPop()) {
          nav.pop();
          await tester.pump(const Duration(milliseconds: 300));
        }
        await settle();
      }

      c.read(navProvider.notifier).go(Sec.home);
      await settle();
      for (final v in voucherTypes.keys) {
        await dialog('voucher-$v', (x) => showVoucherDialog(x, v));
      }
      await dialog('batch', showBatchVoucherDialog);
      await dialog('attendance', showAttendanceDialog);
      await dialog('trip', showTripDialog);
      await dialog('rental', showRentalDialog);
      await dialog('hours', showHoursDialog);
      await dialog('equip-exp', showEquipExpenseDialog);
      await dialog('product-new', showProductCard);
      await dialog('product-edit', (x) => showProductCard(x, sand));
      for (final t in ['sale', 'purchase', 'sale_return', 'purchase_return']) {
        await dialog('invoice-$t', (x) => showInvoiceDialog(x, t));
      }

      // the "add" window of every master list
      for (final (sec, t, n) in [
        (Sec.products, 1, 'category'),
        (Sec.products, 2, 'unit'),
        (Sec.accounts, 0, 'contact'),
        (Sec.workers, 0, 'worker'),
        (Sec.equipment, 0, 'equipment'),
        (Sec.treasury, 4, 'cashbox'),
        (Sec.settings, 2, 'expense-type'),
        (Sec.settings, 3, 'service'),
      ]) {
        at = 'add-$n';
        c.read(navProvider.notifier).go(sec, t);
        await settle();
        final add = find.textContaining('(Ctrl+N)');
        if (add.evaluate().isEmpty) {
          problems.add('add-$n: no add button');
          continue;
        }
        await tester.tap(add.first);
        await shot('add-$n');
        final nav = Navigator.of(ctx(), rootNavigator: true);
        while (nav.canPop()) {
          nav.pop();
          await tester.pump(const Duration(milliseconds: 300));
        }
      }

      home.value = const LoginScreen();
      await shot('login');
      home.value = const WizardScreen();
      await shot('wizard');

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
      FlutterError.onError = old;
      File(
        'build/audit/$mode-problems.txt',
      ).writeAsStringSync(problems.join('\n\n'));
    }, timeout: const Timeout(Duration(minutes: 8)));
  }
}
