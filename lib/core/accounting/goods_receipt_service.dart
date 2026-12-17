import '../database/app_database.dart';
import '../fixed.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';
import 'negative_stock_service.dart';

/// The single inbound path for stock (B02) and the unbilled quarry-receipt
/// (GRNI) lifecycle (B01).
///
/// Every quantity entering stock goes through [receive]: negative layers are
/// settled once per receipt item, then the movement is recorded.
/// A quarry trip is received immediately at a provisional cost
/// (Dr 1100 / Cr 2150 GRNI). When the purchase invoice arrives, [billItem]
/// clears GRNI, re-costs the units already sold since the receipt with an
/// analytic replay and records the differences as separate cost adjustments.
class GoodsReceiptService {
  GoodsReceiptService(this.db, this.acc, this.inv, this.neg);
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;
  final NegativeStockService neg;

  /// Settle open negative layers and record the inbound movement. Returns the
  /// inventory movement id.
  Future<int> receive({
    required int productId,
    required String date,
    required String type,
    required int qtyBase,
    required int valueBase,
    required String sourceType,
    required int sourceId,
    int itemId = 0,
    String? docNo,
    String? notes,
  }) async {
    if (qtyBase <= 0) throw AppException('كمية الاستلام يجب أن تكون موجبة');
    if (valueBase < 0) throw AppException('قيمة الاستلام لا تكون سالبة');
    await neg.settle(
      productId: productId,
      qtyIn: qtyBase,
      actualValue: valueBase,
      date: date,
      inSourceType: sourceType,
      inSourceId: sourceId,
      itemId: itemId,
      docNo: docNo,
    );
    await inv.move(
      productId: productId,
      date: date,
      type: type,
      qtyBase: qtyBase,
      valueBase: valueBase,
      sourceType: sourceType,
      sourceId: sourceId,
      sourceItemId: sourceType == 'invoice' && itemId != 0 ? itemId : null,
      docNo: docNo,
      notes: notes,
    );
    return db.scalarInt(
      'SELECT MAX(id) FROM inventory_movements WHERE product_id=? AND source_type=? AND source_id=?',
      [productId, sourceType, sourceId],
    );
  }

  /// Goods that come back because the movement [out] is being reversed (a
  /// cancelled sale or purchase return) cover open negative layers like any
  /// other inbound stock. Called BEFORE the reversing movement is posted.
  /// What [out] itself had sold negative never existed, so it covers nothing.
  Future<void> coverByReversal(DRow out, int value, String date) async {
    final pid = out['product_id'] as int;
    var qty = -(out['qty_base'] as int), val = value;
    if (out['type'] == 'sale' && out['source_item_id'] != null) {
      final own = await db.q1(
        'SELECT COALESCE(SUM(original_negative_qty),0) q, COALESCE(SUM(provisional_total_cost),0) c FROM negative_stock_layers WHERE source_invoice_item_id=?',
        [out['source_item_id']],
      );
      qty -= own!['q'] as int;
      val -= own['c'] as int;
    }
    if (qty <= 0) return;
    final open = await db.q1(
      "SELECT MAX(sale_date) d FROM negative_stock_layers WHERE product_id=? AND status IN ('open','partial')",
      [pid],
    );
    final last = open?['d'] as String?;
    if (last == null) return;
    await neg.settle(
      productId: pid,
      qtyIn: qty,
      actualValue: val < 0 ? 0 : val,
      // a correction reverses on the original date; the cost difference cannot
      // be recognised before the sale it belongs to
      date: last.compareTo(date) > 0 ? last : date,
      inSourceType: '${out['source_type']}_cancel',
      inSourceId: out['source_id'] as int,
      itemId: out['id'] as int,
      docNo: out['doc_no'] as String?,
    );
  }

