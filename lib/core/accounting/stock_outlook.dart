import '../database/app_database.dart';
import '../fixed.dart';
import 'internal_freight.dart';

/// Adds to each balance row what the stock would fetch at the average price it
/// has been sold for, and what that leaves over its cost (freight included).
/// A material never sold gets neither.
/// Each row with the average cost of its stock. Computed here, not in SQL:
/// there `value * 10000` leaves the integers past 92 billion.
List<DRow> withAverage(List<DRow> rows) => [
  for (final r in rows)
    {
      ...r,
      'avg': (r['qty'] as int) > 0
          ? Fx.mulDiv(r['value'] as int, Fx.qScale, r['qty'] as int)
          : 0,
    },
];

Future<List<DRow>> withSaleOutlook(
  AppDatabase db,
  List<DRow> rows, {
  String asOf = '9999-12-31',
}) async {
  final money = <int, int>{}, qty = <int, int>{};
  for (final r in await db.q(
    'SELECT i.product_id p, v.rate, SUM(i.line_total-i.alloc_discount) t, SUM(i.qty_base) q '
    'FROM invoice_items i JOIN invoices v ON v.id=i.invoice_id '
    "WHERE v.doc_type='sale' AND v.status='posted' AND v.date<=? GROUP BY i.product_id, v.rate",
    [asOf],
  )) {
    final p = r['p'] as int;
    money[p] = (money[p] ?? 0) + Fx.toBase(r['t'] as int, r['rate'] as int);
    qty[p] = (qty[p] ?? 0) + (r['q'] as int);
  }
  return [
    for (final r in rows)
      () {
        final sold = qty[r['id']] ?? 0;
        if (sold <= 0) return r;
        final price = Fx.mulDiv(money[r['id']]!, Fx.qScale, sold);
        final have = r['qty'] as int;
        final worth = have > 0 ? Fx.mulDiv(price, have, Fx.qScale) : 0;
        return <String, Object?>{
          ...r,
          'sale_avg': price,
          if (have > 0) 'sale_value': worth,
          if (have > 0) 'profit': worth - (r['value'] as int),
        };
      }(),
  ];
}

/// The stock at the end of [asOf]: what it cost, and what it would leave if all
/// of it sold at the average price. A material never sold leaves nothing, but
/// the own-truck freight held in any stock comes back once it is sold.
/// Nothing of this is profit until the sale happens.
Future<({int cost, int profit})> stockExpectation(
  AppDatabase db,
  String asOf,
) async {
  final rows = await db.q(
    'SELECT product_id id, SUM(qty_base) qty, SUM(value_base) value FROM inventory_movements WHERE date<=? GROUP BY product_id',
    [asOf],
  );
  var value = 0, gain = 0;
  for (final r in await withSaleOutlook(db, rows, asOf: asOf)) {
    value += r['value'] as int;
    gain += (r['profit'] as int?) ?? 0;
  }
  final held = await unrealizedFreight(db, asOf);
  return (cost: value - held, profit: gain + held);
}
