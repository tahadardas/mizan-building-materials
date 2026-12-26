// One invoice is one load in the log; sub-lines are not numbered records.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mizan/core/accounting/trading_service.dart';
import 'package:mizan/core/widgets/grid.dart';
import 'package:mizan/core/widgets/grid_layout.dart';

import 'core_test.dart' hide main;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('two materials on one invoice are one load', () async {
    await setup();
    final truck = await db.ins(
      "INSERT INTO equipment(code,name) VALUES('T1','تريلا')",
    );
    ItemInput line(int p) =>
        ItemInput(productId: p, unitId: m3, qty: d('10'), unitPrice: d('5'));
    final id = await sv.trading.saveAndPost(
      InvoiceInput(
        docType: 'purchase',
        date: '2026-02-02',
        currency: 'USD',
        rate: r1,
        contactId: supp,
        items: [line(sand), line(gravel)],
      ),
    );
    await sv.trading.recordTrip(id, truck);
    await sv.trading.recordTrip(id, truck);
    final trips = await db.q('SELECT * FROM equipment_trips');
    expect(trips, hasLength(1));
    expect(trips.single['trips_count'], 1);
    expect(trips.single['product_id'], isNull);
    expect(trips.single['qty_actual'], d('20'));
  });

  testWidgets('a detail line takes no number of its own', (t) async {
    // the saved layout of a list with row numbers on
    GridStore.load = (_) async => (GridLayout()..numbers = true).encode();
    addTearDown(() => GridStore.load = null);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: DataGrid(
              cols: const [Col('الاسم', 'n')],
              detail: (_) => const Text('تفصيل'),
              rows: const [
                {'n': 'أ'},
                {'_line': true},
                {'n': 'ب'},
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsNothing);
  });
}
