import '../database/app_database.dart';
import '../fixed.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';

/// Editing a purchase that later documents were costed on: the later stock
/// movements are lifted, the purchase is posted again with its new content and
/// the same movements are put back in their order, costed as if the purchase
/// had been typed right the first time. Only costs change: the later documents
/// keep their quantities, prices, numbers and money.
class RecostService {
  RecostService(this.db, this.acc, this.inv);
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;

  static const _refused = 'لا يمكن تعديل المستند:';

  /// True when stock moved after purchase [id] in a way that rests on it: an
  /// issue of one of its materials, or anything dated after it (posting it
  /// again would then be out of order).
  /// [newDate] is the date the edit moves the purchase to, when it does.
  Future<bool> needed(int id, Set<int> newProducts, [String? newDate]) async {
    final (date, cuts) = await _cuts(id, newProducts, newDate);
    if (date == null) return false;
    for (final e in cuts.entries) {
      final n = await db.scalarInt(
        'SELECT COUNT(*) FROM inventory_movements WHERE product_id=? AND id>=? '
        "AND NOT (source_type='invoice' AND source_id=?) "
        "AND (date>? OR (qty_base<0 AND type<>'reversal'))",
        [e.key, e.value, id, date],
      );
      if (n > 0) return true;
    }
    return false;
  }

  /// Per material, the movement id from which the ledger rests on purchase
  /// [id]. A material the purchase already has is cut at its own movement; one
  /// being added is cut at the first movement dated after the purchase. Ids are
  /// only ordered within one material, hence one cut for each.
  Future<(String?, Map<int, int>)> _cuts(
    int id,
    Set<int> newProducts, [
    String? newDate,
  ]) async {
    final own = await db.q(
      'SELECT product_id p, MIN(id) first, MIN(date) d FROM inventory_movements '
      "WHERE source_type='invoice' AND source_id=? GROUP BY product_id",
      [id],
    );
    if (own.isEmpty) return (null, <int, int>{});
    final was = own.first['d'] as String;
    // moved to an earlier day, everything after that day rests on it too
    final earlier = newDate != null && newDate.compareTo(was) < 0;
    final date = earlier ? newDate : was;
    final cuts = {for (final r in own) r['p'] as int: r['first'] as int};
    for (final p in {...newProducts, if (earlier) ...cuts.keys}) {
      final first = await db.scalarInt(
        'SELECT COALESCE(MIN(id),0) FROM inventory_movements WHERE product_id=? AND date>?',
        [p, date],
      );
      // nothing after it: the material is simply added
      final own = cuts[p];
      if (first > 0 && (own == null || first < own)) cuts[p] = first;
    }
    return (date, cuts);
  }

  /// Takes purchase [id] and everything resting on it out of the stock ledger,
  /// runs [post] (which posts the edited purchase), then puts the later
  /// movements back. Call inside a transaction.
  Future<void> around(
    int id,
    Set<int> newProducts,
    Future<void> Function() post, [
    String? newDate,
  ]) async {
    final (_, cuts) = await _cuts(id, newProducts, newDate);
    // the cuts are row ids read from this database
    final from = cuts.entries
        .map((e) => '(product_id=${e.key} AND id>=${e.value})')
        .join(' OR ');
    final products = {...cuts.keys, ...newProducts}.toList();
    final later = await db.q(
      'SELECT * FROM inventory_movements WHERE ($from) '
      "AND NOT (source_type='invoice' AND source_id=?) ORDER BY id",
      [id],
    );
    await _refuseUnsupported(id, from, products, later);
    final dates = {
      for (final m in later.where((m) => m['type'] != 'reversal'))
        m['date'] as String,
    };
    for (final d in dates) {
      await acc.checkPeriodOpen(d);
    }

    final was = await _quantities(id);
    await db.upd('DELETE FROM inventory_movements WHERE $from', const []);
    for (final p in products) {
      await db.upd(
        'INSERT INTO stock_balances(product_id,qty,value_base) '
        'SELECT ?,COALESCE(SUM(qty_base),0),COALESCE(SUM(value_base),0) FROM inventory_movements WHERE product_id=? '
        'ON CONFLICT(product_id) DO UPDATE SET qty=excluded.qty,value_base=excluded.value_base',
        [p, p],
      );
    }
    await post();
    await _refuseCountedQuantityChange(id, was, await _quantities(id));
    await _replay(later);
  }

