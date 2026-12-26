import '../database/app_database.dart';
import '../fixed.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';

/// Negative-stock costing: a sale above the available balance opens a layer
/// (provisional cost). Incoming stock settles layers oldest-first (FIFO order
/// for settlement only; valuation stays moving average) and the cost difference
/// is posted as a value-only movement + a 5100/1100 journal entry.
class NegativeStockService {
  NegativeStockService(this.db, this.acc, this.inv);
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;

  Future<int> openLayer({
    required int productId,
    required int invoiceId,
    required int itemId,
    required String date,
    required int qty,
    required int cost,
    required String source,
  }) => db.ins(
    "INSERT INTO negative_stock_layers(product_id,source_invoice_id,source_invoice_item_id,sale_date,original_negative_qty,remaining_negative_qty,provisional_unit_cost,provisional_total_cost,remaining_provisional_cost,cost_source,status,created_at,created_by) VALUES(?,?,?,?,?,?,?,?,?,?,'open',?,?)",
    [
      productId,
      invoiceId,
      itemId,
      date,
      qty,
      qty,
      Fx.mulDiv(cost, Fx.qScale, qty),
      cost,
      cost,
      source,
      DateTime.now().toIso8601String(),
      acc.userId,
    ],
  );

  Future<int> openQty(int productId) => db.scalarInt(
    "SELECT COALESCE(SUM(remaining_negative_qty),0) FROM negative_stock_layers WHERE product_id=? AND status IN ('open','partial')",
    [productId],
  );

  /// Called BEFORE the incoming movement is posted. [qtyIn]/[actualValue] are
  /// the base-unit quantity and the actual (post-discount, incl. inbound
  /// freight) base-currency value of the receipt.
  Future<void> settle({
    required int productId,
    required int qtyIn,
    required int actualValue,
    required String date,
    required String inSourceType,
    required int inSourceId,
    int itemId = 0,
    String? docNo,
  }) async {
    if (qtyIn <= 0) return;
    final layers = await db.q(
      "SELECT * FROM negative_stock_layers WHERE product_id=? AND status IN ('open','partial') ORDER BY sale_date,id",
      [productId],
    );
    if (layers.isEmpty) return;
    final totalOpen = layers.fold<int>(
      0,
      (a, l) => a + (l['remaining_negative_qty'] as int),
    );
    final covered = qtyIn < totalOpen ? qtyIn : totalOpen;
    if (covered <= 0) return;
    final actualCovered = covered == qtyIn
        ? actualValue
        : Fx.mulDiv(actualValue, covered, qtyIn);
    // consume layers oldest first
    final takes = <(DRow, int)>[];
    var left = covered;
    for (final l in layers) {
      if (left <= 0) break;
      final q = (l['remaining_negative_qty'] as int) < left
          ? l['remaining_negative_qty'] as int
          : left;
      takes.add((l, q));
      left -= q;
    }
    final actuals = Fx.largestRemainder(actualCovered, [
      for (final t in takes) t.$2,
    ]);
    var diffSum = 0;
    final rows = <(int, int)>[]; // (settlementId, diff)
    for (var k = 0; k < takes.length; k++) {
      final l = takes[k].$1, q = takes[k].$2;
      final rem = l['remaining_negative_qty'] as int;
      final remProv = l['remaining_provisional_cost'] as int;
      final prov = q == rem ? remProv : Fx.mulDiv(remProv, q, rem);
      final diff = actuals[k] - prov;
      diffSum += diff;
      final dup = await db.scalarInt(
        'SELECT COUNT(*) FROM negative_stock_settlements WHERE layer_id=? AND in_source_type=? AND in_source_id=? AND in_item_id=?',
        [l['id'], inSourceType, inSourceId, itemId],
      );
      if (dup > 0)
        throw AppException('هذه الحركة سوّت الطبقة السالبة نفسها مسبقاً');
      final sid = await db.ins(
        'INSERT INTO negative_stock_settlements(layer_id,in_source_type,in_source_id,in_item_id,qty,provisional_cost,actual_cost,cost_diff,settled_at,user_id) VALUES(?,?,?,?,?,?,?,?,?,?)',
        [
          l['id'],
          inSourceType,
          inSourceId,
          itemId,
          q,
          prov,
          actuals[k],
          diff,
          DateTime.now().toIso8601String(),
          acc.userId,
        ],
      );
      rows.add((sid, diff));
      final newRem = rem - q;
      await db.upd(
        'UPDATE negative_stock_layers SET remaining_negative_qty=?, remaining_provisional_cost=?, status=? WHERE id=?',
        [newRem, remProv - prov, newRem == 0 ? 'settled' : 'partial', l['id']],
      );
      // The sold item keeps its ORIGINAL cost; the settlement is a separate
      // dated cost adjustment (period profit sees it when recognised, the
      // adjusted invoice profit adds it to the item).
      if (diff != 0) {
        await db.ins(
          'INSERT INTO cost_adjustments(product_id,invoice_item_id,date,amount,source_type,source_id,reason,created_at) VALUES(?,?,?,?,?,?,?,?)',
          [
            productId,
            l['source_invoice_item_id'],
            date,
            diff,
            'neg_settle',
            sid,
            'تسوية تكلفة مخزون سالب',
            DateTime.now().toIso8601String(),
          ],
        );
      }
    }
    // Each settlement above already recorded its OWN cost_diff and cost
    // adjustment. Opposite differences may net to zero: no stock value moves
    // then, but the entry is still posted (both sides shown) so every
    // settlement stays traceable to the ledger.
    if (rows.every((r) => r.$2 == 0)) return;
    if (diffSum != 0) {
      // value-only movement (reprices the negative quantity to actual cost)
      await inv.adjustValue(
        productId: productId,
        date: date,
        delta: -diffSum,
        sourceType: 'neg_settle',
        sourceId: rows.first.$1,
        docNo: docNo,
        notes: 'تسوية تكلفة مخزون سالب',
      );
    }
    final base = await acc.baseCurrency();
    List<JLine> pair(int diff) => diff > 0
        ? [
            JLine.dr('5100', diff, currency: base),
            JLine.cr('1100', diff, currency: base),
          ]
        : [
            JLine.dr('1100', -diff, currency: base),
            JLine.cr('5100', -diff, currency: base),
          ];
    final jid = await acc.post(
      date: date,
      sourceType: 'neg_settle',
      sourceId: rows.first.$1,
      description: 'تسوية تكلفة مخزون سالب ${docNo ?? ''}',
      lines: diffSum != 0
          ? pair(diffSum)
          : [
              for (final r in rows)
                if (r.$2 != 0) ...pair(r.$2),
            ],
    );
    for (final r in rows) {
      await db.upd(
        'UPDATE negative_stock_settlements SET journal_entry_id=? WHERE id=?',
        [jid, r.$1],
      );
    }
  }