  /// Quarry trip received before invoicing: provisional cost = last reliable
  /// cost, or the estimate supplied by an authorised user.
  Future<int> receiveTrip({
    required int tripId,
    required int productId,
    required String date,
    required int qtyBase,
    int? estUnitCost,
  }) async {
    var unit = await inv.avgCost(productId);
    var src = 'last_cost';
    if (unit <= 0) {
      if (estUnitCost == null || estUnitCost <= 0) {
        final p = await db.q1('SELECT name FROM products WHERE id=?', [
          productId,
        ]);
        throw NeedEstimatedCost(productId, '${p?['name']}');
      }
      unit = estUnitCost;
      src = 'estimated';
    }
    final value = Fx.mulDiv(unit, qtyBase, Fx.qScale);
    final base = await acc.baseCurrency();
    final mid = await receive(
      productId: productId,
      date: date,
      type: 'purchase',
      qtyBase: qtyBase,
      valueBase: value,
      sourceType: 'trip',
      sourceId: tripId,
      docNo: 'نقلة-$tripId',
      notes: 'استلام قبل الفوترة بتكلفة مؤقتة ($src)',
    );
    final jid = value == 0
        ? null
        : await acc.post(
            date: date,
            sourceType: 'trip',
            sourceId: tripId,
            description: 'استلام نقلة $tripId قبل الفوترة (GRNI)',
            lines: [
              JLine.dr('1100', value, currency: base),
              JLine.cr('2150', value, currency: base),
            ],
          );
    return db.ins(
      "INSERT INTO goods_receipts(trip_id,product_id,receipt_date,qty_received,provisional_cost,provisional_unit_cost,cost_source,cost_currency,remaining_unbilled_cost,movement_id,journal_entry_id,status,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,'unbilled',?)",
      [
        tripId,
        productId,
        date,
        qtyBase,
        value,
        unit,
        src,
        base,
        value,
        mid,
        jid,
        DateTime.now().toIso8601String(),
      ],
    );
  }

  /// Pre-1.3 trips were received at zero cost without a receipt record. They
  /// are adopted as settleable receipts (quantity from the existing movement
  /// is kept; nothing is reversed and re-entered).
  Future<void> adoptLegacyTrips(int invoiceId) async {
    await db.upd(AppDatabase.legacyTripReceiptSql);
    final left = await db.scalarInt(
      "SELECT COUNT(*) FROM equipment_trips t WHERE t.purchase_invoice_id=? AND t.stock_state='received' AND NOT EXISTS(SELECT 1 FROM goods_receipts g WHERE g.trip_id=t.id)",
      [invoiceId],
    );
    if (left > 0) {
      throw AppException(
        'نقلة مستلمة قديمة لا يمكن تحويلها تلقائياً (لا توجد حركة استلام مطابقة). راجع استثناءات الترحيل في شاشة سلامة النظام.',
      );
    }
  }

  /// Per product, how much of the selected trips is already in stock: billing
  /// it adds nothing. [tripQty] is the base quantity billed per trip (null:
  /// all that remains); [correcting] is a posted invoice about to be replaced,
  /// whose own billings become available again.
  Future<Map<int, int>> alreadyReceived(
    Map<int, int?> tripQty, {
    int? correcting,
  }) async {
    final out = <int, int>{};
    for (final e in tripQty.entries) {
      final r = await db.q1(
        "SELECT g.id, g.product_id, g.qty_received-g.qty_invoiced AS open FROM goods_receipts g WHERE g.trip_id=? AND g.status<>'cancelled'",
        [e.key],
      );
      if (r == null) continue;
      var open = r['open'] as int;
      if (correcting != null) {
        open += await db.scalarInt(
          "SELECT COALESCE(SUM(qty),0) FROM receipt_billings WHERE invoice_id=? AND receipt_id=? AND status='active'",
          [correcting, r['id']],
        );
      }
      final q = e.value == null || e.value! > open ? open : e.value!;
      final pid = r['product_id'] as int;
      if (q > 0) out[pid] = (out[pid] ?? 0) + q;
    }
    return out;
  }

  /// Receipts still waiting for billing on trips linked to [invoiceId].
  Future<List<DRow>> _open(int invoiceId, int productId) => db.q(
    "SELECT gr.* FROM goods_receipts gr JOIN equipment_trips t ON t.id=gr.trip_id WHERE t.purchase_invoice_id=? AND gr.product_id=? AND gr.status IN ('unbilled','partial') ORDER BY gr.id",
    [invoiceId, productId],
  );

