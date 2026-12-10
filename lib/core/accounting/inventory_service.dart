import '../database/app_database.dart';
import '../permissions/permissions.dart';
import '../fixed.dart';
import 'accounting_service.dart';
import 'goods_receipt_service.dart';

/// Unit conversion + stock movements (moving weighted average cost).
/// Thrown when stock would go negative for a product that has no reliable
/// historical cost: an authorized user must supply an estimated unit cost.
class NeedEstimatedCost extends AppException {
  NeedEstimatedCost(this.productId, this.productName)
    : super(
        'لا توجد تكلفة سابقة للمادة $productName؛ أدخل تكلفة تقديرية للبيع بالسالب',
      );
  final int productId;
  final String productName;
}

class InventoryService {
  InventoryService(this.db, this.acc);
  final AppDatabase db;
  final AccountingService acc;

  /// Central inbound path (wired by Services): count gains settle negative
  /// layers through it instead of entering stock directly.
  GoodsReceiptService? receipts;

  // ---- UnitConversionService ----
  Future<({int factor, bool canBuy, bool canSell, bool confirmed, bool active})>
  unitInfo(int productId, int unitId) async {
    final r = await db.q1(
      'SELECT factor,can_buy,can_sell,factor_confirmed,active FROM product_units WHERE product_id=? AND unit_id=?',
      [productId, unitId],
    );
    if (r == null) throw AppException('الوحدة غير معرّفة لهذه المادة');
    final f = r['factor'] as int;
    if (f <= 0) throw AppException('معامل التحويل يجب أن يكون موجباً');
    return (
      factor: f,
      canBuy: r['can_buy'] == 1,
      canSell: r['can_sell'] == 1,
      confirmed: r['factor_confirmed'] == 1,
      active: r['active'] == 1,
    );
  }

  static int convert(int qty, int factor) => Fx.toBaseQty(qty, factor);

  // ---- balances ----
  Future<({int qty, int value})> balance(int productId) async {
    final r = await db.q1(
      'SELECT qty,value_base FROM stock_balances WHERE product_id=?',
      [productId],
    );
    return (
      qty: (r?['qty'] as int?) ?? 0,
      value: (r?['value_base'] as int?) ?? 0,
    );
  }

  Future<int> avgCost(int productId) async {
    final b = await balance(productId);
    if (b.qty > 0) return Fx.mulDiv(b.value, Fx.qScale, b.qty);
    final r = await db.q1(
      "SELECT unit_cost_base FROM inventory_movements WHERE product_id=? AND qty_base>0 AND value_base>0 AND type IN ('purchase','opening','sale_return','count_gain') ORDER BY id DESC LIMIT 1",
      [productId],
    );
    return (r?['unit_cost_base'] as int?) ?? 0;
  }

