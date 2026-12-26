// The center's own truck charges its freight to the goods it carries. Inside one
// business that charge earns nothing until the goods are sold: what still sits
// in stock is taken out of profit and out of stock value in every statement.
// The journal is left as it is; this is worked out from the stock movements, so
// a correction or a cancellation needs nothing more.
import 'dart:math' as math;

import '../database/app_database.dart';
import '../fixed.dart';

const unrealizedLabel = 'يُطرح: أجرة نقل داخلي لمواد لم تُبع';

class _Charge {
  _Charge(this.product, this.qty, this.freight);
  final int product, qty, freight;
}

/// Own-truck freight still inside the stock at the end of [asOf], in the base
/// currency. It follows the moving average: a sale takes its share with it.
Future<int> unrealizedFreight(AppDatabase db, String asOf) async {
  // a correction or a cancellation removes the freight as of its own date
  // from the cut-over date the charge is cost, not revenue: nothing to take out
  final from =
      (await db.q1(
            "SELECT svalue v FROM app_settings WHERE skey='own_freight_cost_from'",
          ))?['v']
          as String? ??
      '';
  final items = await db.q(
    'SELECT ii.id, ii.product_id p, ii.qty_base q, ii.alloc_freight f, i.date, '
    'i.currency_code cur, i.rate FROM invoice_items ii JOIN invoices i ON i.id=ii.invoice_id '
    "WHERE i.doc_type='purchase' AND i.freight_mode='own' AND ii.alloc_freight>0 AND i.date<=? "
    "AND (?='' OR i.date<?) "
    "AND (i.status='posted' OR (i.status='cancelled' AND EXISTS(SELECT 1 FROM journal_entries e "
    "WHERE e.source_type='invoice' AND e.source_id=i.id AND e.kind='reversal' AND e.date>?)))",
    [asOf, from, from, asOf],
  );
  if (items.isEmpty) return 0;
  final charges = {
    for (final r in items)
      r['id'] as int: _Charge(
        r['p'] as int,
        r['q'] as int,
        Fx.toBase(r['f'] as int, r['rate'] as int),
      ),
  };
  final products = {for (final c in charges.values) c.product};
  final moves = await db.q(
    'SELECT id, product_id p, date, type, qty_base q, source_type s, source_item_id item, reverses_id r '
    'FROM inventory_movements WHERE date<=? AND product_id IN (${products.join(',')}) '
    'ORDER BY date, id',
    [asOf],
  );
  // a movement and its reversal never happened, as far as this goes
  final undone = <int>{
    for (final m in moves)
      if (m['r'] != null) ...[m['r'] as int, m['id'] as int],
  };
  final arrived = {
    for (final m in moves)
      if (m['s'] == 'invoice' && !undone.contains(m['id'])) m['item'],
  };
  // goods received by trip before their invoice: the charge comes with the bill
  final billed = [
    for (final r in items)
      if (!arrived.contains(r['id']))
        (date: r['date'] as String, id: r['id'] as int),
  ]..sort((a, b) => a.date.compareTo(b.date));

  final qty = <int, int>{}, held = <int, int>{};
  final perUnit = <int, (int, int)>{}; // freight over quantity, last seen
  final taken = <int>{};
  var next = 0;

  void carry(int item, int onHand) {
    final c = charges[item]!;
    final inStock = math.max(0, math.min(onHand, c.qty));
    held[c.product] =
        (held[c.product] ?? 0) + Fx.mulDiv(c.freight, inStock, c.qty);
  }

  void remember(int p) {
    if ((qty[p] ?? 0) > 0) perUnit[p] = (held[p] ?? 0, qty[p]!);
  }

  void billUntil(String? date) {
    while (next < billed.length &&
        (date == null || billed[next].date.compareTo(date) < 0)) {
      final id = billed[next++].id;
      final p = charges[id]!.product;
      carry(id, qty[p] ?? 0);
      remember(p);
    }
  }

  for (final m in moves) {
    billUntil(m['date'] as String);
    if (undone.contains(m['id'])) continue;
    final p = m['p'] as int, q = m['q'] as int;
    final before = qty[p] ?? 0;
    qty[p] = before + q;
    if (q > 0) {
      final item = m['item'];
      if (m['s'] == 'invoice' && charges.containsKey(item)) {
        if (taken.add(item as int)) carry(item, qty[p]!);
      } else if (m['type'] == 'sale_return' && perUnit[p] != null) {
        // returned goods come back at a cost that had the charge in it
        held[p] = (held[p] ?? 0) + Fx.mulDiv(perUnit[p]!.$1, q, perUnit[p]!.$2);
      }
    } else if (q < 0) {
      final h = held[p] ?? 0;
      held[p] = before > 0 && qty[p]! > 0 ? h - Fx.mulDiv(h, -q, before) : 0;
    }
    remember(p);
  }
  billUntil(null);
  return held.values.fold<int>(0, (a, b) => a + b);
}

/// The day before [date] (yyyy-mm-dd).
String _dayBefore(String date) {
  final d = DateTime.tryParse('${date}T00:00:00Z');
  if (d == null) return date;
  return d.subtract(const Duration(days: 1)).toIso8601String().substring(0, 10);
}

/// What the period's profit must give back: positive when more freight sits in
/// stock at its end than at its start, negative when earlier charges were sold.
Future<int> deferredFreight(AppDatabase db, String from, String to) async =>
    await unrealizedFreight(db, to) -
    (from.compareTo('0001') < 0
        ? 0
        : await unrealizedFreight(db, _dayBefore(from)));
