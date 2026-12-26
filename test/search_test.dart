import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/widgets/fields.dart';

void main() {
  const all = [
    Opt(1, 'محمد أحمد الخطيب'),
    Opt(2, 'مهند علي'),
    Opt(3, 'طه'),
    Opt(4, 'محمود سعيد'),
  ];
  test('first two letters of each name part find the party', () {
    expect(searchOpts(all, 'مح اح').map((o) => o.id), [1]);
    expect(searchOpts(all, 'مح').map((o) => o.id).toSet(), {1, 4});
    expect(searchOpts(all, 'احمد').map((o) => o.id), [1]);
    expect(searchOpts(all, 'خطيب').map((o) => o.id), [1]);
    expect(searchOpts(all, 'zzz'), isEmpty);
  });
  test('normalises hamza forms', () {
    expect(searchOpts(all, 'احمد').first.id, 1);
    expect(searchOpts(all, 'أحمد').first.id, 1);
  });

  testWidgets('Picker: typing filters, arrows move, Enter selects', (
    tester,
  ) async {
    Opt? got;
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Picker(label: 'x', options: all, onChanged: (o) => got = o),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'مح');
    await tester.pumpAndSettle();
    expect(find.text('محمد أحمد الخطيب'), findsOneWidget);
    expect(find.text('محمود سعيد'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(got?.id, 4);
  });

  testWidgets('Esc closes a dialog even before any field is focused', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () => showDialog(
              context: c,
              barrierDismissible: false,
              builder: (dc) => KeyScope(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): () =>
                      Navigator.pop(dc),
                },
                child: const Dialog(
                  child: SizedBox(width: 200, height: 100, child: Text('dlg')),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('dlg'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('dlg'), findsNothing);
  });
}
