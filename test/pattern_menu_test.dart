// A saved sale pattern is a button of its own under «المبيعات».
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/shell.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/accounting/templates.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show settle, close;

void main() {
  testWidgets('the menu carries each sale pattern and opens it', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      await setup();
      await Templates.invoices(sv.accounting).save('مبيعات التريلا', {
        'type': 'sale',
        'currency': 'USD',
        'contact': cust,
        'desc': 'من النمط',
      });
    });
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildTheme(),
          builder: (x, ch) =>
              Directionality(textDirection: TextDirection.rtl, child: ch!),
          home: const Shell(),
        ),
      ),
    );
    await settle(t);
    await t.tap(find.text('مبيعات التريلا'));
    await settle(t);
    // the invoice window opened, filled from the pattern
    expect(find.text('من النمط'), findsOneWidget);
    await close(t);
  });
}
