// The sales and purchases lists show each invoice with its materials under it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/widgets/common.dart' show stripBidi, today;
import 'package:mizan/features/purchases/invoices_screen.dart';
import 'core_test.dart' hide main;

void main() {
  for (final type in ['purchase', 'sale']) {
    testWidgets('each $type is followed by its materials and prices', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await setup();
        // there has to be stock before a sale
        if (type == 'sale') {
          await sv.trading.saveAndPost(
            purchase(sand, m3, '50', '8', contact: supp),
          );
          await sv.trading.saveAndPost(
            purchase(gravel, m3, '50', '5', contact: supp),
          );
        }
        await sv.trading.saveAndPost(
          InvoiceInput(
            docType: type,
            date: today(),
            currency: 'USD',
            rate: r1,
            contactId: type == 'sale' ? cust : supp,
            paid: 0,
            cashboxId: usdBox,
            items: [
              ItemInput(
                productId: sand,
                unitId: m3,
                qty: d('25'),
                unitPrice: d('9'),
              ),
              ItemInput(
                productId: gravel,
                unitId: m3,
                qty: d('4'),
                unitPrice: d('7'),
              ),
            ],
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
            home: Scaffold(
              body: Directionality(
                textDirection: TextDirection.rtl,
                child: InvoicesScreen(docType: type),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 80));
      }
      Finder text(String s) => find.textContaining(s, findRichText: true);
      expect(text('الرمل'), findsOneWidget);
      expect(text('البحص'), findsOneWidget);
      expect(text('25 متر مكعب'), findsOneWidget);
      expect(text('السعر 9.00'), findsOneWidget);
      expect(text('225.00'), findsOneWidget);
      // under the invoice line, and set in from its number
      // the number, not the date which also starts "2026-1"
      final number = tester.getTopRight(
        find.byWidgetPredicate(
          (w) => w is Text && stripBidi(w.data ?? '') == '2026-1',
        ),
      );
      final material = tester.getTopRight(text('الرمل'));
      expect(material.dy, greaterThan(number.dy));
      expect(material.dx, lessThan(number.dx - 30));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }
}
