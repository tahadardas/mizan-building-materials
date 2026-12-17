import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/database/app_database.dart';
import 'package:mizan/core/widgets/grid.dart';

void main() {
  List<DRow> rows(Iterable<int> ids) => [
    for (final i in ids) {'id': i, 'name': 'سطر $i'},
  ];

  Future<List<int>> pump(
    WidgetTester tester,
    List<DRow> data, {
    double width = 600,
  }) async {
    final opened = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                height: 300,
                child: DataGrid(
                  cols: const [
                    Col('الاسم', 'name'),
                    Col('الرقم', 'id', type: CT.int_),
                  ],
                  rows: data,
                  onOpen: (r) => opened.add(r['id'] as int),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return opened;
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  Future<void> click(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('End, Home and paging keep the selected row on screen', (
    tester,
  ) async {
    final opened = await pump(tester, rows(List.generate(100, (i) => i + 1)));
    await click(tester, 'سطر 1');
    await press(tester, LogicalKeyboardKey.end);
    expect(find.text('سطر 100'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.enter);
    await press(tester, LogicalKeyboardKey.home);
    expect(find.text('سطر 1'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.pageDown);
    await press(tester, LogicalKeyboardKey.enter);
    for (var i = 0; i < 20; i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
    }
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened.first, 100);
    expect(opened[1], greaterThan(3));
    expect(find.text('سطر ${opened.last}'), findsOneWidget);
    expect(opened.last, opened[1] + 20);
  });

  testWidgets('the selection follows the record when the rows change', (
    tester,
  ) async {
    await pump(tester, rows([1, 2, 3]));
    await click(tester, 'سطر 2');
    final opened = await pump(tester, rows([3, 9, 2, 1]));
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [2]);
    final gone = await pump(tester, rows([7, 8]));
    await press(tester, LogicalKeyboardKey.enter);
    expect(gone, isEmpty);
  });

  testWidgets('a removed record hands the selection to its neighbour', (
    tester,
  ) async {
    await pump(tester, rows([1, 2, 3]));
    await click(tester, 'سطر 2');
    final opened = await pump(tester, rows([1, 3]));
    await press(tester, LogicalKeyboardKey.enter);
    expect(opened, [3]);
  });

  testWidgets('one click selects, two open once, right click offers open', (
    tester,
  ) async {
    final opened = await pump(tester, rows([1, 2]));
    await click(tester, 'سطر 2');
    expect(opened, isEmpty);
    await tester.tap(find.text('سطر 1'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.text('سطر 1'));
    await tester.pumpAndSettle();
    expect(opened, [1]);
    await tester.tap(find.text('سطر 2'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();
    expect(opened, [1, 2]);
  });

  testWidgets('a narrow grid scrolls sideways instead of crushing columns', (
    tester,
  ) async {
    await pump(tester, rows([1]), width: 150);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text('سطر 1')).width, greaterThan(20));
  });
}
