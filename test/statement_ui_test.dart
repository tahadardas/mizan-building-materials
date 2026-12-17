import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/widgets/common.dart' show fmtMoney;
import 'package:mizan/features/contacts/accounts_screen.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'core_test.dart' hide main;

void main() {
  testWidgets('statement lists items and double-click opens the editable doc', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final today = DateTime.now().toIso8601String().substring(0, 10);
    await tester.runAsync(() async {
      await setup();
      await sv.accounting.setSetting('allow_negative_stock', '1');
      await sv.trading.saveAndPost(purchase(sand, m3, '50', '4', paid: '200'));
      await sv.trading.saveAndPost(
        purchase(gravel, m3, '50', '4', paid: '200'),
      );
      await sv.trading.saveAndPost(
        InvoiceInput(
          docType: 'sale',
          date: today,
          currency: 'USD',
          contactId: cust,
          items: [
            ItemInput(
              productId: sand,
              unitId: m3,
              qty: d('5'),
              unitPrice: d('11'),
            ),
            ItemInput(
              productId: gravel,
              unitId: m3,
              qty: d('2'),
              unitPrice: d('13'),
            ),
          ],
        ),
      );
    });
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    c.read(statementTargetProvider.notifier).set(cust);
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
          home: const Scaffold(body: StatementView()),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    // the ledger layout: one money line per movement, materials under it
    for (final t in [
      'المستند',
      'البيان',
      'مدين',
      'دائن',
      'الرصيد',
      'رصيد سابق',
    ]) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    for (final t in ['الرمل: 5 م³', 'البحص: 2 م³']) {
      expect(find.textContaining(t), findsOneWidget, reason: t);
    }
    for (final t in ['الكمية', 'القيمة', 'أعمار الدين:', 'نوع المستند']) {
      expect(find.textContaining(t), findsNothing, reason: t);
    }
    // 5*11 + 2*13 = 81 owed by him, said in words
    expect(find.text('المجموع'), findsOneWidget);
    expect(
      find.textContaining('${fmtMoney(d('81'), 'USD')} USD (عليه لنا)'),
      findsOneWidget,
    );
    // ageing and the other choices live behind one button
    await tester.tap(find.text('خيارات الكشف'));
    await settle();
    await tester.tap(find.text('إظهار أعمار الدين'));
    await settle();
    await tester.tap(find.text('تم'));
    await settle();
    expect(find.textContaining('أعمار الدين:'), findsOneWidget);
    final row = find.textContaining('البحص: 2');
    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(row);
    await settle();
    expect(
      tester.widget<InvoiceDialog>(find.byType(InvoiceDialog)).correct,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 10));
    await tester.runAsync(() => db.close());
  });
}
