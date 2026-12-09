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
      docNo: docNo,
      notes: notes,
    );
    return db.scalarInt(
      'SELECT MAX(id) FROM inventory_movements WHERE product_id=? AND source_type=? AND source_id=?',
      [productId, sourceType, sourceId],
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

  /// Receipts still waiting for billing on trips linked to [invoiceId].
  Future<List<DRow>> _open(int invoiceId, int productId) => db.q(
    "SELECT gr.* FROM goods_receipts gr JOIN equipment_trips t ON t.id=gr.trip_id WHERE t.purchase_invoice_id=? AND gr.product_id=? AND gr.status IN ('unbilled','partial') ORDER BY gr.id",
    [invoiceId, productId],
  );

  /// Bills one purchase-invoice item against the receipts linked to the invoice.
  /// [itemValue] is the actual base value of the whole item. Returns what part
  /// of the item was already in stock and the ledger effect, so the caller
  /// receives only the remainder and builds the journal entry.
  Future<({int qty, int actual, int prov, int cogs})> billItem({
    required int invoiceId,
    required String date,
    required int productId,
    required int itemQty,
    required int itemValue,
    required String docNo,
  }) async {
    final rs = await _open(invoiceId, productId);
    if (rs.isEmpty) return (qty: 0, actual: 0, prov: 0, cogs: 0);
    final totalRem = rs.fold<int>(
      0,
      (a, r) => a + (r['qty_received'] as int) - (r['qty_invoiced'] as int),
    );
    final cover = itemQty < totalRem ? itemQty : totalRem;
    final aCover = cover == itemQty
        ? itemValue
        : Fx.largestRemainder(itemValue, [cover, itemQty - cover])[0];
    final take = <(DRow, int)>[];
    var left = cover;
    for (final r in rs) {
      if (left <= 0) break;
      final rem = (r['qty_received'] as int) - (r['qty_invoiced'] as int);
      final q = rem < left ? rem : left;
      take.add((r, q));
      left -= q;
    }
    final parts = Fx.largestRemainder(aCover, [for (final t in take) t.$2]);
    var provSum = 0, cogsSum = 0;
    for (var k = 0; k < take.length; k++) {
      final r = take[k].$1, q = take[k].$2, a = parts[k];
      final rem = (r['qty_received'] as int) - (r['qty_invoiced'] as int);
      final remProv = r['remaining_unbilled_cost'] as int;
      final prov = q == rem ? remProv : Fx.mulDiv(remProv, q, rem);
      final d = a - prov;
      var s = 0;
      if (d != 0) {
        final diffs = await inv.repriceAfter(
          productId,
          r['movement_id'] as int,
          d,
        );
        for (final x in diffs) {
          s += x.diff;
          await db.ins(
            'INSERT INTO cost_adjustments(product_id,invoice_item_id,date,amount,source_type,source_id,reason,created_at) VALUES(?,?,?,?,?,?,?,?)',
            [
              productId,
              await _saleItemOf(x),
              date,
              x.diff,
              'invoice',
              invoiceId,
              'تسوية تكلفة نقلة مستلمة قبل الفوترة',
              DateTime.now().toIso8601String(),
            ],
          );
        }
        // stock value moves by the receipt difference less what was expensed
        await inv.adjustValue(
          productId: productId,
          date: date,
          delta: d - s,
          sourceType: 'invoice',
          sourceId: invoiceId,
          docNo: docNo,
          notes: 'تسوية تكلفة نقلة مستلمة قبل الفوترة',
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
      cogsSum += s;
    }
    return (qty: cover, actual: aCover, prov: provSum, cogs: cogsSum);
  }

  /// Maps an outbound movement to the sale item it priced (null for other
  /// documents such as purchase returns or counts).
  Future<int?> _saleItemOf(
    ({int movementId, String type, String sourceType, int sourceId, int diff})
    x,
  ) async {
    if (x.type != 'sale' || x.sourceType != 'invoice') return null;
    final m = await db.q1(
      'SELECT product_id FROM inventory_movements WHERE id=?',
      [x.movementId],
    );
    final pid = m!['product_id'] as int;
    final ms = await db.q(
      "SELECT id FROM inventory_movements WHERE source_type='invoice' AND source_id=? AND product_id=? AND type='sale' ORDER BY id",
      [x.sourceId, pid],
    );
    final its = await db.q(
      'SELECT id FROM invoice_items WHERE invoice_id=? AND product_id=? ORDER BY id',
      [x.sourceId, pid],
    );
    final idx = ms.indexWhere((e) => e['id'] == x.movementId);
    if (idx < 0 || its.isEmpty) return null;
    return its[idx < its.length ? idx : its.length - 1]['id'] as int;
  }

  /// A cancelled purchase invoice gives its receipts back (unbilled again);
  /// the ledger/journal reversal itself is done by the caller.
  Future<void> reverseBillings(int invoiceId, String date) async {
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
        'INSERT INTO cost_adjustments(product_id,invoice_item_id,date,amount,source_type,source_id,reason,created_at) VALUES(?,?,?,?,?,?,?,?)',
        [
          a['product_id'],
          a['invoice_item_id'],
          date,
          -(a['amount'] as int),
          'invoice',
          invoiceId,
          'عكس: ${a['reason']}',
          DateTime.now().toIso8601String(),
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
