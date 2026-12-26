// Gaps found by opening every screen: hours that could not be corrected, a
// silent button, a hidden trip cancel, raw names in the log, an old label.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/features/settings/audit_view.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show pumpShell, settle, close;

Future<void> goTo(WidgetTester t, int sec, int tab) async {
  final c = await pumpShell(t);
  c.read(navProvider.notifier).go(sec, tab);
  await settle(t);
}

Future<void> reload(WidgetTester t, int sec, int tab) async {
  final c = await pumpShell(t);
  c.read(navProvider.notifier).go(sec, tab);
  await settle(t);
}

Future<int> excavator() => id("SELECT id FROM equipment WHERE name='التركس'");

void main() {
  test('logged hours can be corrected and removed, leaving a trace', () async {
    await setupDeleting();
    final eq = await excavator();
    final h = await sv.equipment.logHours(eq, '2026-02-01', d('8'));
    await sv.equipment.updateHours(h, eq, '2026-02-02', d('6'), notes: 'x');
    final row = (await db.q1('SELECT * FROM equipment_hours WHERE id=?', [h]))!;
    expect(row['hours'], d('6'));
    expect(row['date'], '2026-02-02');
    expect(
      () => sv.equipment.updateHours(h, eq, '2026-02-02', 0),
      throwsA(anything),
    );
    await sv.equipment.deleteHours(h);
    expect(
      await db.q1('SELECT 1 FROM equipment_hours WHERE id=?', [h]),
      isNull,
    );
    expect(
      await id(
        "SELECT COUNT(*) FROM audit_logs WHERE entity='equipment_hours' AND act IN ('update','delete')",
      ),
      2,
    );
    await db.close();
  });

  testWidgets('a logged hours row offers edit and delete', (t) async {
    final c = await pumpShell(t);
    await t.runAsync(() async {
      await sv.equipment.logHours(await excavator(), '2026-02-01', d('8'));
    });
    c.read(navProvider.notifier).go(8, 2);
    await settle(t);
    await t.tap(find.textContaining('2026-02-01'), buttons: kSecondaryButton);
    await settle(t);
    expect(find.text('تعديل'), findsOneWidget);
    await t.tap(find.text('حذف'));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'تأكيد'));
    await settle(t);
    expect(find.textContaining('2026-02-01'), findsNothing);
    await close(t);
  });

  testWidgets('a trip row offers to cancel it', (t) async {
    final c = await pumpShell(t);
    await t.runAsync(() async {
      await sv.equipment.addTrip(
        equipmentId: await id("SELECT id FROM equipment WHERE name='التريلا'"),
        date: '2026-02-04',
        kind: 'inbound',
        productId: gravel,
        qtyActual: d('10'),
        tripCost: d('20'),
        currency: 'USD',
        estUnitCost: d('6'),
      );
    });
    c.read(navProvider.notifier).go(8, 1);
    await settle(t);
    await t.tap(find.textContaining('2026-02-04'), buttons: kSecondaryButton);
    await settle(t);
    expect(find.text('إلغاء النقلة'), findsOneWidget);
    await close(t);
  });

  testWidgets('computing wages with no worker says what is missing', (t) async {
    await goTo(t, 7, 2);
    await t.tap(find.text('احتساب'));
    await settle(t);
    expect(find.text('اختر العامل أولاً'), findsOneWidget);
    await close(t);
  });

  testWidgets('the partner report names the section as it is now', (t) async {
    await goTo(t, 6, 3);
    expect(find.textContaining('«الحسابات ← الشركاء»'), findsOneWidget);
    await close(t);
  });

  test('the audit log shows no internal names', () {
    final rows = auditRows([
      for (final e in ['equipment_rental', 'account', 'cash_closing'])
        {'ts': '2026-02-01T10:00:00', 'act': 'create', 'entity': e},
      {
        'ts': '2026-02-01T10:00:00',
        'act': 'update',
        'entity': 'settings',
        'entity_id': 'center',
      },
    ]);
    for (final r in rows) {
      expect('${r['ent_h']}', isNot(matches(RegExp('[a-z_]'))));
    }
    expect(rows.last['entity_id'], '');
  });
}