  /// Sale return: the units first cancel the item's own open layer.
  /// Returns the base cost of the returned units using the documented order:
  /// (1) open layer remainder at its provisional unit cost, (2) the rest at the
  /// remaining effective cost of the item. The last return takes the exact
  /// remainder, so total returned cost never exceeds the actual cost.
  Future<({int c, int r1, int c1, int r2, int c2})> returnCost(
    DRow oi,
    int qb, {
    required int invoiceId,
    required int itemId2,
  }) async {
    final itemId = oi['id'] as int;
    final oq = oi['qty_base'] as int;
    var cv = oi['cost_value'] as int? ?? 0;
    cv += await db.scalarInt(
      'SELECT COALESCE(SUM(amount),0) FROM cost_adjustments WHERE invoice_item_id=?',
      [itemId],
    );
    if (cv <= 0) cv = Fx.mulDiv(oi['unit_cost_base'] as int, oq, Fx.qScale);
    final prior = await db.q1(
      "SELECT COALESCE(SUM(ii.qty_base),0) q, COALESCE(SUM(ii.cost_value),0) c FROM invoice_items ii JOIN invoices v ON v.id=ii.invoice_id WHERE ii.original_item_id=? AND v.doc_type IN ('sale_return','purchase_return') AND (v.status='posted' OR (v.id=? AND ii.id<?))",
      [itemId, invoiceId, itemId2],
    );
    final remQty = oq - (prior!['q'] as int);
    final remCost = cv - (prior['c'] as int);
    if (qb > remQty) throw AppException('كمية المرتجع تتجاوز المتبقي');
    final layer = await db.q1(
      "SELECT * FROM negative_stock_layers WHERE source_invoice_item_id=? AND status IN ('open','partial')",
      [itemId],
    );
    var openQ = 0, openC = 0;
    if (layer != null) {
      openQ = layer['remaining_negative_qty'] as int;
      openC = layer['remaining_provisional_cost'] as int;
    }
    final r1 = qb < openQ ? qb : openQ;
    final c1 = r1 == 0
        ? 0
        : (r1 == openQ ? openC : Fx.mulDiv(openC, r1, openQ));
    final r2 = qb - r1;
    final restQ = remQty - openQ, restC = remCost - openC;
    final c2 = r2 == 0
        ? 0
        : (r2 == restQ ? restC : Fx.mulDiv(restC, r2, restQ <= 0 ? 1 : restQ));
    if (layer != null && r1 > 0) {
      final newRem = openQ - r1;
      await db.upd(
        'UPDATE negative_stock_layers SET remaining_negative_qty=?, remaining_provisional_cost=?, status=? WHERE id=?',
        [
          newRem,
          openC - c1,
          newRem == 0 ? 'cancelled' : 'partial',
          layer['id'],
        ],
      );
      await db.ins(
        'INSERT INTO layer_returns(layer_id,return_invoice_id,qty,cost,created_at) VALUES(?,?,?,?,?)',
        [layer['id'], invoiceId, r1, c1, DateTime.now().toIso8601String()],
      );
    }
    final c = c1 + c2;
    if (c1 < 0 || c2 < 0) {
      // never "fixed" by clamping to zero: the original item's cost data is
      // inconsistent (e.g. adjustments exceeding the recorded cost)
      throw AppException(
        'تكلفة المرتجع سالبة: بيانات تكلفة البند الأصلي غير متسقة. راجع تسويات التكلفة (شاشة سلامة النظام) قبل الإرجاع.',
      );
    }
    return (c: c, r1: r1, c1: c1, r2: r2, c2: c2);
  }