  /// Bills one purchase-invoice item against the receipts linked to the invoice.
  /// [itemValue] is the actual base value of the whole item. Returns what part
  /// of the item was already in stock and the ledger effect, so the caller
  /// receives only the remainder and builds the journal entry.
  Future<({int qty, int actual, int prov, int cogs, int loss})> billItem({
    required int invoiceId,
    required String date,
    required int productId,
    required int itemQty,
    required int itemValue,
    required String docNo,
  }) async {
    var rs = await _open(invoiceId, productId);
    // how much of each receipt this invoice may still bill: the stored
    // allocation of its trip (drafts made before V7 have none: no limit)
    final allocated = {
      for (final r in await db.q(
        'SELECT trip_id t, qty FROM trip_allocations WHERE invoice_id=?',
        [invoiceId],
      ))
        r['t'] as int: r['qty'] as int,
    };
    final limit = <int, int>{};
    for (final r in rs) {
      var l = (r['qty_received'] as int) - (r['qty_invoiced'] as int);
      if (allocated.isNotEmpty) {
        final billed = await db.scalarInt(
          "SELECT COALESCE(SUM(qty),0) FROM receipt_billings WHERE invoice_id=? AND receipt_id=? AND status='active'",
          [invoiceId, r['id']],
        );
        final al = (allocated[r['trip_id']] ?? 0) - billed;
        if (al < l) l = al;
      }
      limit[r['id'] as int] = l;
    }
    rs = [
      for (final r in rs)
        if (limit[r['id']]! > 0) r,
    ];
    if (rs.isEmpty) return (qty: 0, actual: 0, prov: 0, cogs: 0, loss: 0);
    final totalRem = rs.fold<int>(0, (a, r) => a + limit[r['id']]!);
    final cover = itemQty < totalRem ? itemQty : totalRem;
    final aCover = cover == itemQty
        ? itemValue
        : Fx.largestRemainder(itemValue, [cover, itemQty - cover])[0];
    final take = <(DRow, int)>[];
    var left = cover;
    for (final r in rs) {
      if (left <= 0) break;
      final rem = limit[r['id']]!;
      final q = rem < left ? rem : left;
      take.add((r, q));
      left -= q;
    }
    final parts = Fx.largestRemainder(aCover, [for (final t in take) t.$2]);
    var provSum = 0, cogsSum = 0, lossSum = 0;
    for (var k = 0; k < take.length; k++) {
      final r = take[k].$1, q = take[k].$2, a = parts[k];
      final oldInv = r['qty_invoiced'] as int;
      final rem = (r['qty_received'] as int) - oldInv;
      final remProv = r['remaining_unbilled_cost'] as int;
      final prov = q == rem ? remProv : Fx.mulDiv(remProv, q, rem);
      // Deterministic policy: billed units are allocated FIRST to the units
      // that covered earlier negative sales (already consumed), then to the
      // units that entered positive stock.
      final sets = await db.q(
        "SELECT s.id, s.qty, l.source_invoice_item_id item FROM negative_stock_settlements s JOIN negative_stock_layers l ON l.id=s.layer_id WHERE s.in_source_type='trip' AND s.in_source_id=? ORDER BY s.id",
        [r['trip_id']],
      );
      final coveredQ = sets.fold<int>(0, (x, e) => x + (e['qty'] as int));
      final newInv0 = oldInv + q;
      final cLo = oldInv < coveredQ ? oldInv : coveredQ;
      final cHi = newInv0 < coveredQ ? newInv0 : coveredQ;
      final coveredPart = cHi - cLo;
      final posPart = q - coveredPart;
      final aSplit = _split(a, [coveredPart, posPart]);
      final pSplit = _split(prov, [coveredPart, posPart]);
      final dCov = aSplit[0] - pSplit[0];
      final dPos = aSplit[1] - pSplit[1];
      var s = 0;
      final seeds = <int, int>{};
      if (dCov != 0 && coveredPart > 0) {
        // units cLo..cHi of the covered pool belong to settlements in order
        final unitsBy = <(DRow, int)>[];
        var off = 0;
        for (final st in sets) {
          final sq = st['qty'] as int;
          final lo = off > cLo ? off : cLo;
          final hi = off + sq < cHi ? off + sq : cHi;
          if (hi > lo) unitsBy.add((st, hi - lo));
          off += sq;
        }
        final shares = _split(dCov, [for (final u in unitsBy) u.$2]);
        for (var j = 0; j < unitsBy.length; j++) {
          if (shares[j] == 0) continue;
          final sm = await db.q1(
            "SELECT id FROM inventory_movements WHERE source_item_id=? AND type='sale'",
            [unitsBy[j].$1['item']],
          );
          if (sm != null) {
            seeds[sm['id'] as int] = (seeds[sm['id']] ?? 0) + shares[j];
          }
          await db.ins(
            'INSERT INTO cost_adjustments(product_id,invoice_item_id,date,amount,source_type,source_id,reason,created_at) VALUES(?,?,?,?,?,?,?,?)',
            [
              productId,
              unitsBy[j].$1['item'],
              date,
              shares[j],
              'invoice',
              invoiceId,
              'تسوية تكلفة نقلة غطّت مبيعات بالسالب',
              DateTime.now().toIso8601String(),
            ],
          );
        }
        s += dCov;
      }
      if (dPos != 0 || dCov != 0) {
        // the receipt now costs its actual value (covered and stock parts)
        final mid = r['movement_id'] as int;
        seeds[mid] = (seeds[mid] ?? 0) + dCov + dPos;
        final diffs = await inv.repriceAfter(
          productId,
          seeds,
          sourceType: 'invoice',
          sourceId: invoiceId,
        );
        var sp = 0;
        for (final x in diffs) {
          sp += x.diff;
          if (const {'count_loss', 'waste', 'count_gain'}.contains(x.type)) {
            lossSum += x.diff;
          } else {
            cogsSum += x.diff;
          }
          final itemId = await _saleItemOf(x);
          if (x.type == 'sale' && x.sourceType == 'invoice' && itemId == null) {
            await db.ins(
              "INSERT INTO migration_exceptions(kind,ref,detail,created_at) VALUES('unmapped_sale_item',?,?,?)",
              [
                'movement:${x.movementId}',
                'تعذر ربط حركة البيع ببند الفاتورة عند إعادة احتساب التكلفة',
                DateTime.now().toIso8601String(),
              ],
            );
          }
          await db.ins(
            'INSERT INTO cost_adjustments(product_id,invoice_item_id,date,amount,source_type,source_id,reason,created_at,account) VALUES(?,?,?,?,?,?,?,?,?)',
            [
              productId,
              itemId,
              date,
              x.diff,
              'invoice',
              invoiceId,
              'تسوية تكلفة نقلة مستلمة قبل الفوترة',
              DateTime.now().toIso8601String(),
              const {'count_loss', 'waste', 'count_gain'}.contains(x.type)
                  ? '5600'
                  : '5100',
            ],
          );
        }
        s += sp;
        // stock value moves by the receipt difference less what was expensed
        await inv.adjustValue(
          productId: productId,
          date: date,
          delta: dPos - sp,
          sourceType: 'invoice',
          sourceId: invoiceId,
          docNo: docNo,
          notes: 'تسوية تكلفة نقلة مستلمة قبل الفوترة',
          costBasis: 'reprice',
        );
      }
      final newInv = (r['qty_invoiced'] as int) + q;
      await db.upd(
        'UPDATE goods_receipts SET qty_invoiced=?, actual_cost=actual_cost+?, remaining_unbilled_cost=?, status=? WHERE id=?',
        [
          newInv,
          a,
          remProv - prov,
          newInv >= (r['qty_received'] as int) ? 'invoiced' : 'partial',
          r['id'],
        ],
      );
      await db.ins(
        'INSERT INTO receipt_billings(receipt_id,invoice_id,qty,provisional_cost,actual_cost,cogs_diff,created_at) VALUES(?,?,?,?,?,?,?)',
        [r['id'], invoiceId, q, prov, a, s, DateTime.now().toIso8601String()],
      );
      if (newInv >= (r['qty_received'] as int)) {
        await db.upd(
          "UPDATE equipment_trips SET stock_state='billed' WHERE id=?",
          [r['trip_id']],
        );
      }
      provSum += prov;
      cogsSum += dCov; // covered-negative part is always cost of goods sold
    }
    return (
      qty: cover,
      actual: aCover,
      prov: provSum,
      cogs: cogsSum,
      loss: lossSum,
    );
  }

