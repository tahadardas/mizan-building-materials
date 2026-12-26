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

  /// [adjusted] = false: Accounting Period Profit — original cost on the sale
  /// date plus every cost adjustment recognised inside [from,to].
  /// [adjusted] = true: Adjusted Invoice Profit — sales of the period carrying
  /// all their cost adjustments up to [to]. The two views are never mixed.
  Future<List<DRow>> byProduct({
    required String from,
    required String to,
    int? productId,
    String like = '%',
    bool adjusted = false,
  }) async {
    const sel =
        'SELECT v.id vid, i.product_id pid, pr.name name, v.doc_type dt, v.rate rate, '
        'i.qty_base qb, i.line_total lt, i.alloc_discount ad, i.cost_value cv, i.unit_cost_base uc '
        'FROM invoice_items i JOIN invoices v ON v.id=i.invoice_id JOIN products pr ON pr.id=i.product_id '
        "WHERE v.doc_type IN ('sale','sale_return') AND v.status IN ('posted','cancelled') AND v.number>0 AND EXISTS(SELECT 1 FROM journal_entries o WHERE o.source_type='invoice' AND o.source_id=v.id AND o.kind='orig') "
        'AND EXISTS(SELECT 1 FROM invoice_items x JOIN products y ON y.id=x.product_id WHERE x.invoice_id=v.id AND (? IS NULL OR x.product_id=?) AND has(y.name,?)) ';
    final acc = <int, Map<String, Object>>{};
    Map<String, Object> slot(int pid, Object name) =>
        acc.putIfAbsent(pid, () => {'name': name, 'q': 0, 'rev': 0, 'cost': 0});
    final wanted = <int>{
      for (final r in await db.q(
        'SELECT id FROM products WHERE (? IS NULL OR id=?) AND name LIKE ?',
        [productId, productId, like],
      ))
        r['id'] as int,
    };
    Future<void> leg(List<DRow> rs, int sign) async {
      // each document's base value is split over its lines, so that the lines
      // add up to what the ledger holds instead of being rounded one by one
      final docs = <int, List<DRow>>{};
      for (final r in rs) {
        docs.putIfAbsent(r['vid'] as int, () => []).add(r);
      }
      final revenue = <DRow, int>{};
      for (final lines in docs.values) {
        final nets = [
          for (final r in lines) (r['lt'] as int) - (r['ad'] as int),
        ];
        final shares = Fx.largestRemainder(
          Fx.toBase(
            nets.fold<int>(0, (a, b) => a + b),
            lines.first['rate'] as int,
          ),
          nets,
        );
        for (var k = 0; k < lines.length; k++) {
          revenue[lines[k]] = shares[k];
        }
      }
      for (final r in rs) {
        if (!wanted.contains(r['pid'])) continue;
        final isReturn = r['dt'] == 'sale_return';
        final s = sign * (isReturn ? -1 : 1);
        final rev = revenue[r]!;
        var cost = r['cv'] as int;
        if (cost == 0)
          cost = Fx.mulDiv(r['uc'] as int, r['qb'] as int, Fx.qScale);
        final m = slot(r['pid'] as int, r['name']!);
        m['q'] = (m['q'] as int) + s * (r['qb'] as int);
        m['rev'] = (m['rev'] as int) + s * rev;
        m['cost'] = (m['cost'] as int) + s * cost;
      }
    }

    // original leg (document date), then reversal leg (accounting date of the
    // reversing journal entry, not the cancellation timestamp)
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
        "${sel}AND v.status='cancelled' AND v.number>0 AND COALESCE((SELECT date FROM journal_entries WHERE source_type='invoice' AND source_id=v.id AND kind='reversal'),substr(v.cancelled_at,1,10)) BETWEEN ? AND ?",
        [productId, productId, like, from, to],
      ),
      -1,
    );
    // cost adjustments (kept apart from the original item cost)
    final adj = adjusted
        ? await db.q(
            "SELECT ca.product_id pid, pr.name name, COALESCE(SUM(ca.amount),0) a FROM cost_adjustments ca JOIN invoice_items i ON i.id=ca.invoice_item_id JOIN invoices v ON v.id=i.invoice_id JOIN products pr ON pr.id=ca.product_id WHERE ca.account='5100' AND v.doc_type='sale' AND v.status='posted' AND v.date BETWEEN ? AND ? AND ca.date<=? AND (? IS NULL OR ca.product_id=?) AND has(pr.name,?) GROUP BY ca.product_id",
            [from, to, to, productId, productId, like],
          )
        : await db.q(
            'SELECT ca.product_id pid, pr.name name, COALESCE(SUM(ca.amount),0) a FROM cost_adjustments ca JOIN products pr ON pr.id=ca.product_id WHERE ca.account=\'5100\' AND ca.date BETWEEN ? AND ? AND (? IS NULL OR ca.product_id=?) AND has(pr.name,?) GROUP BY ca.product_id',
            [from, to, productId, productId, like],
          );
    for (final r in adj) {
      final m = slot(r['pid'] as int, r['name']!);
      m['cost'] = (m['cost'] as int) + (r['a'] as int);
    }
    final status = await costStatus(from: from, to: to);
    final out = [
      for (final e in acc.entries)
        {
          'product_id': e.key,
          'name': e.value['name'],
          'q': e.value['q'],
          'rev': e.value['rev'],
          'cost': e.value['cost'],
          'profit': (e.value['rev'] as int) - (e.value['cost'] as int),
          'provisional': status.containsKey(e.key),
          'status': status[e.key]?.join('، ') ?? 'مؤكدة',
        },
    ]..sort((a, b) => (b['profit'] as int).compareTo(a['profit'] as int));
    return out;
  }

  static const negativeCost = 'مؤقتة: بيع بالسالب';
  static const grniCost = 'مؤقتة: استلام غير مفوتر';
  static const reviewCost = 'تحتاج مراجعة: استثناء تاريخي';

  /// Products whose cost of goods sold in [from, to] is not final yet, with the
  /// reasons. A receipt still unbilled blends its provisional cost into every
  /// sale from its date on (moving average).
  Future<Map<int, List<String>>> costStatus({
    required String from,
    required String to,
  }) async {
    final out = <int, List<String>>{};
    Future<void> add(
      String reason,
      String sql, [
      List<Object?> a = const [],
    ]) async {
      for (final r in await db.q(sql, a)) {
        final list = out.putIfAbsent(r['pid'] as int, () => []);
        if (!list.contains(reason)) list.add(reason);
      }
    }

    await add(
      negativeCost,
      "SELECT DISTINCT product_id pid FROM negative_stock_layers WHERE status IN ('open','partial') AND sale_date BETWEEN ? AND ?",
      [from, to],
    );
    // sold negative BEFORE the trip arrived, then covered by it: still
    // provisional until that receipt is billed
    await add(
      grniCost,
      "SELECT DISTINCT l.product_id pid FROM negative_stock_layers l JOIN negative_stock_settlements s ON s.layer_id=l.id AND s.in_source_type='trip' JOIN goods_receipts g ON g.trip_id=s.in_source_id AND g.product_id=l.product_id WHERE g.status IN ('unbilled','partial') AND l.sale_date BETWEEN ? AND ?",
      [from, to],
    );
    await add(
      grniCost,
      "SELECT DISTINCT g.product_id pid FROM goods_receipts g WHERE g.status IN ('unbilled','partial') AND EXISTS(SELECT 1 FROM inventory_movements m WHERE m.product_id=g.product_id AND m.type='sale' AND m.date>=g.receipt_date AND m.date BETWEEN ? AND ?)",
      [from, to],
    );
    await add(
      reviewCost,
      "SELECT DISTINCT CAST(substr(ref,9) AS INTEGER) pid FROM migration_exceptions WHERE status<>'resolved' AND ref LIKE 'product:%'",
    );
    return out;
  }
}