  /// Cancelling a return gives back what it took from the item's own layer.
  /// Refused when units it received already covered other sales (their cost
  /// settlement depends on it).
  Future<void> onReturnCancel(int returnInvoiceId) async {
    await guardReceiptCancel('invoice', returnInvoiceId);
    for (final r in await db.q(
      "SELECT * FROM layer_returns WHERE return_invoice_id=? AND status='active'",
      [returnInvoiceId],
    )) {
      final l = (await db.q1('SELECT * FROM negative_stock_layers WHERE id=?', [
        r['layer_id'],
      ]))!;
      final rem = (l['remaining_negative_qty'] as int) + (r['qty'] as int);
      await db.upd(
        'UPDATE negative_stock_layers SET remaining_negative_qty=?, remaining_provisional_cost=remaining_provisional_cost+?, status=? WHERE id=?',
        [
          rem,
          r['cost'],
          rem == l['original_negative_qty'] ? 'open' : 'partial',
          l['id'],
        ],
      );
      await db.upd("UPDATE layer_returns SET status='cancelled' WHERE id=?", [
        r['id'],
      ]);
    }
  }

  /// A sale being cancelled: allowed only while its layers are untouched.
  /// Edits a sale whose negative quantity was already costed by later
  /// receipts: those settlements are undone, [edit] replaces the sale, and the
  /// same receipts settle whatever is still open (other sales included).
  Future<void> unsettledWhile(int saleId, Future<void> Function() edit) async {
    final groups = await db.q(
      'SELECT s.in_source_type t, s.in_source_id i, s.in_item_id item, l.product_id p, '
      'SUM(s.qty) q, SUM(s.actual_cost) v, '
      "COALESCE(MAX((SELECT e.date FROM journal_entries e WHERE e.id=s.journal_entry_id)),substr(MAX(s.settled_at),1,10)) d "
      'FROM negative_stock_settlements s JOIN negative_stock_layers l ON l.id=s.layer_id '
      'WHERE (s.in_source_type,s.in_source_id) IN '
      '(SELECT x.in_source_type,x.in_source_id FROM negative_stock_settlements x '
      'JOIN negative_stock_layers y ON y.id=x.layer_id WHERE y.source_invoice_id=?) '
      'GROUP BY s.in_source_type,s.in_source_id,s.in_item_id,l.product_id ORDER BY MIN(s.id)',
      [saleId],
    );
    final done = <(String, int)>{};
    for (final g in groups.reversed) {
      final source = (g['t'] as String, g['i'] as int);
      if (done.add(source)) {
        await unsettle(source.$1, source.$2, g['d'] as String);
      }
    }
    await edit();
    for (final g in groups) {
      await settle(
        productId: g['p'] as int,
        qtyIn: g['q'] as int,
        actualValue: g['v'] as int,
        date: g['d'] as String,
        inSourceType: g['t'] as String,
        inSourceId: g['i'] as int,
        itemId: g['item'] as int,
      );
    }
  }