  Future<Map<int, int>> _quantities(int id) async => {
    for (final r in await db.q(
      "SELECT product_id p, SUM(qty_base) q FROM inventory_movements WHERE source_type='invoice' AND source_id=? GROUP BY product_id",
      [id],
    ))
      r['p'] as int: r['q'] as int,
  };

  /// A later stock count stated what was on the shelf: its difference was
  /// measured against the old quantity and cannot be carried over.
  Future<void> _refuseCountedQuantityChange(
    int id,
    Map<int, int> was,
    Map<int, int> now,
  ) async {
    for (final p in {...was.keys, ...now.keys}) {
      if (was[p] == now[p]) continue;
      final counted = await db.scalarInt(
        'SELECT COUNT(*) FROM stock_count_items i JOIN stock_counts c ON c.id=i.count_id JOIN invoices v ON v.id=? WHERE i.product_id=? AND c.number>0 AND c.date>=v.date',
        [id, p],
      );
      if (counted > 0) {
        throw AppException(
          '$_refused تغيير الكمية غير ممكن لأن المادة جُردت بعد هذه الفاتورة. عدّل السعر فقط أو سجّل جرداً جديداً.',
        );
      }
    }
  }

  Future<void> _refuseUnsupported(
    int id,
    String from,
    List<int> products,
    List<DRow> later,
  ) async {
    final marks = List.filled(products.length, '?').join(',');
    Never refuse(String why) => throw AppException('$_refused $why');
    final negative = await db.scalarInt(
      'SELECT COUNT(*) FROM inventory_movements WHERE ($from) '
      "AND (qty_base=0 OR cost_basis IN ('provisional_negative','manual_estimate','layer_cancel'))",
      const [],
    );
    final open = await db.scalarInt(
      'SELECT COUNT(*) FROM negative_stock_layers WHERE product_id IN ($marks) AND remaining_negative_qty>0',
      products,
    );
    // the purchase itself covered a sale made below zero: that settlement is
    // only undone by the ordinary correction, which needs nothing after it
    final settled = await db.scalarInt(
      "SELECT (SELECT COUNT(*) FROM negative_stock_settlements WHERE in_source_type='invoice' AND in_source_id=?)"
      "+(SELECT COUNT(*) FROM cost_adjustments WHERE source_type='invoice' AND source_id=?)",
      [id, id],
    );
    if (negative + open + settled > 0) {
      refuse(
        'بعض هذه المواد بيعت بالسالب أو سُوّيت تكلفتها بعد هذه الفاتورة. استخدم مرتجع شراء.',
      );
    }
    final trips = await db.scalarInt(
      'SELECT (SELECT COUNT(*) FROM equipment_trips WHERE purchase_invoice_id=?)'
      '+(SELECT COUNT(*) FROM receipt_billings WHERE invoice_id=?)'
      '+(SELECT COUNT(*) FROM cost_reprices c JOIN inventory_movements m ON m.id=c.movement_id WHERE m.id IN (SELECT id FROM inventory_movements WHERE $from))',
      [id, id],
    );
    if (trips > 0) {
      refuse(
        'الفاتورة أو المبيعات بعدها مرتبطة بنقلات مفوترة. ألغِ الفاتورة أو استخدم مرتجع شراء.',
      );
    }
    final returns = await db.scalarInt(
      'SELECT COUNT(*) FROM invoices WHERE original_invoice_id=?',
      [id],
    );
    if (returns > 0) refuse('للفاتورة مرتجعات مسجلة عليها.');
    if (later.any(
      (m) => !const ['invoice', 'stock_count'].contains(m['source_type']),
    )) {
      refuse('توجد حركات لاحقة من نوع لا يُعاد حساب تكلفته.');
    }
  }

