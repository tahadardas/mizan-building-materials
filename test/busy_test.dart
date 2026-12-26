// Waiting is visible, and closing the app never loses the open work.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/app/providers.dart';
import 'package:mizan/core/widgets/busy.dart';
import 'package:mizan/features/sales/invoice_dialog.dart';
import 'package:mizan/main.dart';
import 'core_test.dart' hide main;
import 'ui_audit_test.dart' show settle, close;

Widget host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('a running action spins and cannot be started twice', (t) async {
    final done = Completer<void>();
    var runs = 0;
    await t.pumpWidget(
      host(
        BusyButton(
          icon: Icons.print,
          label: 'طباعة',
          onPressed: () {
            runs++;
            return done.future;
          },
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await t.tap(find.text('طباعة'));
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await t.tap(find.text('طباعة'), warnIfMissed: false);
    expect(runs, 1);
    done.complete();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.print), findsOneWidget);
  });

  testWidgets('no spinner while the action waits for an answer', (t) async {
    await t.pumpWidget(
      host(
        Builder(
          builder: (c) => BusyButton(
            label: 'حفظ',
            onPressed: () => showDialog<void>(
              context: c,
              builder: (_) => const AlertDialog(content: Text('متابعة؟')),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('حفظ'));
    // would never settle with a spinner turning behind the question
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('a long job covers the window and uncovers it when done', (
    t,
  ) async {
    final done = Completer<int>();
    late Future<int> result;
    await t.pumpWidget(
      host(
        Builder(
          builder: (c) => TextButton(
            onPressed: () =>
                result = blocking(c, 'جارٍ النسخ…', () => done.future),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('جارٍ النسخ…'), findsOneWidget);
    await t.tapAt(const Offset(5, 5));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('جارٍ النسخ…'), findsOneWidget);
    done.complete(7);
    await t.pumpAndSettle();
    expect(find.text('جارٍ النسخ…'), findsNothing);
    expect(await result, 7);
  });

  testWidgets('refusing to close the app leaves the database open', (t) async {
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
        child: const MizanApp(firstRun: false),
      ),
    );
    await settle(t);
    unawaited(
      showInvoiceDialog(t.element(find.byType(Scaffold).first), 'sale'),
    );
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'التاريخ'), '2026-01-15');
    await settle(t);
    final exit = t.binding.handleRequestAppExit();
    await settle(t);
    await t.tap(find.text('رجوع'));
    await settle(t);
    expect((await exit).name, 'cancel');
    final rows = await t.runAsync(() => db.q('SELECT COUNT(*) c FROM users'));
    expect(rows, isNotEmpty);
    await close(t);
  });

  test('a failed daily backup is reported, not swallowed', () async {
    await setup();
    final blocker = File('${Directory.systemTemp.path}/mz-not-a-folder')
      ..writeAsStringSync('x');
    addTearDown(blocker.deleteSync);
    await sv.accounting.setSetting('backup_dir', '${blocker.path}/inside');
    await expectLater(sv.backup.autoOnStart(), throwsA(anything));
  });
}