  /// Records a stock movement and updates the balance cache atomically
  /// (call inside a transaction). Returns the base value of the movement (>=0).
  /// Inbound: [valueBase] required. Outbound: cost = [costOverrideValue] or average cost.
  Future<int> move({
    required int productId,
    required String date,
    required String type,
    required int qtyBase,
    int? valueBase,
    int? costOverrideValue,
    required String sourceType,
    required int sourceId,
    String? docNo,
    String? notes,
    bool allowNegative = false,
    int? estUnitCost,
    int? sourceItemId,
    int? reversesId,
    String? costBasis,
    void Function(int uncoveredQty, int uncoveredCost, String costSource)?
    onUncovered,
  }) async {
    var basis = costBasis;
    if (qtyBase == 0) throw AppException('كمية صفرية');
    final b = await balance(productId);
    final allowNeg =
        qtyBase < 0 &&
        costOverrideValue == null &&
        type == 'sale' &&
        allowNegative;
    int value;
    if (qtyBase > 0) {
      value = valueBase ?? 0;
    } else {
      final out = -qtyBase;
      if (costOverrideValue != null) {
        value = costOverrideValue;
        basis ??= 'original_cost';
      } else if (allowNeg && out > b.qty) {
        // Covered part at the running average; the uncovered part at the last
        // reliable cost (or an authorized estimate) as a PROVISIONAL cost.
        final covered = b.qty > 0 ? b.qty : 0;
        var last = await avgCost(productId);
        var src = 'last_cost';
        if (last <= 0) {
          if (estUnitCost == null || estUnitCost <= 0) {
            final p = await db.q1('SELECT name FROM products WHERE id=?', [
              productId,
            ]);
            throw NeedEstimatedCost(productId, '${p?['name']}');
          }
          last = estUnitCost;
          src = 'estimated';
        }
        final unc = Fx.mulDiv(last, out - covered, Fx.qScale);
        value = (covered > 0 ? b.value : 0) + unc;
        basis ??= src == 'estimated'
            ? 'manual_estimate'
            : 'provisional_negative';
        onUncovered?.call(out - covered, unc, src);
      } else if (b.qty > 0 && out >= b.qty) {
        value = b.value; // clears residual rounding
      } else {
        value = Fx.mulDiv(await avgCost(productId), out, Fx.qScale);
      }
    }
    final newQty = b.qty + qtyBase;
    // a reversal restores the state before the original movement (which may
    // legitimately have been negative, e.g. cancelling a return)
    if (qtyBase < 0 && newQty < 0 && !allowNeg && type != 'reversal') {
      final p = await db.q1('SELECT name FROM products WHERE id=?', [
        productId,
      ]);
      throw AppException(
        'الرصيد غير كافٍ للمادة ${p?['name']}: المتوفر ${Fx.qty(b.qty)} والمطلوب ${Fx.qty(-qtyBase)}',
      );
    }
    final newValue = qtyBase > 0 ? b.value + value : b.value - value;
    if (newValue < 0 &&
        !(allowNeg && newQty <= 0) &&
        !(b.qty < 0 && newQty <= 0)) {
      throw AppException(
        'العملية تجعل قيمة المخزون سالبة؛ لا يمكن تنفيذها (استخدم مرتجعاً أو تسوية جرد معتمدة)',
      );
    }
    if (newQty == 0 && newValue != 0 && b.qty >= 0) {
      throw AppException(
        'العملية تترك قيمة مخزنية دون كمية؛ راجع التكلفة قبل التنفيذ',
      );
    }
    if (type != 'reversal') {
      final last = await db.q1(
        'SELECT MAX(date) d FROM inventory_movements WHERE product_id=?',
        [productId],
      );
      final ld = last?['d'] as String?;
      if (ld != null && date.compareTo(ld) < 0) {
        throw AppException(
          'لا يمكن تسجيل حركة بتاريخ $date لأن آخر حركة لهذه المادة بتاريخ $ld (يفسد المتوسط المرجح)',
        );
      }
    }
    await db.ins(
      'INSERT INTO stock_balances(product_id,qty,value_base) VALUES(?,?,?) ON CONFLICT(product_id) DO UPDATE SET qty=excluded.qty,value_base=excluded.value_base',
      [productId, newQty, newValue],
    );
    final unitCost = Fx.mulDiv(value, Fx.qScale, qtyBase.abs());
    await db.ins(
      'INSERT INTO inventory_movements(product_id,date,type,qty_base,unit_cost_base,value_base,source_type,source_id,doc_no,notes,user_id,ts,source_item_id,cost_basis,reverses_id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        productId,
        date,
        type,
        qtyBase,
        unitCost,
        qtyBase > 0 ? value : -value,
        sourceType,
        sourceId,
        docNo,
        notes,
        acc.userId,
        DateTime.now().toIso8601String(),
        sourceItemId,
        basis ??
            (qtyBase > 0
                ? (type == 'reversal'
                      ? 'reversal'
                      : type == 'count_gain'
                      ? 'moving_average'
                      : 'actual_purchase')
                : (type == 'reversal' ? 'reversal' : 'moving_average')),
        reversesId,
      ],
    );
    return value;
  }

  /// Value-only movement (quantity 0) used exclusively by the negative-stock
  /// cost reconciliation. Not reachable from regular screens.
  Future<void> adjustValue({
    required int productId,
    required String date,
    required int delta,
    required String sourceType,
    required int sourceId,
    String? docNo,
    String? notes,
    int? reversesId,
  }) async {
    if (delta == 0) return;
    final b = await balance(productId);
    await db.ins(
      'INSERT INTO stock_balances(product_id,qty,value_base) VALUES(?,?,?) ON CONFLICT(product_id) DO UPDATE SET value_base=excluded.value_base',
      [productId, b.qty, b.value + delta],
    );
    await db.ins(
      "INSERT INTO inventory_movements(product_id,date,type,qty_base,unit_cost_base,value_base,source_type,source_id,doc_no,notes,user_id,ts,cost_basis,reverses_id) VALUES(?,?,'cost_adjustment',0,0,?,?,?,?,?,?,?,'cost_adjustment',?)",
      [
        productId,
        date,
        delta,
        sourceType,
        sourceId,
        docNo,
        notes,
        acc.userId,
        DateTime.now().toIso8601String(),
        reversesId,
      ],
    );
  }

  /// Analytic re-costing: replays the movements of [productId] from
  /// [fromMovementId] on, assuming that movement's value changes by [delta],
  /// and returns the outbound movements whose moving-average cost would change.
  /// Nothing is written: callers record the differences as separate cost
  /// adjustments (history is never edited). Outbound movements that were not
  /// priced by the running average (overrides, provisional negative cost,
  /// reversals, returns) are left as recorded.
  Future<
    List<
      ({int movementId, String type, String sourceType, int sourceId, int diff})
    >
  >
  repriceAfter(int productId, int fromMovementId, int delta) async {
    final pre = await db.q1(
      'SELECT COALESCE(SUM(qty_base),0) q, COALESCE(SUM(value_base),0) v FROM inventory_movements WHERE product_id=? AND id<?',
      [productId, fromMovementId],
    );
    var qa = pre!['q'] as int, va = pre['v'] as int;
    var qb = qa, vb = va;
    int cost(int q, int v, int out) {
      if (out >= q) return v;
      return Fx.mulDiv(Fx.mulDiv(v, Fx.qScale, q), out, Fx.qScale);
    }

    final out =
        <
          ({
            int movementId,
            String type,
            String sourceType,
            int sourceId,
            int diff,
          })
        >[];
    final saleChange = <int, (int, int)>{};
    // movements whose value changes, so that their reversal follows them
    final changed = <int, ({String type, int value})>{};
    final rows = await db.q(
      'SELECT * FROM inventory_movements WHERE product_id=? AND id>=? ORDER BY id',
      [productId, fromMovementId],
    );
    for (final m in rows) {
      final q = m['qty_base'] as int, v = m['value_base'] as int;
      if (m['id'] == fromMovementId) {
        qa += q;
        va += v;
        qb += q;
        vb += v + delta;
        continue;
      }
      final t = m['type'] as String;
      final basis = m['cost_basis'] as String?;
      // A reversal mirrors its original: it must carry the original's NEW
      // value, otherwise a cancelled movement would still receive a cost
      // difference. Its difference is booked against the original (same item,
      // same account), so the pair nets to zero.
      final revOf = m['reverses_id'] as int?;
      final orig = t == 'reversal' && revOf != null ? changed[revOf] : null;
      if (orig != null) {
        final nv = orig.value;
        final old = v.abs();
        out.add((
          movementId: revOf!,
          type: orig.type,
          sourceType: m['source_type'] as String,
          sourceId: m['source_id'] as int,
          diff: q > 0 ? -(nv - old) : nv - old,
        ));
        qa += q;
        va += v;
        qb += q;
        vb += q > 0 ? nv : -nv;
        continue;
      }
      if (q > 0) {
        var nv = v;
        // a sale return re-enters at the (re-costed) cost of the sale it undoes
        final itemId = m['source_item_id'] as int?;
        if (t == 'sale_return' && itemId != null) {
          final oi = await db.q1(
            'SELECT original_item_id FROM invoice_items WHERE id=?',
            [itemId],
          );
          final ch = oi == null ? null : saleChange[oi['original_item_id']];
          if (ch != null && ch.$1 > 0) {
            nv = Fx.mulDiv(v, ch.$2, ch.$1);
          }
        }
        // a count surplus was valued at the running average
        if (t == 'count_gain' &&
            qa > 0 &&
            qb > 0 &&
            (basis == 'moving_average' ||
                (basis == null && (Fx.mulDiv(va, q, qa) - v).abs() <= 1))) {
          nv = Fx.mulDiv(vb, q, qb);
        }
        if (nv != v) {
          changed[m['id'] as int] = (type: t, value: nv);
          out.add((
            movementId: m['id'] as int,
            type: t,
            sourceType: m['source_type'] as String,
            sourceId: m['source_id'] as int,
            diff: -(nv - v), // COGS effect of a larger inbound value is lower
          ));
        }
        qa += q;
        va += v;
        qb += q;
        vb += nv;
        continue;
      }
      if (q == 0) {
        // value-only movements are part of the recorded value history
        va += v;
        vb += v;
        continue;
      }
      final o = -q, r = -v;
      var nb = r;
      // Only movements valued by the running average are re-costed. Legacy
      // rows without a basis fall back to the numeric match.
      final byAverage = basis != null
          ? basis == 'moving_average'
          : (qa > 0 && qb > 0 && cost(qa, va, o) == r);
      if (const {
            'sale',
            'purchase_return',
            'count_loss',
            'waste',
          }.contains(t) &&
          byAverage &&
          qa > 0 &&
          qb > 0) {
        nb = cost(qb, vb, o);
      }
      if (t == 'sale' && m['source_item_id'] != null) {
        saleChange[m['source_item_id'] as int] = (r, nb);
      }
      if (nb != r) {
        changed[m['id'] as int] = (type: t, value: nb);
        out.add((
          movementId: m['id'] as int,
          type: t,
          sourceType: m['source_type'] as String,
          sourceId: m['source_id'] as int,
          diff: nb - r,
        ));
      }
      qa += q;
      va -= r;
      qb += q;
      vb -= nb;
    }
    return out;
  }

  /// Mirror every movement of a source document (document cancellation).
  Future<void> reverseSource(
    String sourceType,
    int sourceId,
    String date, {
    bool skipLaterCheck = false,
  }) async {
    final all = await db.q(
      "SELECT * FROM inventory_movements WHERE source_type=? AND source_id=? AND type<>'reversal' AND reverses_id IS NULL",
      [sourceType, sourceId],
    );
    final already = {
      for (final r in await db.q(
        'SELECT reverses_id FROM inventory_movements WHERE source_type=? AND source_id=? AND reverses_id IS NOT NULL',
        [sourceType, sourceId],
      ))
        r['reverses_id'] as int,
    };
    final done = await db.scalarInt(
      "SELECT COUNT(*) FROM inventory_movements WHERE source_type=? AND source_id=? AND type='reversal'",
      [sourceType, sourceId],
    );
    if (done > 0) throw AppException('حركات المخزون معكوسة مسبقاً');
    final ms = all.where((m) => !already.contains(m['id'])).toList();
    if (ms.isEmpty && all.isNotEmpty) {
      throw AppException('حركات القيمة معكوسة مسبقاً');
    }
    for (final m in ms) {
      if (!skipLaterCheck && (m['qty_base'] as int) > 0) {
        final later = await db.scalarInt(
          "SELECT COUNT(*) FROM inventory_movements WHERE product_id=? AND id>? AND qty_base<0 AND type<>'reversal'",
          [m['product_id'], m['id']],
        );
        if (later > 0) {
          final p = await db.q1('SELECT name FROM products WHERE id=?', [
            m['product_id'],
          ]);
          throw AppException(
            'لا يمكن إلغاء المستند: توجد حركات بيع أو صرف لاحقة للمادة ${p?['name']} تعتمد على تكلفته. استخدم مرتجعاً أو مستند تصحيح.',
          );
        }
      }
    }
    for (final m in ms.reversed) {
      final q = m['qty_base'] as int;
      if (q == 0) {
        // value-only cost adjustment: mirror with the opposite value
        await adjustValue(
          productId: m['product_id'] as int,
          date: date,
          delta: -(m['value_base'] as int),
          sourceType: sourceType,
          sourceId: sourceId,
          docNo: m['doc_no'] as String?,
          notes: 'عكس تسوية تكلفة',
          reversesId: m['id'] as int,
        );
        continue;
      }
      final v = (m['value_base'] as int).abs();
      await move(
        productId: m['product_id'] as int,
        date: date,
        type: 'reversal',
        qtyBase: -q,
        valueBase: q < 0 ? v : null,
        costOverrideValue: q > 0 ? v : null,
        sourceType: sourceType,
        sourceId: sourceId,
        docNo: m['doc_no'] as String?,
        notes: 'عكس حركة',
        reversesId: m['id'] as int,
      );
    }
  }

  /// Integrity check: cached balances must equal the movement ledger.
  Future<List<DRow>> verifyBalances() => db.q(
    'SELECT p.id, p.name, COALESCE(b.qty,0) cached_qty, COALESCE(m.q,0) ledger_qty, COALESCE(b.value_base,0) cached_value, COALESCE(m.v,0) ledger_value '
    'FROM products p LEFT JOIN stock_balances b ON b.product_id=p.id '
    'LEFT JOIN (SELECT product_id, SUM(qty_base) q, SUM(value_base) v FROM inventory_movements GROUP BY product_id) m ON m.product_id=p.id '
    'WHERE COALESCE(b.qty,0)<>COALESCE(m.q,0) OR COALESCE(b.value_base,0)<>COALESCE(m.v,0)',
  );

  // ---- opening stock ----
  Future<void> postOpening(
    int productId,
    int qtyBase,
    int totalCostBase,
    String date,
  ) async {
    acc.session().need('inventory:add');
    final ex = await db.scalarInt(
      "SELECT COUNT(*) FROM inventory_movements WHERE product_id=? AND type='opening'",
      [productId],
    );
    if (ex > 0) throw AppException('الرصيد الافتتاحي مسجل مسبقاً لهذه المادة');
    await db.transaction(() async {
      await move(
        productId: productId,
        date: date,
        type: 'opening',
        qtyBase: qtyBase,
        valueBase: totalCostBase,
        sourceType: 'opening',
        sourceId: productId,
      );
      final base = await acc.baseCurrency();
      await acc.post(
        date: date,
        sourceType: 'opening_stock',
        sourceId: productId,
        description: 'رصيد افتتاحي مخزون',
        lines: [
          JLine.dr('1100', totalCostBase, currency: base),
          JLine.cr('3900', totalCostBase, currency: base),
        ],
      );
    });
  }

  // ---- stock count (جرد) ----
  /// items: productId -> actual qty (base). Posts gains/losses at average cost.
  Future<int> postCount(
    String date,
    Map<int, ({int actual, String reason})> items, {
    String? notes,
  }) async {
    acc.session().need('inventory:add');
    return db.transaction(() async {
      await acc.checkPeriodOpen(date);
      final year = acc.fiscalYear(date);
      final no = await acc.nextNumber('count', year);
      final id = await db.ins(
        "INSERT INTO stock_counts(number,fiscal_year,date,status,notes,created_by) VALUES(?,?,?,'posted',?,?)",
        [no, year, date, notes, acc.userId],
      );
      final base = await acc.baseCurrency();
      var gain = 0, loss = 0;
      for (final e in items.entries) {
        if (e.value.actual < 0)
          throw AppException('الكمية الفعلية لا يمكن أن تكون سالبة');
        final b = await balance(e.key);
        final diff = e.value.actual - b.qty;
        var diffValue = 0;
        if (diff != 0) {
          if (diff > 0) {
            diffValue = Fx.mulDiv(await avgCost(e.key), diff, Fx.qScale);
            final note = b.qty < 0
                ? 'رصيد دفتري سالب: راجع مشتريات/نقلات غير مسجلة. ${e.value.reason}'
                : e.value.reason;
            if (receipts != null) {
              await receipts!.receive(
                productId: e.key,
                date: date,
                type: 'count_gain',
                qtyBase: diff,
                valueBase: diffValue,
                sourceType: 'stock_count',
                sourceId: id,
                itemId: e.key,
                docNo: '$year-$no',
                notes: note,
              );
            } else {
              await move(
                productId: e.key,
                date: date,
                type: 'count_gain',
                qtyBase: diff,
                valueBase: diffValue,
                sourceType: 'stock_count',
                sourceId: id,
                docNo: '$year-$no',
                notes: note,
              );
            }
            gain += diffValue;
          } else {
            diffValue = await move(
              productId: e.key,
              date: date,
              type: e.value.reason == 'تلف أو هدر' ? 'waste' : 'count_loss',
              qtyBase: diff,
              sourceType: 'stock_count',
              sourceId: id,
              docNo: '$year-$no',
              notes: e.value.reason,
            );
            loss += diffValue;
            diffValue = -diffValue;
          }
        }
        await db.ins(
          'INSERT INTO stock_count_items(count_id,product_id,book_qty,actual_qty,diff_qty,diff_value,reason) VALUES(?,?,?,?,?,?,?)',
          [id, e.key, b.qty, e.value.actual, diff, diffValue, e.value.reason],
        );
      }
      if (gain > 0 || loss > 0) {
        await acc.post(
          date: date,
          sourceType: 'stock_count',
          sourceId: id,
          description: 'جرد مخزون رقم $year-$no',
          lines: [
            if (gain > 0) JLine.dr('1100', gain, currency: base),
            if (loss > 0) JLine.dr('5600', loss, currency: base),
            if (gain > 0) JLine.cr('5600', gain, currency: base),
            if (loss > 0) JLine.cr('1100', loss, currency: base),
          ],
        );
      }
      await acc.audit(
        'post',
        'stock_count',
        id,
        newData: {'items': items.length},
      );
      return id;
    });
  }
}
