import '../database/app_database.dart';
import '../fixed.dart';

/// One source of truth for product profitability (card, report, dashboard).
/// Net sales = sales - discounts - sales returns; net cost uses the ACTUAL
/// cost value of each item (already corrected by negative-stock settlements).
/// Cancelled documents stay in their original period and are reversed on the
/// cancellation date.
class ProfitService {
  ProfitService(this.db);
  final AppDatabase db;

  Future<List<DRow>> byProduct({
    required String from,
    required String to,
    int? productId,
    String like = '%',
  }) async {
    const sel =
        'SELECT i.product_id pid, pr.name name, v.doc_type dt, v.rate rate, '
        'i.qty_base qb, i.line_total lt, i.alloc_discount ad, i.cost_value cv, i.unit_cost_base uc '
        'FROM invoice_items i JOIN invoices v ON v.id=i.invoice_id JOIN products pr ON pr.id=i.product_id '
        "WHERE v.doc_type IN ('sale','sale_return') AND v.status IN ('posted','cancelled') "
        'AND (? IS NULL OR i.product_id=?) AND pr.name LIKE ? ';
    final acc = <int, Map<String, Object>>{};
    Future<void> leg(List<DRow> rs, int sign) async {
      for (final r in rs) {
        final isReturn = r['dt'] == 'sale_return';
        final s = sign * (isReturn ? -1 : 1);
        final net = (r['lt'] as int) - (r['ad'] as int);
        final rev = Fx.toBase(net, r['rate'] as int);
        var cost = r['cv'] as int;
        if (cost == 0)
          cost = Fx.mulDiv(r['uc'] as int, r['qb'] as int, Fx.qScale);
        final m = acc.putIfAbsent(
          r['pid'] as int,
          () => {'name': r['name']!, 'q': 0, 'rev': 0, 'cost': 0},
        );
        m['q'] = (m['q'] as int) + s * (r['qb'] as int);
        m['rev'] = (m['rev'] as int) + s * rev;
        m['cost'] = (m['cost'] as int) + s * cost;
      }
    }

    // original leg (document date), then reversal leg (cancellation date)
    await leg(
      await db.q('${sel}AND v.date BETWEEN ? AND ?', [
        productId,
        productId,
        like,
        from,
        to,
      ]),
      1,
    );
    await leg(
      await db.q(
        "${sel}AND v.status='cancelled' AND substr(v.cancelled_at,1,10) BETWEEN ? AND ?",
        [productId, productId, like, from, to],
      ),
      -1,
    );
    final prov = await db.q(
      "SELECT DISTINCT product_id FROM negative_stock_layers WHERE status IN ('open','partial')",
    );
    final provSet = {for (final r in prov) r['product_id'] as int};
    final out = [
      for (final e in acc.entries)
        {
          'product_id': e.key,
          'name': e.value['name'],
          'q': e.value['q'],
          'rev': e.value['rev'],
          'cost': e.value['cost'],
          'profit': (e.value['rev'] as int) - (e.value['cost'] as int),
          'provisional': provSet.contains(e.key),
        },
    ]..sort((a, b) => (b['profit'] as int).compareTo(a['profit'] as int));
    return out;
  }
}