  Future<void> _replay(List<DRow> later) async {
    final cost = <int, int>{}; // old movement id -> new value
    final moved = <int, int>{}; // old movement id -> new movement id
    final changed = <(String, int)>{};
    final used = <int>{}; // invoice items already matched
    for (final m in later) {
      final old = m['id'] as int;
      final pid = m['product_id'] as int;
      final type = m['type'] as String;
      final q = m['qty_base'] as int;
      final source = m['source_type'] as String;
      final sid = m['source_id'] as int;
      final of = m['reverses_id'] as int?;
      final recorded = (m['value_base'] as int).abs();

      int? inValue, outValue;
      final item = type == 'sale' || type == 'sale_return'
          ? await _item(m, used)
          : null;
      if (type == 'reversal') {
        final v = cost[of] ?? recorded;
        q > 0 ? inValue = v : outValue = v;
      } else if (type == 'sale_return') {
        inValue = await _returnCost(item!);
      } else if (type == 'count_gain') {
        inValue = Fx.mulDiv(await inv.avgCost(pid), q, Fx.qScale);
      } else if (q > 0) {
        inValue = recorded;
      }

      final int value;
      try {
        value = await inv.move(
          productId: pid,
          date: m['date'] as String,
          type: type,
          qtyBase: q,
          valueBase: inValue,
          costOverrideValue: outValue,
          sourceType: source,
          sourceId: sid,
          docNo: m['doc_no'] as String?,
          notes: m['notes'] as String?,
          sourceItemId: m['source_item_id'] as int?,
          reversesId: of == null ? null : moved[of] ?? of,
          costBasis: m['cost_basis'] as String?,
        );
      } on AppException catch (e) {
        throw AppException(
          '$_refused الكمية الجديدة لا تكفي ما صُرف بعدها (${m['doc_no'] ?? m['date']}).\n${e.message}',
        );
      }
      final id = await db.scalarInt('SELECT MAX(id) FROM inventory_movements');
      await db.upd('UPDATE inventory_movements SET ts=?,user_id=? WHERE id=?', [
        m['ts'],
        m['user_id'],
        id,
      ]);
      moved[old] = id;
      cost[old] = value;
      if (value == recorded) continue;
      changed.add((source, sid));
      if (type == 'sale') {
        await db.upd(
          'UPDATE invoice_items SET cost_value=?, unit_cost_base=? WHERE id=?',
          [value, Fx.mulDiv(value, Fx.qScale, -q), item!['id']],
        );
      }
      if (source == 'stock_count') {
        await db.upd(
          'UPDATE stock_count_items SET diff_value=? WHERE count_id=? AND product_id=?',
          [q > 0 ? value : -value, sid, pid],
        );
      }
    }
    for (final (source, sid) in changed) {
      await _rebook(source, sid);
    }
  }

  /// The invoice line a movement was posted for.
  Future<DRow> _item(DRow m, Set<int> used) async {
    final direct = m['source_item_id'] as int?;
    final rows = direct != null
        ? await db.q('SELECT * FROM invoice_items WHERE id=?', [direct])
        : (await db.q(
            'SELECT * FROM invoice_items WHERE invoice_id=? AND product_id=? AND qty_base=? ORDER BY id',
            [m['source_id'], m['product_id'], (m['qty_base'] as int).abs()],
          )).where((r) => !used.contains(r['id'])).toList();
    if (rows.isEmpty) {
      throw AppException('$_refused تعذّر ربط حركة مخزون ببند فاتورتها.');
    }
    used.add(rows.first['id'] as int);
    return rows.first;
  }

