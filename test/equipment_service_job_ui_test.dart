// The maintenance window: labour and parts add up to the total that is paid.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/features/equipment/equipment_dialogs.dart';
import 'core_test.dart' hide main;
import 'fast_entry_test.dart' show field, chord;
import 'ui_audit_test.dart' show settle, close;

void main() {
  testWidgets('an oil change is saved from its window', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.runAsync(setup);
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
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showMaintenanceDialog(ctx),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await settle(t);
    await t.enterText(field('اسم من قام بالصيانة'), 'أبو أحمد');
    await t.enterText(field('مركز الصيانة أو الميكانيكي'), 'ورشة الأمين');
    await t.enterText(field('القطع والزيوت المستبدلة'), 'زيت محرك وفلتر');
    await t.enterText(field('أجرة اليد'), '15');
    await t.enterText(field('ثمن القطع'), '40');
    await settle(t);
    expect(find.textContaining('55'), findsOneWidget);
    await chord(t);
    final r = await t.runAsync(() => db.q1('SELECT * FROM equipment_expenses'));
    expect(r!['kind'], 'oil');
    expect(r['amount'], d('55'));
    expect(r['labor'], d('15'));
    expect(r['workshop'], 'ورشة الأمين');
    await close(t);
  });
}
