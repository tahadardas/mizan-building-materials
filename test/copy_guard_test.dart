import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/widgets/grid.dart';

void main() {
  testWidgets('D09: a grid with no declared module cannot be copied', (
    t,
  ) async {
    final copied = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (c) async {
        if (c.method == 'Clipboard.setData') {
          copied.add((c.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    Future<void> pump(String? module) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DataGrid(
            copyModule: module,
            cols: const [Col('الكلفة', 'c')],
            rows: const [
              {'c': '77'},
            ],
          ),
        ),
      ),
    );
    Future<void> copy() async {
      await t.tap(find.text('77'), buttons: 2);
      await t.pumpAndSettle();
      await t.tap(find.text('نسخ السطر'));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 10));
    }

    await pump(null);
    await copy();
    expect(copied, isEmpty);
    // nothing wired to check the session: still nothing is copied
    await pump('products');
    await copy();
    expect(copied, isEmpty);
    DataGrid.copyAuthorizer = (_, _) async {};
    addTearDown(() => DataGrid.copyAuthorizer = null);
    await copy();
    expect(copied, ['77']);
  });
}