  /// A return gives back its share of what the sold line now costs, after the
  /// returns already back on the shelf (the last one takes the remainder).
  Future<int> _returnCost(DRow item) async {
    final sold = (await db.q1('SELECT * FROM invoice_items WHERE id=?', [
      item['original_item_id'],
    ]))!;
    final prior = (await db.q1(
      'SELECT COALESCE(SUM(ii.qty_base),0) q, COALESCE(SUM(ii.cost_value),0) c '
      'FROM invoice_items ii JOIN invoices v ON v.id=ii.invoice_id '
      "WHERE ii.original_item_id=? AND v.status='posted' AND (v.id<>? OR ii.id<?) "
      "AND EXISTS(SELECT 1 FROM inventory_movements m WHERE m.source_type='invoice' AND m.source_id=v.id AND m.product_id=ii.product_id)",
      [sold['id'], item['invoice_id'], item['id']],
    ))!;
    final q = item['qty_base'] as int;
    final restQ = (sold['qty_base'] as int) - (prior['q'] as int);
    final restC = (sold['cost_value'] as int) - (prior['c'] as int);
    final c = q >= restQ ? restC : Fx.mulDiv(restC, q, restQ);
    await db.upd(
      'UPDATE invoice_items SET cost_value=?, unit_cost_base=? WHERE id=?',
      [c, sold['unit_cost_base'], item['id']],
    );
    return c;
  }

  /// Rewrites the cost lines of a document's entry (and of the entry that
  /// reversed it) from its movements; every other line stays as posted.
  Future<void> _rebook(String source, int sid) async {
    final moves = await db.q(
      "SELECT type,qty_base,value_base FROM inventory_movements WHERE source_type=? AND source_id=? AND type<>'reversal'",
      [source, sid],
    );
    var out = 0, back = 0;
    for (final m in moves) {
      final v = (m['value_base'] as int).abs();
      (m['qty_base'] as int) > 0 ? back += v : out += v;
    }
    final doc = source == 'invoice'
        ? (await db.q1('SELECT doc_type FROM invoices WHERE id=?', [sid]))!
        : const <String, Object?>{'doc_type': 'count'};
    final type = doc['doc_type'] as String;
    if (type == 'purchase') return;
    final base = await acc.baseCurrency();
    for (final e in await db.q(
      'SELECT id,kind FROM journal_entries WHERE source_type=? AND source_id=?',
      [source, sid],
    )) {
      final entry = e['id'] as int;
      final reversal = e['kind'] == 'reversal';
      await db.upd(
        'DELETE FROM journal_lines WHERE entry_id=? AND account_id IN (SELECT id FROM accounts WHERE code IN (\'1100\',\'5100\',\'5600\'))',
        [entry],
      );
      // positive = debit, as first posted
      final lines = <(String, int)>[
        if (type == 'sale') ...[('5100', out), ('1100', -out)],
        if (type == 'sale_return') ...[('1100', back), ('5100', -back)],
        if (type == 'count') ...[
          ('1100', back),
          ('5600', out),
          ('5600', -back),
          ('1100', -out),
        ],
      ];
      if (type == 'purchase_return') {
        final refund = await db.scalarInt(
          'SELECT COALESCE(SUM(debit_base-credit_base),0) FROM journal_lines WHERE entry_id=?',
          [entry],
        );
        final was = reversal ? -refund : refund;
        lines.addAll([('1100', -out), ('5600', out - was)]);
      }
      for (final (code, amount) in lines) {
        if (amount == 0) continue;
        final v = reversal ? -amount : amount;
        await db.ins(
          'INSERT INTO journal_lines(entry_id,account_id,debit_base,credit_base,currency_code,debit_orig,credit_orig,rate) VALUES(?,?,?,?,?,?,?,?)',
          [
            entry,
            await acc.accountId(code),
            v > 0 ? v : 0,
            v < 0 ? -v : 0,
            base,
            v > 0 ? v : 0,
            v < 0 ? -v : 0,
            Fx.rScale,
          ],
        );
      }
    }
  }
}