  Future<void> onSaleCancel(int invoiceId) async {
    final ls = await db.q(
      "SELECT * FROM negative_stock_layers WHERE source_invoice_id=? AND status<>'cancelled'",
      [invoiceId],
    );
    for (final l in ls) {
      if (l['remaining_negative_qty'] != l['original_negative_qty'] ||
          l['status'] != 'open') {
        throw AppException(
          'لا يمكن إلغاء هذه الفاتورة: كميتها المباعة بالسالب سُوّيت تكلفتها أو أُرجع جزء منها. أنشئ مرتجعاً أو مستند تصحيح.',
        );
      }
    }
    for (final l in ls) {
      await db.upd(
        "UPDATE negative_stock_layers SET status='cancelled', remaining_negative_qty=0, remaining_provisional_cost=0 WHERE id=?",
        [l['id']],
      );
    }
  }

  /// Undoes what a receipt settled, so the receipt can be reversed and posted
  /// again (a correction, inside its transaction): the layers reopen and the
  /// cost difference is taken back. Refused once a covered line was returned,
  /// because that return was priced with the settled cost.
  Future<void> unsettle(String sourceType, int sourceId, String date) async {
    final rows = await db.q(
      'SELECT * FROM negative_stock_settlements WHERE in_source_type=? AND in_source_id=? ORDER BY id DESC',
      [sourceType, sourceId],
    );
    if (rows.isEmpty) return;
    final returned = await db.scalarInt(
      "SELECT COUNT(*) FROM negative_stock_settlements s JOIN negative_stock_layers l ON l.id=s.layer_id JOIN invoice_items r ON r.original_item_id=l.source_invoice_item_id JOIN invoices v ON v.id=r.invoice_id WHERE s.in_source_type=? AND s.in_source_id=? AND v.status='posted' AND v.doc_type='sale_return'",
      [sourceType, sourceId],
    );
    if (returned > 0) {
      throw AppException(
        'لا يمكن تصحيح هذا المستند: غطّى بيعاً بالسالب أُرجع جزء منه. ألغِ المرتجع أولاً، أو سجّل المادة الناقصة في مستند جديد.',
      );
    }
    for (final s in rows) {
      final sid = s['id'] as int;
      // only the first settlement of a receipt line carries the postings
      await inv.reverseSource('neg_settle', sid, date);
      await acc.reverse('neg_settle', sid, date, 'تصحيح المستند المسوّي');
      await db.upd(
        "UPDATE negative_stock_layers SET remaining_negative_qty=remaining_negative_qty+?, remaining_provisional_cost=remaining_provisional_cost+?, status=CASE WHEN remaining_negative_qty+?=original_negative_qty THEN 'open' ELSE 'partial' END WHERE id=?",
        [s['qty'], s['provisional_cost'], s['qty'], s['layer_id']],
      );
      await db.upd(
        "DELETE FROM cost_adjustments WHERE source_type='neg_settle' AND source_id=?",
        [sid],
      );
      await db.upd('DELETE FROM negative_stock_settlements WHERE id=?', [sid]);
    }
  }

  /// Products of the invoice whose stock and open layers agree (a negative
  /// balance equals the open layers, a non-negative one has none), by id.
  Future<Map<int, String>> consistentProducts(int invoiceId) async => {
    for (final r in await db.q(
      "SELECT p.id, p.name FROM products p LEFT JOIN stock_balances b ON b.product_id=p.id "
      "WHERE p.id IN (SELECT product_id FROM invoice_items WHERE invoice_id=?) "
      "AND MAX(0,-COALESCE(b.qty,0))=(SELECT COALESCE(SUM(remaining_negative_qty),0) FROM negative_stock_layers l WHERE l.product_id=p.id AND l.status IN ('open','partial'))",
      [invoiceId],
    ))
      r['id'] as int: r['name'] as String,
  };

  /// A receipt being cancelled must not have settled negative layers.
  Future<void> guardReceiptCancel(String sourceType, int sourceId) async {
    final n = await db.scalarInt(
      'SELECT COUNT(*) FROM negative_stock_settlements WHERE in_source_type=? AND in_source_id=?',
      [sourceType, sourceId],
    );
    if (n > 0) {
      throw AppException(
        'لا يمكن إلغاء هذا المستند: غطّى كميات مباعة بالسالب وسُوّيت تكلفتها. أنشئ مرتجعاً أو مستند تصحيح.',
      );
    }
  }
}
