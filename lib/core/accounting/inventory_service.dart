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

  /// Set while a posted sale is edited in place on its own date: the movements
  /// recorded after that date stay where they are.
  bool backdating = false;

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

  /// Unit costs to charge instead of today's average while a sale is edited:
  /// what each material cost on the day of the sale. Set around the rewrite.
  Map<int, int> asOf = const {};

  static const _live =
      "m.type<>'reversal' AND NOT EXISTS(SELECT 1 FROM inventory_movements r WHERE r.reverses_id=m.id)";

  /// The unit cost of each material as it stood where [invoiceId] drew it,
  /// or at the end of [date] when the edit moves the sale to another day.
  Future<Map<int, int>> costsBefore(int invoiceId, String date) async {
    final out = <int, int>{};
    for (final own in await db.q(
      "SELECT product_id p, MIN(id) first, MIN(date) d FROM inventory_movements WHERE source_type='invoice' AND source_id=? GROUP BY product_id",
      [invoiceId],
    )) {
      final same = own['d'] == date;
      final r = await db.q1(
        'SELECT COALESCE(SUM(qty_base),0) q, COALESCE(SUM(value_base),0) v FROM inventory_movements m '
        "WHERE product_id=? AND $_live AND NOT (source_type='invoice' AND source_id=?) "
        'AND (date<? OR (date=? AND (? OR id<?)))',
        [own['p'], invoiceId, date, date, same ? 0 : 1, own['first']],
      );
      final q = r!['q'] as int, v = r['v'] as int;
      if (q > 0 && v > 0) {
        out[own['p'] as int] = Fx.mulDiv(v, Fx.qScale, q);
      }
    }
    return out;
  }

  /// The lowest quantity each material ever stood at, at the end of a day.
  Future<Map<int, int>> lows(Iterable<int> products) async {
    final out = <int, int>{};
    for (final id in products) {
      var running = 0, low = 0;
      for (final r in await db.q(
        'SELECT SUM(qty_base) q FROM inventory_movements m WHERE product_id=? AND $_live GROUP BY date ORDER BY date',
        [id],
      )) {
        running += r['q'] as int;
        if (running < low) low = running;
      }
      out[id] = low;
    }
    return out;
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
        final then = backdating ? asOf[productId] : null;
        value = Fx.mulDiv(then ?? await avgCost(productId), out, Fx.qScale);
        // a unit cost rounded up must not take more than the stock is worth
        if (b.qty > 0 && b.value >= 0 && value > b.value) {
          value = Fx.mulDiv(b.value, out, b.qty);
        }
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
        !(b.qty < 0 && newQty <= 0) &&
        // undoing a receipt that had covered sales: the shortage comes back
        !(type == 'reversal' && newQty < 0)) {
      throw AppException(
        'العملية تجعل قيمة المخزون سالبة؛ لا يمكن تنفيذها (استخدم مرتجعاً أو تسوية جرد معتمدة)',
      );
    }
    if (newQty == 0 && newValue != 0 && b.qty >= 0) {
      throw AppException(
        'العملية تترك قيمة مخزنية دون كمية؛ راجع التكلفة قبل التنفيذ',
      );
    }
    if (type != 'reversal' && !backdating) {
      // an undone movement and its reversal leave nothing behind them, so
      // they hold no date
      final last = await db.q1(
        "SELECT MAX(date) d FROM inventory_movements m WHERE product_id=? AND type<>'reversal' "
        'AND NOT EXISTS(SELECT 1 FROM inventory_movements r WHERE r.reverses_id=m.id)',
        [productId],
      );
      final ld = last?['d'] as String?;
      if (ld != null && date.compareTo(ld) < 0) {
        throw AppException(
          'لا يمكن تسجيل حركة بتاريخ $date لأن آخر حركة لهذه المادة بتاريخ $ld (يفسد المتوسط المرجح). اختر تاريخ $ld أو بعده.',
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
    String costBasis = 'cost_adjustment',
  }) async {
    if (delta == 0) return;
    final b = await balance(productId);
    await db.ins(
      'INSERT INTO stock_balances(product_id,qty,value_base) VALUES(?,?,?) ON CONFLICT(product_id) DO UPDATE SET value_base=excluded.value_base',
      [productId, b.qty, b.value + delta],
    );
    await db.ins(
      "INSERT INTO inventory_movements(product_id,date,type,qty_base,unit_cost_base,value_base,source_type,source_id,doc_no,notes,user_id,ts,cost_basis,reverses_id) VALUES(?,?,'cost_adjustment',0,0,?,?,?,?,?,?,?,?,?)",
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
        costBasis,
        reversesId,
      ],
    );
  }

  /// Corrections already made to the value of each movement of [productId]
  /// (re-costing never edits history; the effective value is the recorded one
  /// plus these).
  Future<Map<int, int>> _reprices(int productId) async => {
    for (final r in await db.q(
      'SELECT c.movement_id m, SUM(c.delta) d FROM cost_reprices c JOIN inventory_movements im ON im.id=c.movement_id WHERE im.product_id=? GROUP BY c.movement_id',
      [productId],
    ))
      r['m'] as int: r['d'] as int,
  };

  Future<void> _addReprice(
    int movementId,
    int delta,
    String src,
    int srcId,
  ) => db.ins(
    'INSERT INTO cost_reprices(movement_id,delta,source_type,source_id,created_at) VALUES(?,?,?,?,?)',
    [movementId, delta, src, srcId, DateTime.now().toIso8601String()],
  );

  /// A cancelled billing document takes its value corrections back.
  Future<void> undoReprices(String sourceType, int sourceId) => db.upd(
    "INSERT INTO cost_reprices(movement_id,delta,source_type,source_id,created_at) SELECT movement_id,-delta,source_type||'_cancel',source_id,strftime('%Y-%m-%dT%H:%M:%S','now') FROM cost_reprices WHERE source_type=? AND source_id=?",
    [sourceType, sourceId],
  );

  /// Incremental re-costing. [seeds] are value changes (positive magnitude) of
  /// specific movements of [productId], e.g. a receipt that got its actual cost.
  /// The later movements are replayed on EFFECTIVE values, only the new
  /// differences are returned (callers book them as dated cost adjustments) and
  /// remembered in cost_reprices so a later run never books them again.
  /// Moving-average outbounds follow the average; a mixed sale re-prices only
  /// its covered part; returns follow the sale they undo.
  Future<
    List<
      ({int movementId, String type, String sourceType, int sourceId, int diff})
    >
  >
  repriceAfter(
    int productId,
    Map<int, int> seeds, {
    required String sourceType,
    required int sourceId,
  }) async {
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
    if (seeds.isEmpty) return out;
    final from = seeds.keys.reduce((a, b) => a < b ? a : b);
    final extra = await _reprices(productId);
    int eff(DRow m) =>
        (m['value_base'] as int).abs() + (extra[m['id'] as int] ?? 0);
    var qa = 0, va = 0;
    for (final m in await db.q(
      'SELECT * FROM inventory_movements WHERE product_id=? AND id<? ORDER BY id',
      [productId, from],
    )) {
      final q = m['qty_base'] as int;
      if (q == 0) {
        if (m['cost_basis'] != 'reprice') va += m['value_base'] as int;
      } else {
        qa += q;
        va += q > 0 ? eff(m) : -eff(m);
      }
    }
    var qb = qa, vb = va;
    int cost(int q, int v, int o) {
      if (o >= q) return v;
      return Fx.mulDiv(Fx.mulDiv(v, Fx.qScale, q), o, Fx.qScale);
    }

    // sale item -> (old, new, qty) total effective cost, for later returns
    final saleChange = <int, (int, int, int)>{};
    final saleMoves = <int, DRow>{};
    // movements whose value changed, so that their reversal follows them
    final changed = <int, ({String type, int value})>{};
    Future<int> settled(int itemId) => db.scalarInt(
      "SELECT COALESCE(SUM(amount),0) FROM cost_adjustments WHERE invoice_item_id=? AND source_type='neg_settle'",
      [itemId],
    );
    final rows = await db.q(
      'SELECT * FROM inventory_movements WHERE product_id=? AND id>=? ORDER BY id',
      [productId, from],
    );
    // The share of a value change [dv] of [units] inbound units that belongs to
    // the negative sales those units settled.
    Future<void> passOn(List<DRow> sets, int dv, int units) async {
      final covered = sets.fold<int>(0, (a, s) => a + (s['qty'] as int));
      if (covered <= 0 || units <= 0) return;
      var left = Fx.mulDiv(dv, covered < units ? covered : units, units);
      var qtyLeft = covered;
      for (final s in sets) {
        final item = s['item'] as int;
        final part = Fx.mulDiv(left, s['qty'] as int, qtyLeft);
        left -= part;
        qtyLeft -= s['qty'] as int;
        final sm =
            saleMoves[item] ??
            await db.q1(
              "SELECT * FROM inventory_movements WHERE source_item_id=? AND type='sale'",
              [item],
            );
        if (part == 0 || sm == null) continue;
        out.add((
          movementId: sm['id'] as int,
          type: 'sale',
          sourceType: 'invoice',
          sourceId: sm['source_id'] as int,
          diff: part,
        ));
        await _addReprice(sm['id'] as int, part, sourceType, sourceId);
        final ch = saleChange[item];
        final old = ch?.$1 ?? eff(sm) + await settled(item);
        saleChange[item] = (
          old,
          (ch?.$2 ?? old) + part,
          (sm['qty_base'] as int).abs(),
        );
        vb -= part;
      }
    }

    for (final m in rows) {
      final id = m['id'] as int;
      final q = m['qty_base'] as int;
      final t = m['type'] as String;
      final basis = m['cost_basis'] as String?;
      if (q == 0) {
        // 'reprice' rows are consequences of earlier runs, already part of the
        // effective values
        if (basis != 'reprice') {
          va += m['value_base'] as int;
          vb += m['value_base'] as int;
        }
        continue;
      }
      final r = eff(m), seed = seeds[id] ?? 0;
      var nv = r + seed;
      final revOf = m['reverses_id'] as int?;
      final orig = t == 'reversal' && revOf != null ? changed[revOf] : null;
      if (orig != null) {
        // A reversal carries its original's NEW value; the difference is booked
        // against the original so the pair nets to zero.
        nv = orig.value;
        out.add((
          movementId: revOf!,
          type: orig.type,
          sourceType: m['source_type'] as String,
          sourceId: m['source_id'] as int,
          diff: q > 0 ? -(nv - r) : nv - r,
        ));
        // goods that came back and covered negative sales pass their share on
        if (q > 0 && nv != r) {
          final own = await db.scalarInt(
            'SELECT COALESCE(SUM(l.original_negative_qty),0) FROM negative_stock_layers l JOIN inventory_movements o ON o.source_item_id=l.source_invoice_item_id WHERE o.id=?',
            [revOf],
          );
          await passOn(
            await db.q(
              'SELECT s.qty, l.source_invoice_item_id item FROM negative_stock_settlements s JOIN negative_stock_layers l ON l.id=s.layer_id WHERE s.in_source_type=? AND s.in_source_id=? AND s.in_item_id=? ORDER BY s.id',
              ['${m['source_type']}_cancel', m['source_id'], revOf],
            ),
            nv - r,
            q - own,
          );
        }
      } else if (q > 0) {
        // returned GOODS follow the re-costed sale they undo. The part that
        // only cancelled the sale's own negative layer keeps its provisional
        // cost: those units never existed, so no purchase price applies.
        final itemId = m['source_item_id'] as int?;
        if (t == 'sale_return' && itemId != null) {
          final oi = await db.q1(
            'SELECT original_item_id FROM invoice_items WHERE id=?',
            [itemId],
          );
          final item = oi?['original_item_id'] as int?;
          final ch = item == null ? null : saleChange[item];
          if (ch != null && !await _cancelledLayer(m, item!)) {
            final cancelled = await db.scalarInt(
              "SELECT COALESCE(SUM(y.qty),0) FROM layer_returns y JOIN negative_stock_layers l ON l.id=y.layer_id WHERE y.status='active' AND l.source_invoice_item_id=?",
              [item],
            );
            // the change belongs to the units that really left stock
            final real = ch.$3 - cancelled;
            if (real > 0) nv = r + Fx.mulDiv(ch.$2 - ch.$1, q, real) + seed;
          }
        }
        // a count surplus was valued at the running average
        if (t == 'count_gain' &&
            qa > 0 &&
            qb > 0 &&
            (basis == 'moving_average' ||
                (basis == null && (Fx.mulDiv(va, q, qa) - r).abs() <= 1))) {
          nv = Fx.mulDiv(vb, q, qb);
        }
        final dv = nv - r - seed;
        if (dv != 0) {
          out.add((
            movementId: id,
            type: t,
            sourceType: m['source_type'] as String,
            sourceId: m['source_id'] as int,
            diff: -dv, // a dearer inbound lowers cost of goods sold
          ));
          // part of it covered earlier negative sales: pass that share on
          await passOn(
            await db.q(
              'SELECT s.qty, l.source_invoice_item_id item FROM negative_stock_settlements s JOIN negative_stock_layers l ON l.id=s.layer_id WHERE s.in_source_type=? AND s.in_source_id=? AND s.in_item_id IN (0,?) ORDER BY s.id',
              [m['source_type'], m['source_id'], m['source_item_id'] ?? 0],
            ),
            dv,
            q,
          );
        }
      } else {
        final o = -q;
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
        } else if (t == 'sale' &&
            (basis == 'provisional_negative' || basis == 'manual_estimate') &&
            qa > 0 &&
            qb > 0 &&
            o > qa) {
          // mixed sale: the part taken from stock cost exactly the stock value
          // then (va); the uncovered part keeps its provisional cost
          nb = vb + (r - va);
        }
        nv = nb + seed;
        final itemId = m['source_item_id'] as int?;
        if (t == 'sale' && itemId != null) {
          final adj = await settled(itemId);
          saleMoves[itemId] = m;
          saleChange[itemId] = (r + adj, nv + adj, -q);
        }
        if (nv - r - seed != 0) {
          out.add((
            movementId: id,
            type: t,
            sourceType: m['source_type'] as String,
            sourceId: m['source_id'] as int,
            diff: nv - r - seed,
          ));
        }
      }
      if (nv != r) {
        changed[id] = (type: t, value: nv);
        await _addReprice(id, nv - r, sourceType, sourceId);
      }
      qa += q;
      qb += q;
      va += q > 0 ? r : -r;
      vb += q > 0 ? nv : -nv;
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
          "SELECT COUNT(*) FROM inventory_movements m WHERE product_id=? AND id>? AND qty_base<0 AND $_live",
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
      final repriced = await db.scalarInt(
        'SELECT COALESCE(SUM(delta),0) FROM cost_reprices WHERE movement_id=?',
        [m['id']],
      );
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
          costBasis: m['cost_basis'] == 'reprice'
              ? 'reprice'
              : 'cost_adjustment',
        );
        continue;
      }
      final v = (m['value_base'] as int).abs() + repriced;
      if (q < 0) await receipts?.coverByReversal(m, v, date);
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
      "SELECT COUNT(*) FROM inventory_movements WHERE product_id=? AND type='opening' AND source_type='opening'",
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

  /// Takes the opening stock back so it can be entered again. Refused once
  /// later sales were costed on it.
  Future<void> deleteOpening(int productId) async {
    acc.session().need('inventory:add');
    await db.transaction(() async {
      final m = await db.q1(
        "SELECT * FROM inventory_movements WHERE product_id=? AND type='opening' AND source_type='opening'",
        [productId],
      );
      if (m == null) throw AppException('لا رصيد افتتاحي لهذه المادة');
      final date = m['date'] as String;
      await acc.checkPeriodOpen(date);
      await reverseSource('opening', productId, date);
      await db.upd(
        "DELETE FROM journal_lines WHERE entry_id IN (SELECT id FROM journal_entries WHERE source_type='opening_stock' AND source_id=?)",
        [productId],
      );
      await db.upd(
        "DELETE FROM journal_entries WHERE source_type='opening_stock' AND source_id=?",
        [productId],
      );
      // the movement and its undoing stay as history, out of a new entry's way
      await db.upd(
        "UPDATE inventory_movements SET source_type='opening_deleted' WHERE source_type='opening' AND source_id=?",
        [productId],
      );
      await acc.audit('delete', 'opening_stock', productId, oldData: m);
    });
  }

  /// Removes a stock count and its differences; it goes to the bin.
  Future<void> deleteCount(int id) async {
    acc.session().need('inventory:add');
    final c = await db.q1('SELECT date FROM stock_counts WHERE id=?', [id]);
    if (c == null) throw AppException('الجرد غير موجود');
    await acc.discard(
      table: 'stock_counts',
      source: 'stock_count',
      id: id,
      cancelOld: () async {
        final covered = await db.scalarInt(
          "SELECT COUNT(*) FROM negative_stock_settlements WHERE in_source_type='stock_count' AND in_source_id=?",
          [id],
        );
        if (covered > 0) {
          throw AppException(
            'لا يمكن حذف الجرد: غطّى كميات مباعة بالسالب وسُوّيت تكلفتها. صحّحه بجرد جديد.',
          );
        }
        final later = await db.scalarInt(
          'SELECT COUNT(*) FROM stock_count_items i JOIN stock_counts s ON s.id=i.count_id '
          "WHERE s.status='posted' AND s.id<>? AND (s.date>? OR (s.date=? AND s.id>?)) "
          'AND i.product_id IN (SELECT product_id FROM stock_count_items WHERE count_id=?)',
          [id, c['date'], c['date'], id, id],
        );
        if (later > 0) {
          throw AppException(
            'لا يمكن حذف هذا الجرد: بعده جرد أحدث للمادة نفسها يعتمد عليه. احذف الأحدث أولاً.',
          );
        }
        await reverseSource('stock_count', id, c['date'] as String);
      },
    );
  }

  /// What a surplus is worth: the average, else the provisional cost of the
  /// sales it covers. Never silently nothing.
  Future<int> _surplusCost(int productId) async {
    var cost = await avgCost(productId);
    if (cost <= 0) {
      final r = await db.q1(
        "SELECT provisional_unit_cost c FROM negative_stock_layers WHERE product_id=? AND status IN ('open','partial') AND provisional_unit_cost>0 ORDER BY id DESC LIMIT 1",
        [productId],
      );
      cost = (r?['c'] as int?) ?? 0;
    }
    if (cost <= 0) {
      final p = await db.q1('SELECT name FROM products WHERE id=?', [
        productId,
      ]);
      throw NeedEstimatedCost(productId, '${p?['name']}');
    }
    return cost;
  }

  // ---- stock count (جرد) ----
  /// items: productId -> actual qty (base). Posts gains/losses at average cost.
  Future<int> postCount(
    String date,
    Map<int, ({int actual, String reason})> items, {
    String? notes,
    // unit cost of a surplus of a material with no cost to go by
    Map<int, int> costs = const {},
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
            diffValue = Fx.mulDiv(
              costs[e.key] ?? await _surplusCost(e.key),
              diff,
              Fx.qScale,
            );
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

  /// Did this sale-return movement only cancel the sale's negative layer?
  /// Marked on posting; older rows are recognised by their layer_returns row.
  Future<bool> _cancelledLayer(DRow m, int saleItemId) async {
    if (m['cost_basis'] == 'layer_cancel') return true;
    if (m['cost_basis'] != null) return false;
    return await db.q1(
          "SELECT 1 FROM layer_returns y JOIN negative_stock_layers l ON l.id=y.layer_id WHERE y.return_invoice_id=? AND l.source_invoice_item_id=? AND y.qty=? AND y.cost=?",
          [m['source_id'], saleItemId, m['qty_base'], m['value_base']],
        ) !=
        null;
  }
}
