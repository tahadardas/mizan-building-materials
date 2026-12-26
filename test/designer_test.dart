// The designer: its model, and one pass through the screen as the user goes.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/app/theme.dart';
import 'package:mizan/core/printing/template.dart';
import 'package:mizan/features/designer/designer_model.dart';
import 'package:mizan/features/designer/templates_page.dart';

import 'core_test.dart' hide main;
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('align, distribute, paste and undo', () {
    final m = DesignerModel(Template());
    for (var i = 0; i < 3; i++) {
      m.add(ElementType.rect, Band.body);
      m.chosen.single.x = i * i * 40.0;
    }
    m.selectAll();
    m.distribute(across: true);
    final x = [for (final e in m.template.elements) e.x];
    expect(x[1] - x[0], x[2] - x[1]);
    m.align(Edge.left);
    expect({for (final e in m.template.elements) e.x}, {0.0});
    m.duplicate();
    expect(m.template.elements, hasLength(6));
    m.undo();
    expect(m.template.elements, hasLength(3));
    m.undo();
    expect(m.template.elements[1].x, x[1]);
    m.redo();
    expect(m.template.elements[1].x, 0);
    m.template.elements.first.locked = true;
    m.selected
      ..clear()
      ..add(0);
    m.delete();
    expect(m.template.elements, hasLength(3));
  });

  testWidgets('a ready template is changed, saved and made the default', (
    t,
  ) async {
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
          home: const Scaffold(body: PrintTemplatesPage()),
        ),
      ),
    );
    await settleUi(t);
    await t.tap(find.text('A4 قياسي'));
    await settleUi(t);
    await t.tap(find.widgetWithText(ListTile, 'مستطيل'));
    await settleUi(t);
    expect(find.text('مستطيل — قبل الجدول'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settleUi(t);
    await t.tap(find.text('حفظ (Ctrl+S)'));
    await settleUi(t);
    await t.tap(find.text('موافق'));
    await settleUi(t);
    await t.tap(find.byTooltip('إغلاق'));
    await settleUi(t);

    final saved = (await t.runAsync(sv.templates.list))!.single;
    final rect = Template.decode(
      saved.json,
    ).elements.lastWhere((e) => e.type == ElementType.rect);
    expect((rect.x, rect.y), (1.0, 1.0));
    expect(saved.name, 'A4 قياسي');
    await t.tap(find.byTooltip('اجعله الافتراضي'));
    await settleUi(t);
    expect((await t.runAsync(sv.templates.list))!.single.isDefault, isTrue);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 7));
  });
}
