import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'core_test.dart' hide main;

void main() {
  Future<void> Function() settleOf(WidgetTester tester) => () async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  };

  testWidgets('a price never follows the product or currency that left', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await setup();
      await db.ins(
        "INSERT INTO product_prices(product_id,unit_id,currency_code,kind,price) VALUES($sand,$m3,'USD','retail',120000)",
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
          builder: (x, ch) =>
              Directionality(textDirection: TextDirection.rtl, child: ch!),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showInvoiceDialog(ctx, 'sale'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    final settle = settleOf(tester);
    await tester.tap(find.text('open'));
    await settle();
    final product = find.widgetWithText(TextField, 'المادة');
    Future<void> choose(String name) async {
      await tester.tap(product);
      await tester.enterText(product, name);
      await settle();
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await settle();
    }

    TextField price() => tester.widget<TextField>(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.labelText ?? '').startsWith('السعر'),
      ),
    );

    await choose('الرمل');
    expect(price().controller!.text, '12');
    await choose('البحص');
    expect(price().controller!.text, '');
    expect(price().decoration!.labelText, 'السعر غير محدد');

    // a typed amount survives a refused currency change
    await tester.enterText(find.widgetWithText(TextField, 'الخصم'), '100');
    await tester.tap(find.text('USD').first);
    await settle();
    await tester.tap(find.text('SYP').last);
    await settle();
    expect(find.textContaining('سيمسح المبالغ'), findsOneWidget);
    await tester.tap(find.text('رجوع'));
    await settle();
    expect(find.text('100'), findsOneWidget);
    expect(find.text('SYP'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
