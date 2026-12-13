// The window is named after the business in the settings.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/main.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show settle, close;

void main() {
  testWidgets('the window title follows the center name, also after a change', (
    t,
  ) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final titles = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('mizan/window'),
      (call) async {
        titles.add(call.arguments as String);
        return null;
      },
    );
    await t.runAsync(setup);
    final c = ProviderContainer(
      overrides: [servicesProvider.overrideWithValue(sv)],
    );
    c.read(sessionProvider.notifier).set(sv.session);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MizanApp(firstRun: false, centerName: 'مركز الأول'),
      ),
    );
    await settle(t);
    expect(titles, ['ميزان - مركز الأول']);

    c.read(navProvider.notifier).go(Sec.settings, 0);
    await settle(t);
    await t.enterText(
      find.widgetWithText(TextField, 'اسم المركز'),
      'مركز الثاني',
    );
    await t.tap(find.widgetWithText(FilledButton, 'حفظ'));
    await settle(t);
    expect(titles.last, 'ميزان - مركز الثاني');
    await close(t);
  });
}
