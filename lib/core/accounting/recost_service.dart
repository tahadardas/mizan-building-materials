import '../database/app_database.dart';
import '../fixed.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';
import 'profit_service.dart';

typedef RepostStep = ({
  String source,
  int id,
  String date,
  int order,
  String label,
  List<DRow> moves,
});

class Reposting {
  Reposting(this.steps, this.products, this.quantities, this.edited);
  final List<RepostStep> steps;
  final Set<int> products;
  final Map<int, int> quantities;
  final int? edited;
}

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

  /// True when a negative sale is among what rests on purchase [id].
  Future<bool> restsOnNegative(
    int id,
    Set<int> newProducts, [
    String? newDate,
  ]) async {
    final (_, cuts) = await _cuts(id, newProducts, newDate);
    final products = {...cuts.keys, ...newProducts}.toList();
    if (products.isEmpty) return false;
    final marks = List.filled(products.length, '?').join(',');
    return await db.scalarInt(
          'SELECT (SELECT COUNT(*) FROM negative_stock_layers WHERE product_id IN ($marks) AND remaining_negative_qty>0)'
          "+(SELECT COUNT(*) FROM negative_stock_settlements WHERE in_source_type='invoice' AND in_source_id=?)"
          "+(SELECT COUNT(*) FROM cost_adjustments WHERE source_type='invoice' AND source_id=?)"
          "+(SELECT COUNT(*) FROM inventory_movements WHERE product_id IN ($marks) AND date>=? AND cost_basis IN ('provisional_negative','manual_estimate','layer_cancel'))",
          [...products, id, id, ...products, newDate ?? '9999'],
        ) >
        0;
  }

  /// What has to be posted again when purchase [id] changes: every live
  /// document of its materials from the earlier of its two dates on, and of
  /// the materials those documents touch, in the order they happened.
  /// Without [id] it is every document of [newProducts] from the start.
  Future<Reposting> reposting(
    int? id,
    Set<int> newProducts, [
    String date = '',
    bool returnsToo = false,
  ]) async {
    var from = '';
    if (id != null) {
      final old = (await db.q1('SELECT date FROM invoices WHERE id=?', [id]))!;
      final was = old['date'] as String;
      from = date.compareTo(was) < 0 ? date : was;
    }
    // live movements: not a reversal and not undone by one
    const live =
        "type<>'reversal' AND NOT EXISTS(SELECT 1 FROM inventory_movements r WHERE r.reverses_id=m.id)";
    final products = {
      ...newProducts,
      for (final r in await db.q(
        "SELECT product_id p FROM inventory_movements WHERE source_type='invoice' AND source_id=?",
        [id],
      ))
        r['p'] as int,
    };
    final docs = <(String, int), DRow>{};
    while (true) {
      final marks = List.filled(products.length, '?').join(',');
      final rows = await db.q(
        'SELECT source_type s, source_id i, product_id p, MIN(date) d, MIN(id) first, MAX(doc_no) n '
        'FROM inventory_movements m WHERE product_id IN ($marks) AND $live '
        "AND source_type<>'neg_settle' "
        'AND (date>=? OR (source_type=\'invoice\' AND source_id=?)) '
        'GROUP BY source_type,source_id,product_id',
        [...products, from, id],
      );
      for (final r in rows) {
        docs[(r['s'] as String, r['i'] as int)] = r;
      }
      final more = <int>{};
      for (final k in docs.keys) {
        for (final r in await db.q(
          'SELECT DISTINCT product_id p FROM inventory_movements WHERE source_type=? AND source_id=?',
          [k.$1, k.$2],
        )) {
          more.add(r['p'] as int);
        }
      }
      if (products.containsAll(more)) break;
      products.addAll(more);
    }

    Never refuse(String why) => throw AppException('لا يمكن تعديل المستند: $why');
    if (await db.scalarInt(
          'SELECT COUNT(*) FROM invoices WHERE original_invoice_id=?',
          [id],
        ) >
        0) {
      refuse('للفاتورة مرتجعات مسجلة عليها.');
    }
    final steps = <RepostStep>[];
    for (final e in docs.entries) {
      final (source, sid) = e.key;
      // a return was priced with the cost the sale or purchase had then
      if (id != null &&
          !returnsToo &&
          source == 'invoice' &&
          await db.scalarInt(
                "SELECT COUNT(*) FROM invoices WHERE id=? AND doc_type LIKE '%return'",
                [sid],
              ) >
              0) {
        refuse(
          'توجد بعده مرتجعات (${e.value['n']}). احذف المرتجع ثم عدّل الفاتورة وأعد إدخاله.',
        );
      }
      if (!const [
        'invoice',
        'stock_count',
        'opening',
        'custody',
      ].contains(source)) {
        refuse('توجد بعده حركة من نوع لا يُعاد حساب تكلفته (${e.value['n'] ?? source}).');
      }
      if (source == 'invoice') {
        final linked = await db.scalarInt(
          'SELECT (SELECT COUNT(*) FROM receipt_billings WHERE invoice_id=?)'
          '+(SELECT COUNT(*) FROM cost_reprices c JOIN inventory_movements m ON m.id=c.movement_id WHERE m.source_type=\'invoice\' AND m.source_id=?)',
          [sid, sid],
        );
        if (linked > 0) {
          refuse('توجد بعده فاتورة مرتبطة بنقلات مفوترة (${e.value['n']}).');
        }
      }
      steps.add((
        source: source,
        id: sid,
        date: sid == id && source == 'invoice' ? date : e.value['d'] as String,
        order: e.value['first'] as int,
        label: '${e.value['n'] ?? e.value['d']}',
        moves: source == 'invoice'
            ? const <DRow>[]
            : await db.q(
                'SELECT * FROM inventory_movements m WHERE source_type=? AND source_id=? AND $live ORDER BY id',
                [source, sid],
              ),
      ));
    }
    steps.sort((a, b) {
      final c = a.date.compareTo(b.date);
      return c != 0 ? c : a.order.compareTo(b.order);
    });
    for (final s in steps) {
      await acc.checkPeriodOpen(s.date);
    }
    return Reposting(
      steps,
      products,
      id == null ? const {} : await _quantities(id),
      id,
    );
  }

  /// Removes what the documents of [plan] wrote: stock movements, shortages
  /// and their settlements, and ledger entries.
  Future<void> takeOut(Reposting plan) async {
    Future<void> dropEntries(String source, int sid) async {
      // what stood before the documents are posted again stays on record
      final was = await acc.entriesOf(source, sid);
      if (was.isNotEmpty) {
        await acc.audit('recost', source, sid, oldData: {'entries': was});
      }
      await db.upd(
        'DELETE FROM journal_lines WHERE entry_id IN (SELECT id FROM journal_entries WHERE source_type=? AND source_id=?)',
        [source, sid],
      );
      await db.upd(
        'DELETE FROM journal_entries WHERE source_type=? AND source_id=?',
        [source, sid],
      );
    }

    Future<void> dropSettlement(DRow s) async {
      final sid = s['id'] as int;
      await dropEntries('neg_settle', sid);
      await db.upd(
        "DELETE FROM inventory_movements WHERE source_type='neg_settle' AND source_id=?",
        [sid],
      );
      await db.upd(
        "DELETE FROM cost_adjustments WHERE source_type='neg_settle' AND source_id=?",
        [sid],
      );
      await db.upd(
        "UPDATE negative_stock_layers SET remaining_negative_qty=remaining_negative_qty+?, remaining_provisional_cost=remaining_provisional_cost+?, status=CASE WHEN remaining_negative_qty+?=original_negative_qty THEN 'open' ELSE 'partial' END WHERE id=?",
        [s['qty'], s['provisional_cost'], s['qty'], s['layer_id']],
      );
      await db.upd('DELETE FROM negative_stock_settlements WHERE id=?', [sid]);
    }

    // newest first, so a settlement goes before the sale it covered
    for (final step in plan.steps.reversed) {
      for (final s in await db.q(
        'SELECT * FROM negative_stock_settlements WHERE in_source_type=? AND in_source_id=? ORDER BY id DESC',
        [step.source, step.id],
      )) {
        await dropSettlement(s);
      }
      if (step.source != 'invoice') continue;
      for (final r in await db.q(
        "SELECT * FROM layer_returns WHERE return_invoice_id=? AND status='active'",
        [step.id],
      )) {
        await db.upd(
          "UPDATE negative_stock_layers SET remaining_negative_qty=remaining_negative_qty+?, remaining_provisional_cost=remaining_provisional_cost+?, status=CASE WHEN remaining_negative_qty+?=original_negative_qty THEN 'open' ELSE 'partial' END WHERE id=?",
          [r['qty'], r['cost'], r['qty'], r['layer_id']],
        );
      }
      await db.upd('DELETE FROM layer_returns WHERE return_invoice_id=?', [
        step.id,
      ]);
      for (final l in await db.q(
        'SELECT id FROM negative_stock_layers WHERE source_invoice_id=?',
        [step.id],
      )) {
        for (final s in await db.q(
          'SELECT * FROM negative_stock_settlements WHERE layer_id=?',
          [l['id']],
        )) {
          await dropSettlement(s);
        }
        await db.upd('DELETE FROM layer_returns WHERE layer_id=?', [l['id']]);
        await db.upd('DELETE FROM negative_stock_layers WHERE id=?', [l['id']]);
      }
    }
    for (final step in plan.steps) {
      if (step.source == 'invoice') {
        await dropEntries('invoice', step.id);
        if (step.id != plan.edited) {
          await db.upd("UPDATE invoices SET status='draft' WHERE id=?", [
            step.id,
          ]);
        }
      }
      if (step.source == 'invoice') {
        await db.upd(
          "DELETE FROM inventory_movements WHERE source_type='invoice' AND source_id=?",
          [step.id],
        );
      } else {
        // an undone movement of the same source stays with its reversal
        for (final m in step.moves) {
          await db.upd('DELETE FROM inventory_movements WHERE id=?', [m['id']]);
        }
      }
    }
    for (final p in plan.products) {
      await db.upd(
        'INSERT INTO stock_balances(product_id,qty,value_base) '
        'SELECT ?,COALESCE(SUM(qty_base),0),COALESCE(SUM(value_base),0) FROM inventory_movements WHERE product_id=? '
        'ON CONFLICT(product_id) DO UPDATE SET qty=excluded.qty,value_base=excluded.value_base',
        [p, p],
      );
    }
  }

  /// An opening balance or a custody purchase goes back with what it was
  /// worth; its ledger entry was never touched.
  Future<void> putBackReceipt(DRow m) async {
    await inv.move(
      productId: m['product_id'] as int,
      date: m['date'] as String,
      type: m['type'] as String,
      qtyBase: m['qty_base'] as int,
      valueBase: m['value_base'] as int,
      sourceType: m['source_type'] as String,
      sourceId: m['source_id'] as int,
      docNo: m['doc_no'] as String?,
      notes: m['notes'] as String?,
    );
  }

  /// A stock count goes back with the difference it measured, at today's
  /// average.
  Future<void> putBack(RepostStep step) async {
    for (final m in step.moves) {
      final q = m['qty_base'] as int, pid = m['product_id'] as int;
      if (q == 0) continue;
      final value = await inv.move(
        productId: pid,
        date: m['date'] as String,
        type: m['type'] as String,
        qtyBase: q,
        valueBase: q > 0
            ? Fx.mulDiv(await inv.avgCost(pid), q, Fx.qScale)
            : null,
        sourceType: step.source,
        sourceId: step.id,
        docNo: m['doc_no'] as String?,
        notes: m['notes'] as String?,
      );
      await db.upd(
        'UPDATE stock_count_items SET diff_value=? WHERE count_id=? AND product_id=?',
        [q > 0 ? value : -value, step.id, pid],
      );
    }
    await _rebook(step.source, step.id);
  }

  /// Run after everything is back: a counted material keeps its quantity.
  /// The books must come out whole, or nothing of the rebuild is kept: each
  /// shortage matches its open layers and the cost of every sale line adds up
  /// to the cost account.
  Future<void> checkSound(Set<int> products) async {
    final marks = List.filled(products.length, '?').join(',');
    final odd = await db.scalarInt(
      'SELECT COUNT(*) FROM stock_balances b WHERE b.product_id IN ($marks) AND '
      "MAX(0,-b.qty)<>(SELECT COALESCE(SUM(remaining_negative_qty),0) FROM negative_stock_layers l WHERE l.product_id=b.product_id AND l.status IN ('open','partial'))",
      [...products],
    );
    final book = await db.scalarInt(
      "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='5100'",
    );
    final report = (await ProfitService(db).byProduct(
      from: '2000-01-01',
      to: '2099-12-31',
    )).fold<int>(0, (a, r) => a + (r['cost'] as int));
    if (odd > 0 || book != report) {
      throw AppException(
        'لا يمكن تعديل المستند: إعادة احتساب ما بعده لا تعطي دفاتر متطابقة، فلم يتغيّر شيء. استخدم مرتجع شراء.',
      );
    }
  }

  /// [now] is the purchase's id after the edit (another one in a new year).
  Future<void> checkCounts(Reposting plan, int now) async =>
      _refuseCountedQuantityChange(
        now,
        plan.quantities,
        await _quantities(now),
      );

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
    final was = await acc.entriesOf(source, sid);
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
    // the old and the new cost of the document, both on record
    await acc.audit(
      'recost',
      source,
      sid,
      oldData: {'entries': was},
      newData: {'entries': await acc.entriesOf(source, sid)},
    );
  }
}
