import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/widgets/screen_keys.dart';

void main() {
  testWidgets('Ctrl+N and Ctrl+F act on the screen, never behind a dialog', (
    tester,
  ) async {
    var created = 0;
    final search = FocusNode();
    addTearDown(search.dispose);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScreenKeys(
            onNew: () => created++,
            search: search,
            child: Builder(
              builder: (c) {
                ctx = c;
                return TextField(focusNode: search);
              },
            ),
          ),
        ),
      ),
    );
    Future<void> ctrl(LogicalKeyboardKey k) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(k);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await ctrl(LogicalKeyboardKey.keyF);
    expect(search.hasFocus, isTrue);
    await ctrl(LogicalKeyboardKey.keyN);
    expect(created, 1);
    showDialog<void>(context: ctx, builder: (_) => const Dialog());
    await tester.pumpAndSettle();
    await ctrl(LogicalKeyboardKey.keyN);
    expect(created, 1);
  });
}
