import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'core_test.dart' hide main;
import 'support.dart';

void main() {
  testWidgets('a sale by keyboard: stock, totals, next line, guarded close', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(setup);
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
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
    Future<void> settle() async {
      await settleUi(tester);
    }

    Future<void> key(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await settle();
    }

    Future<void> typeAndEnter(String text) async {
      tester.testTextInput.enterText(text);
      await settle();
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await settle();
    }

    String focusedLabel() {
      final f = FocusManager.instance.primaryFocus!.context!;
      return f
              .findAncestorWidgetOfExactType<TextField>()
              ?.decoration
              ?.labelText ??
          '';
    }

    await tester.tap(find.text('open'));
    await settle();
    expect(focusedLabel(), 'المادة');
    await typeAndEnter('رمل');
    expect(find.text('المتوقع'), findsOneWidget); // fixed column header
    await tester.enterText(find.widgetWithText(TextField, 'الكمية'), '2');
    await tester.enterText(find.widgetWithText(TextField, 'السعر'), '15');
    await settle();
    expect(find.textContaining('(سالب)'), findsOneWidget);
    expect(find.textContaining('\u206830.00 USD\u2069'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await settle();
    // a second, empty line now holds the keyboard on its product
    expect(find.widgetWithText(TextField, 'السعر'), findsNWidgets(2));
    expect(focusedLabel(), 'المادة');
    await key(LogicalKeyboardKey.insert);
    expect(find.widgetWithText(TextField, 'السعر'), findsNWidgets(2));
    // the new line's product list is open: the first Esc only closes it
    await key(LogicalKeyboardKey.escape);
    expect(find.textContaining('غير محفوظة'), findsNothing);
    await key(LogicalKeyboardKey.escape);
    expect(find.textContaining('غير محفوظة'), findsOneWidget);
    // Esc again backs out of the question, the invoice and its input stay
    await key(LogicalKeyboardKey.escape);
    expect(find.textContaining('غير محفوظة'), findsNothing);
    expect(find.text('إغلاق (Esc)'), findsOneWidget);

    // rows copied from a spreadsheet: material, quantity, price
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? <String, dynamic>{'text': 'بحص\t3\t7\r\nمجهول\t1'}
          : null,
    );
    await key(LogicalKeyboardKey.escape);
    await tester.ensureVisible(find.text('لصق من Excel'));
    await settle();
    await tester.tap(find.text('لصق من Excel'));
    await settle();
    expect(find.textContaining('مجهول'), findsOneWidget);
    // 2 × 15 and 3 × 7
    expect(find.textContaining('51.00 USD'), findsWidgets);
    final qty = find.widgetWithText(TextField, 'الكمية');
    expect(qty, findsNWidgets(2));
    // the arrows move between lines within a column
    await tester.tap(qty.last);
    await settle();
    await key(LogicalKeyboardKey.arrowUp);
    String focusedText() => FocusManager.instance.primaryFocus!.context!
        .findAncestorWidgetOfExactType<TextField>()!
        .controller!
        .text;
    expect(focusedText(), '2');
    await key(LogicalKeyboardKey.arrowDown);
    expect(focusedText(), '3');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
