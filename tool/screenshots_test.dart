// Pictures of the real screens over test data, rendered by the test engine.
//   flutter test tool/screenshots_test.dart
import 'package:mizan/features/products/price_manager.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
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
import 'package:mizan/core/printing/template_builtins.dart';
import 'package:mizan/features/contacts/accounts_screen.dart';
import 'package:mizan/features/designer/designer_screen.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'package:mizan/features/sales/invoice_doc.dart';
import 'package:mizan/features/treasury/voucher_dialog.dart';
import 'package:mizan/features/verification/verification_screen.dart';

import '../test/core_test.dart' hide main;
import '../test/support.dart';

Future<void> loadFonts() async {
  Future<void> load(String family, String path) async {
    final loader = FontLoader(family)
      ..addFont(File(path).readAsBytes().then((b) => ByteData.view(b.buffer)));
    await loader.load();
  }

  await load('Cairo', 'assets/fonts/Cairo.ttf');
  final flutter = Platform.environment['FLUTTER_ROOT']!;
  await load(
    'MaterialIcons',
    '$flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('screenshots', (t) async {
    // SIZE=911x512 is 1366x768 at Windows 150%; SHOTS says where they go
    final size = (Platform.environment['SIZE'] ?? '1366x768').split('x');
    final dir = Platform.environment['SHOTS'] ?? 'docs/screenshots';
    Directory(dir).createSync(recursive: true);
    t.view.physicalSize = Size(double.parse(size[0]), double.parse(size[1]));
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      await loadFonts();
      await setup();
      await sv.accounting.setSetting('first_run_done', '1');
      await sv.accounting.setSetting('center_name', 'مركز تجريبي لمواد البناء');
      await db.upd('UPDATE contacts SET name=? WHERE id=?', [
        'مؤسسة الإعمار الحديثة للمقاولات وتجارة مواد البناء',
        cust,
      ]);
    });
    late int invoice;
    await t.runAsync(() async {
      await sv.trading.saveAndPost(
        purchase(sand, m3, '200000', '1250', contact: supp),
      );
      for (var i = 0; i < 4; i++) {
        invoice = await sv.trading.saveAndPost(
          sale(
            [
              ItemInput(
                productId: sand,
                unitId: m3,
                qty: d('${i + 2}'),
                unitPrice: d('98765.43'),
              ),
            ],
            contact: cust,
            paid: '10',
          ),
        );
      }
    });
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    final boundary = GlobalKey();
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: RepaintBoundary(
          key: boundary,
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
    Future<void> shot(String name) async {
      await settleUi(t);
      await t.runAsync(() async {
        final r =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await r.toImage();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File(
          '$dir/$name.png',
        ).writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    final ctx = t.element(find.byType(Shell));
    void close() => Navigator.of(ctx, rootNavigator: true).pop();
    await shot('home');
    c.read(navProvider.notifier).go(Sec.treasury);
    await shot('cash');
    showPriceManager(ctx);
    await shot('prices');
    close();
    c.read(navProvider.notifier).go(Sec.accounting, 4);
    await shot('trial');
    c.read(navProvider.notifier).go(Sec.home);
    showInvoiceDialog(ctx, 'sale');
    await shot('sales-invoice');
    close();
    await settleUi(t);
    c.read(navProvider.notifier).go(Sec.purchases);
    await shot('purchases');
    showVoucherDialog(ctx, 'receipt');
    await shot('receipt');
    close();
    await settleUi(t);
    c.read(statementTargetProvider.notifier).set(cust);
    c.read(navProvider.notifier).go(Sec.accounts, 1);
    await shot('statement');
    c.read(navProvider.notifier).go(Sec.reports);
    await shot('reports');
    c.read(navProvider.notifier).go(Sec.sales);
    await settleUi(t);
    final head = find.text('التاريخ');
    if (head.evaluate().isNotEmpty) {
      await t.tapAt(t.getCenter(head.first), buttons: kSecondaryButton);
      await shot('filter-menu');
      close();
      await settleUi(t);
    }
    showDialog<void>(
      context: ctx,
      builder: (_) => Dialog.fullscreen(
        child: Designer(
          store: sv.templates,
          template: builtinTemplates.first.build(),
          name: 'A4 قياسي',
          kind: anyKind,
        ),
      ),
    );
    await shot('designer');
    close();
    await settleUi(t);
    late String code;
    await t.runAsync(() async {
      final doc = await invoiceDoc(sv, invoice);
      code = (await sv.issues.seal(doc.seal!))['document.qr']!;
    });
    showVerification(ctx);
    await settleUi(t);
    await t.enterText(find.byType(TextField).last, code);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await shot('verification');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 7));
  });
}
