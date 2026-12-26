import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/widgets/common.dart';
import 'package:mizan/core/widgets/fields.dart';

void main() {
  final people = [Opt(1, 'محمد أحمد', null, '0987080330'), Opt(2, 'خالد سعيد')];

  testWidgets('typing over a selection drops the record and blocks saving', (
    tester,
  ) async {
    Object? selected = 1;
    var saved = 0;
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (c, set) {
              ctx = c;
              return Picker(
                label: 'الزبون',
                options: people,
                value: selected,
                onChanged: (o) => set(() => selected = o?.id),
              );
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'خالد محمود');
    await tester.pumpAndSettle();
    expect(selected, isNull);
    expect(find.text('خالد محمود'), findsOneWidget); // not restored
    expect(find.textContaining('لا توجد نتائج'), findsOneWidget);
    expect(await guard(ctx, () async => saved++), isFalse);
    expect(saved, 0);
    await tester.pump(const Duration(seconds: 10));
    // emptied on purpose is a valid choice (cash customer)
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(await guard(ctx, () async => saved++), isTrue);
    expect(saved, 1);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('arrows keep the highlighted result visible; Enter takes it', (
    tester,
  ) async {
    final many = [for (var i = 1; i <= 30; i++) Opt(i, 'مادة $i')];
    Object? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Picker(
            label: 'المادة',
            options: many,
            onChanged: (o) => selected = o?.id,
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'ماد');
    await tester.pumpAndSettle();
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('مادة 21').hitTestable(), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(selected, 21);
  });

  test('search: word starts, hidden keys such as a phone', () {
    expect(searchOpts(people, 'مح اح').single.id, 1);
    expect(searchOpts(people, '0987').single.id, 1);
  });
}