  /// Maps an outbound movement to the sale item it priced (null for other
  /// documents such as purchase returns or counts).
  Future<int?> _saleItemOf(
    ({int movementId, String type, String sourceType, int sourceId, int diff})
    x,
  ) async {
    if (x.sourceType != 'invoice') return null;
    if (x.type == 'sale_return') {
      final m = await db.q1(
        'SELECT o.original_item_id oi FROM inventory_movements im JOIN invoice_items o ON o.id=im.source_item_id WHERE im.id=?',
        [x.movementId],
      );
      return m?['oi'] as int?;
    }
    if (x.type != 'sale') return null;
    final m = await db.q1(
      'SELECT source_item_id FROM inventory_movements WHERE id=?',
      [x.movementId],
    );
    // never guess: legacy movements without an item link stay unlinked
    return m?['source_item_id'] as int?;
  }

  static List<int> _split(int total, List<int> w) {
    if (total >= 0) return Fx.largestRemainder(total, w);
    return [for (final v in Fx.largestRemainder(-total, w)) -v];
  }

  /// A cancelled purchase invoice gives its receipts back (unbilled again);
  /// the ledger/journal reversal itself is done by the caller.
  Future<void> reverseBillings(int invoiceId, String date) async {
    await inv.undoReprices('invoice', invoiceId);
    final bs = await db.q(
      "SELECT * FROM receipt_billings WHERE invoice_id=? AND status='active'",
      [invoiceId],
    );
    for (final b in bs) {
      final r = await db.q1('SELECT * FROM goods_receipts WHERE id=?', [
        b['receipt_id'],
      ]);
      final q = (r!['qty_invoiced'] as int) - (b['qty'] as int);
      await db.upd(
        "UPDATE goods_receipts SET qty_invoiced=?, actual_cost=actual_cost-?, remaining_unbilled_cost=remaining_unbilled_cost+?, status=? WHERE id=?",
        [
          q,
          b['actual_cost'],
          b['provisional_cost'],
          q == 0 ? 'unbilled' : 'partial',
          r['id'],
        ],
      );
      await db.upd(
        "UPDATE equipment_trips SET stock_state='received' WHERE id=?",
        [r['trip_id']],
      );
      await db.upd(
        "UPDATE receipt_billings SET status='cancelled' WHERE id=?",
        [b['id']],
      );
    }
    for (final a in await db.q(
      "SELECT * FROM cost_adjustments WHERE source_type='invoice' AND source_id=? AND amount<>0 AND reason NOT LIKE 'عكس:%'",
      [invoiceId],
    )) {
      await db.ins(
        'INSERT INTO cost_adjustments(product_id,invoice_item_id,date,amount,source_type,source_id,reason,created_at,account) VALUES(?,?,?,?,?,?,?,?,?)',
        [
          a['product_id'],
          a['invoice_item_id'],
          date,
          -(a['amount'] as int),
          'invoice',
          invoiceId,
          'عكس: ${a['reason']}',
          DateTime.now().toIso8601String(),
          a['account'],
        ],
      );
    }
  }

  /// Cancelling a still-unbilled receipt reverses stock and the GRNI entry.
  Future<void> cancelReceipt(int tripId, String date) async {
    final r = await db.q1(
      "SELECT * FROM goods_receipts WHERE trip_id=? AND status<>'cancelled'",
      [tripId],
    );
    if (r == null) return;
    if (r['status'] != 'unbilled') {
      throw AppException('النقلة فُوتر جزء منها؛ ألغِ الفاتورة أولاً');
    }
    await neg.guardReceiptCancel('trip', tripId);
    await inv.reverseSource('trip', tripId, date);
    await acc.reverse('trip', tripId, date, 'إلغاء استلام نقلة');
    await db.upd("UPDATE goods_receipts SET status='cancelled' WHERE id=?", [
      r['id'],
    ]);
  }
}
