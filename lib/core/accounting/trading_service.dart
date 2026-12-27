import 'credit.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'policies.dart';
import 'equipment_service.dart';
import 'inventory_service.dart';
import 'goods_receipt_service.dart';
import 'invoice_calc.dart';
import 'negative_stock_service.dart';
import 'recost_service.dart';

class ItemInput {
  ItemInput({
    required this.productId,
    required this.unitId,
    required this.qty,
    required this.unitPrice,
    this.originalItemId,
    this.estUnitCost,
    this.priceSource,
  });

  /// Where the price came from: 'wholesale', 'retail' or 'manual'; null when
  /// it is not known.
  final String? priceSource;
  final int? estUnitCost; // authorized estimate when no prior cost exists
  final int productId, unitId;
  final int qty; // scaled 1e4, in the transaction unit
  final int unitPrice; // scaled 1e4
  final int? originalItemId;
}

/// Whether [price], after its share of the invoice's discount, is under
/// [cost], both per unit in the invoice's currency.
bool netPriceBelow(int price, int subtotal, int discount, int cost) =>
    (subtotal > 0 && discount > 0
        ? Fx.mulDiv(price, subtotal - discount, subtotal)
        : price) <
    cost;

/// The party's balance on the invoice's own day, in its currency, without the
/// invoice itself: what was recorded up to then, as the books stand now.
const _balanceBefore =
    '(SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) '
    'FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id '
    "WHERE l.contact_id=invoices.contact_id AND l.currency_code=invoices.currency_code AND a.code=CASE WHEN invoices.doc_type LIKE 'sale%' THEN '1200' ELSE '2100' END "
    "AND e.date<=invoices.date AND NOT (e.source_type='invoice' AND e.source_id=invoices.id))";

/// A rewritten invoice keeps the balance it was issued with only while its
/// party, currency, kind and day all stand: change one and the new version
/// takes the balance of what it now says.
Future<void> keepIssuedBalance(AppDatabase db, DRow old, int id) => db.upd(
  'UPDATE invoices SET balance_before=CASE '
  'WHEN contact_id IS NULL THEN NULL '
  'WHEN contact_id IS ? AND currency_code=? AND date=? AND doc_type=? THEN ? '
  'ELSE $_balanceBefore END WHERE id=?',
  [
    old['contact_id'],
    old['currency_code'],
    old['date'],
    old['doc_type'],
    old['balance_before'],
    id,
  ],
);

/// Quantity (base units) of a quarry trip billed by a purchase invoice;
/// [billingQty] null means "everything still unbilled that the invoice covers".
class TripAllocation {
  const TripAllocation(this.tripId, [this.billingQty]);
  final int tripId;
  final int? billingQty;
}

class InvoiceInput {
  InvoiceInput({
    required this.docType,
    required this.date,
    required this.currency,
    this.rate = 10000000000,
    this.contactId,
    this.supplierRef,
    this.discount = 0,
    this.transportMode = 'none',
    this.transportAmount = 0,
    this.paid = 0,
    this.cashboxId,
    this.notes,
    required this.items,
    this.freightMode = 'none',
    this.freightAmount = 0,
    this.freightCarrierId,
    this.freightPaid = 0,
    this.freightEquipmentId,
    this.driverId,
    this.driverTrips = 0,
    this.driverRate = 0,
    this.driverArea,
    this.driverCurrency,
    this.allocMethod = 'value',
    this.originalInvoiceId,
    this.requestKey,
    this.tripIds = const [],
    this.trips = const [],
  });
  final List<int> tripIds;
  final List<TripAllocation> trips;

  /// Explicit allocations, then trips selected without a quantity.
  List<TripAllocation> get allocations => [
    ...trips,
    for (final t in tripIds.toSet())
      if (!trips.any((a) => a.tripId == t)) TripAllocation(t),
  ];
  final String docType, date, currency;
  final int rate;
  final int? contactId,
      cashboxId,
      freightCarrierId,
      freightEquipmentId,
      originalInvoiceId,
      driverId;

  /// Driver of the center's truck: trips brought and pay per trip.
  final int driverTrips, driverRate;

  /// Where the load went, and the currency of the pay (the invoice's if null).
  final String? driverArea, driverCurrency;
  final String? supplierRef, notes, requestKey;
  final int discount, transportAmount, paid, freightAmount, freightPaid;
  final String transportMode, freightMode, allocMethod;
  final List<ItemInput> items;

  /// Stable fingerprint of the business content (used to detect a reused
  /// requestKey with different data).
  String get fingerprint => sha256
      .convert(
        utf8.encode(
          // canonical, unambiguous: a JSON array of typed values (no joining
          // of strings that could collide) covering EVERY business field
          jsonEncode([
            docType,
            date,
            currency,
            rate,
            contactId,
            supplierRef ?? '',
            discount,
            transportMode,
            transportAmount,
            paid,
            cashboxId,
            freightMode,
            freightAmount,
            freightCarrierId,
            freightPaid,
            freightEquipmentId,
            allocMethod,
            notes ?? '',
            originalInvoiceId,
            if (driverId != null)
              [driverId, driverTrips, driverRate, driverArea, driverCurrency],
            [
              for (final a in allocations..sort((x, y) => x.tripId - y.tripId))
                [a.tripId, a.billingQty],
            ],
            [
              for (final i in items)
                [
                  i.productId,
                  i.unitId,
                  i.qty,
                  i.unitPrice,
                  i.originalItemId,
                  i.estUnitCost,
                ],
            ],
          ]),
        ),
      )
      .toString();
}

class TradingService {
  TradingService(
    this.db,
    this.acc,
    this.inv,
    this.neg,
    this.goods,
    this.session,
  );
  late final recost = RecostService(db, acc, inv);
  final GoodsReceiptService goods;
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;
  final NegativeStockService neg;
  final Session? Function() session;

  String _mod(String t) => t.startsWith('sale') ? 'sales' : 'purchases';
  void _req(String perm) => session().need(perm);

  Future<int> _decimals(String cur) async {
    final r = await db.q1('SELECT decimals FROM currencies WHERE code=?', [
      cur,
    ]);
    if (r == null) throw AppException('عملة غير معرّفة: $cur');
    return r['decimals'] as int;
  }

  /// Validates and stores a document as a draft. Returns invoice id.
  Future<int> saveDraft(InvoiceInput i) async {
    _req('${_mod(i.docType)}:add');
    return db.transaction(() => _insert(i));
  }

  /// Saves and posts in one atomic transaction. The requestKey check happens
  /// inside the transaction: a repeated click returns the original document,
  /// the same key with different data is refused.
  Future<int> saveAndPost(InvoiceInput i) async {
    _req('${_mod(i.docType)}:add');
    return db.transaction(() async {
      if (i.requestKey != null) {
        final ex = await db.q1(
          'SELECT id,request_hash FROM invoices WHERE request_key=?',
          [i.requestKey],
        );
        if (ex != null) {
          if (ex['request_hash'] != null &&
              ex['request_hash'] != i.fingerprint) {
            throw AppException('مفتاح الطلب مستخدم سابقاً ببيانات مختلفة');
          }
          return ex['id'] as int;
        }
      }
      final id = await _insert(i);
      await _post(id);
      return id;
    });
  }

  /// Replaces the content of an existing draft (same number), then optionally posts it.
  Future<int> updateDraft(int id, InvoiceInput i, {bool post = false}) async {
    final r = await db.q1('SELECT doc_type,status FROM invoices WHERE id=?', [
      id,
    ]);
    if (r == null) throw AppException('الفاتورة غير موجودة');
    _req('${_mod(r['doc_type'] as String)}:edit');
    if (r['status'] != 'draft') throw AppException('يمكن تعديل المسودات فقط');
    if (r['doc_type'] != i.docType)
      throw AppException('لا يمكن تغيير نوع المستند');
    return db.transaction(() async {
      final old = await db.q1(
        'SELECT number,fiscal_year,date,doc_type,created_by,created_at,posted_at,balance_before,contact_id,currency_code FROM invoices WHERE id=?',
        [id],
      );
      await _releaseTrips(id);
      await db.upd('DELETE FROM trip_allocations WHERE invoice_id=?', [id]);
      await db.upd('DELETE FROM invoice_items WHERE invoice_id=?', [id]);
      await db.upd('DELETE FROM invoices WHERE id=?', [id]);
      final keep = acc.fiscalYear(i.date) == old!['fiscal_year']
          ? (id: id, no: old['number'] as int, year: old['fiscal_year'] as int)
          : null;
      final nid = await _insert(i, keep: keep);
      // rewriting a document does not change who first made it, or when
      await db.upd('UPDATE invoices SET created_by=?,created_at=? WHERE id=?', [
        old['created_by'],
        old['created_at'],
        nid,
      ]);
      await acc.audit('update', 'invoice', nid, newData: {'draft': true});
      if (post) await _post(nid);
      if (old['posted_at'] != null) await keepIssuedBalance(db, old, nid);
      return nid;
    });
  }

  /// Corrects a posted document: cancels it (journal + stock mirror) and posts
  /// the corrected version linked to it, all in one transaction.
  Future<int> correctPosted(int id, InvoiceInput i, String reason) async {
    final h = await db.q1('SELECT * FROM invoices WHERE id=?', [id]);
    if (h == null) throw AppException('الفاتورة غير موجودة');
    _req('${_mod(h['doc_type'] as String)}:edit');
    if (h['status'] != 'posted')
      throw AppException('يمكن تصحيح المستندات المرحّلة فقط');
    if (h['doc_type'] != i.docType)
      throw AppException('لا يمكن تغيير نوع المستند');
    if (reason.trim().isEmpty) throw AppException('اكتب سبب التصحيح');
    final products = {
      for (final l in i.items) l.productId,
      ...await _productsOf(id),
    };
    Future<int> correct() => _keepingHistory(products, () async {
      final vch = await db.scalarInt(
        "SELECT COUNT(*) FROM vouchers WHERE invoice_id=? AND status='posted'",
        [id],
      );
      if (vch > 0) {
        throw AppException(
          'توجد سندات مرتبطة بهذه الفاتورة؛ ألغها أولاً أو أنشئ مستند تصحيح',
        );
      }
      final newProducts = {for (final l in i.items) l.productId};
      final boxes = await acc.cashLows([
        ?(h['cashbox_id'] as int?),
        ?i.cashboxId,
      ]);
      final sale = h['doc_type'] == 'sale';
      if ((sale || h['doc_type'] == 'purchase') &&
          await recost.needed(id, newProducts, sale ? null : i.date)) {
        if (!sale) return _editRecosting(h, i, newProducts, reason);
        // exact costing when the ledger allows it; a sale is never refused
        // for that alone, it then takes today's average cost
        try {
          return await db.transaction(
            () => _editRecosting(h, i, newProducts, reason),
          );
        } on AppException {
          // fall through to the edit on its own date
        }
      }
      inv.backdating = sale;
      _factors = await _factorsOf(id);
      if (sale) inv.asOf = await inv.costsBefore(id, i.date);
      var nid = id;
      Future<void> rewrite() => _onOldDate(id, sale, () async {
        nid = await acc.editInPlace(
          table: 'invoices',
          source: 'invoice',
          docType: h['doc_type'] as String,
          id: id,
          reason: reason,
          cancelOld: () async {
            try {
              await cancel(
                id,
                'تعديل: $reason',
                reverseDate: h['date'] as String,
                forCorrection: true,
              );
            } on AppException catch (e) {
              // the refusal comes from the cancel rules: say what was asked
              final why = e.message.replaceFirst(
                'لا يمكن إلغاء',
                'لا يمكن تعديل',
              );
              throw AppException(
                h['doc_type'] == 'purchase'
                    ? '$why\nلإضافة مادة جديدة فقط سجّلها في فاتورة شراء ثانية.'
                    : why,
              );
            }
          },
          create: () async {
            final nid = await _insert(i);
            await _post(nid);
            await keepIssuedBalance(db, h, nid);
            return nid;
          },
        );
        return nid;
      });
      await acc.rewriting(rewrite);
      // money already spent from a box must still be covered at the end
      await acc.assertCash([?(h['cashbox_id'] as int?), ?i.cashboxId], boxes);
      return nid;
    });
    return db.transaction(() async {
      final truck = await _loggedTruck(id);
      final nid = await correct();
      if (truck != null) {
        await _dropTrips(id);
        await _writeTrips(nid, truck);
      }
      return nid;
    });
  }

  /// The unit factors of the document being rewritten.
  Map<(int, int), int> _factors = const {};

  Future<Map<(int, int), int>> _factorsOf(int invoiceId) async => {
    for (final r in await db.q(
      'SELECT product_id p, unit_id u, factor f FROM invoice_items WHERE invoice_id=?',
      [invoiceId],
    ))
      (r['p'] as int, r['u'] as int): r['f'] as int,
  };

  Future<List<int>> _productsOf(int invoiceId) async => [
    for (final r in await db.q(
      'SELECT DISTINCT product_id p FROM invoice_items WHERE invoice_id=?',
      [invoiceId],
    ))
      r['p'] as int,
  ];

  /// Runs [act] in one transaction and refuses it when, without permission to
  /// sell below zero, it leaves a material short on some past day.
  Future<T> _keepingHistory<T>(
    Iterable<int> products,
    Future<T> Function() act,
  ) => db.transaction(() async {
    final strict = await acc.setting('allow_negative_stock', '0') != '1';
    final before = strict ? await inv.lows(products) : const <int, int>{};
    final T result;
    try {
      result = await act();
    } finally {
      inv.asOf = const {};
      _factors = const {};
    }
    if (strict) {
      for (final e in (await inv.lows(products)).entries) {
        if (e.value < 0 && e.value < before[e.key]!) {
          final p = await db.q1('SELECT name FROM products WHERE id=?', [
            e.key,
          ]);
          throw AppException(
            'العملية تجعل مخزون ${p?['name']} سالباً في تاريخ سابق (${Fx.qty(e.value)}): لم تكن الكمية قد وصلت يومها.',
          );
        }
      }
    }
    return result;
  });

  Future<void> postDraft(int id) async {
    final r = await db.q1('SELECT doc_type FROM invoices WHERE id=?', [id]);
    if (r == null) throw AppException('الفاتورة غير موجودة');
    _req('${_mod(r['doc_type'] as String)}:add');
    await db.transaction(() => _post(id));
  }

  /// Runs [act], which undoes or replaces document [id] on its own date. For
  /// a sale the later movements stay put and settlements are redone; the
  /// stock must come out as sound as it went in. [act] returns the document
  /// that now stands.
  Future<void> _onOldDate(int id, bool sale, Future<int> Function() act) async {
    var nid = id;
    final sound = await neg.consistentProducts(id);
    final oddBefore = await db.scalarInt(
      'SELECT COUNT(*) FROM stock_balances WHERE (qty>0 AND value_base<0) OR (qty=0 AND value_base<>0)',
    );
    try {
      sale
          ? await neg.unsettledWhile(id, () async => nid = await act())
          : nid = await act();
    } finally {
      inv.backdating = false;
    }
    final odd = await db.scalarInt(
      'SELECT COUNT(*) FROM stock_balances WHERE (qty>0 AND value_base<0) OR (qty=0 AND value_base<>0)',
    );
    if (odd > oddBefore) {
      throw AppException(
        'لا يمكن تعديل المستند: يترك المادة بقيمة مخزنية لا توافق كميتها. سجّل الفرق بفاتورة جديدة.',
      );
    }
    // an edit on an old date must not leave a sale below zero standing
    // beside stock that should have covered it
    final now = {
      ...await neg.consistentProducts(id),
      ...await neg.consistentProducts(nid),
    };
    for (final p in sound.entries) {
      if (!now.containsKey(p.key)) {
        throw AppException(
          'لا يمكن تعديل المستند: المادة ${p.value} بيع منها بالسالب بعده، وتعديله يربك ترتيب تغطية السالب. سجّل الفرق بفاتورة جديدة.',
        );
      }
    }
  }

  /// Removes an invoice as if it was never recorded; it goes to the bin.
  Future<void> delete(int id) async {
    final h = await db.q1('SELECT * FROM invoices WHERE id=?', [id]);
    if (h == null) throw AppException('الفاتورة غير موجودة');
    _req('${_mod(h['doc_type'] as String)}:cancel');
    final sale = h['doc_type'] == 'sale';
    await _keepingHistory(await _productsOf(id), () async {
      final vch = await db.scalarInt(
        "SELECT COUNT(*) FROM vouchers WHERE invoice_id=? AND status='posted'",
        [id],
      );
      if (vch > 0) {
        throw AppException('توجد سندات مرتبطة بهذه الفاتورة؛ احذفها أولاً');
      }
      final boxes = await acc.cashLows([?(h['cashbox_id'] as int?)]);
      final items = await db.q(
        'SELECT * FROM invoice_items WHERE invoice_id=?',
        [id],
      );
      Future<void> discard(Future<void> Function() undo) => acc.discard(
        table: 'invoices',
        source: 'invoice',
        id: id,
        cancelOld: undo,
        extra: {'items': items},
      );
      if (h['doc_type'] == 'purchase' &&
          h['status'] == 'posted' &&
          await recost.needed(id, const {})) {
        try {
          // later sales are costed again without it
          await db.transaction(
            () => recost.around(
              id,
              const {},
              () => discard(() async {
                await db.upd(
                  "UPDATE invoices SET status='cancelled' WHERE id=?",
                  [id],
                );
              }),
            ),
          );
          await acc.assertCash([?(h['cashbox_id'] as int?)], boxes);
          await _dropTrips(id);
          return;
        } on AppException {
          // the ordinary rules below say why it cannot go
        }
      }
      Future<void> ordinary() => _onOldDate(id, sale, () async {
        await discard(() async {
          try {
            await cancel(
              id,
              'حذف',
              reverseDate: h['date'] as String,
              forCorrection: true,
            );
          } on AppException catch (e) {
            throw AppException(
              e.message
                  .replaceFirst('لا يمكن إلغاء', 'لا يمكن حذف')
                  .replaceFirst('ألغِ', 'احذف'),
            );
          }
        });
        return id;
      });
      // a return that stock moved after: what followed is posted again without
      // it, so later sales are costed as if it had never been typed
      AppException? refused;
      var done = false;
      if ((h['doc_type'] as String).endsWith('_return') &&
          h['status'] == 'posted') {
        try {
          await db.transaction(() => _deleteReposting(h, discard));
          done = true;
        } on AppException catch (e) {
          // the ordinary rules may still allow it
          refused = e;
        }
      }
      if (!done) {
        try {
          await db.transaction(ordinary);
        } on AppException {
          if (refused != null) throw refused;
          rethrow;
        }
      }
      await acc.assertCash([?(h['cashbox_id'] as int?)], boxes);
      await _dropTrips(id);
    });
  }

  Future<void> _deleteReposting(
    DRow old,
    Future<void> Function(Future<void> Function() undo) discard,
  ) async {
    final id = old['id'] as int;
    await acc.checkPeriodOpen(old['date'] as String);
    final plan = await recost.reposting(
      id,
      const {},
      old['date'] as String,
      true,
    );
    final marks = List.filled(plan.products.length, '?').join(',');
    Future<int> short() => db.scalarInt(
      'SELECT COUNT(*) FROM stock_balances WHERE qty<0 AND product_id IN ($marks)',
      [...plan.products],
    );
    final was = await short();
    await _runPlan(
      plan,
      removed: () async {
        // a material counted since keeps the quantities it was counted with
        await recost.checkCounts(plan, id);
        await discard(() async {
          await db.upd("UPDATE invoices SET status='cancelled' WHERE id=?", [
            id,
          ]);
        });
      },
    );
    await recost.checkSound(plan.products);
    if (await short() > was &&
        await acc.setting('allow_negative_stock', '0') != '1') {
      throw AppException(
        'لا يمكن حذف المرتجع: بضاعته بيعت بعده، وحذفه يجعل الرصيد بالسالب وهو ممنوع من «السياسات».',
      );
    }
  }

  /// A purchase that later sales were costed on: they are costed again.
  Future<int> _editRecosting(
    DRow old,
    InvoiceInput i,
    Set<int> newProducts,
    String reason,
  ) async {
    final id = old['id'] as int;
    var result = id;
    _req('${_mod(old['doc_type'] as String)}:cancel');
    await acc.checkPeriodOpen(old['date'] as String);
    final lines = await db.q('SELECT * FROM invoice_items WHERE invoice_id=?', [
      id,
    ]);
    // the entry as it stood, kept for the audit log
    final was = await acc.entriesOf('invoice', id);
    Future<void> moveCosts() => recost.around(id, newProducts, () async {
      await acc.supersede('invoice', id);
      await db.upd("UPDATE invoices SET status='draft' WHERE id=?", [id]);
      // a move to another fiscal year gives the document a new number and id
      result = await updateDraft(id, i, post: true);
    }, i.date);

    // stock sold below zero around this purchase: the documents from here on
    // are posted again instead of having their costs moved over
    final boxes = await acc.cashLows([
      ?(old['cashbox_id'] as int?),
      ?i.cashboxId,
    ]);
    final negative =
        old['doc_type'] == 'purchase' &&
        await acc.setting('allow_negative_stock', '0') == '1';
    await acc.rewriting(() async {
      if (old['doc_type'] == 'purchase' &&
          await recost.restsOnNegative(id, newProducts, i.date)) {
        result = await _editReposting(old, i, newProducts);
      } else {
        try {
          await db.transaction(moveCosts);
        } on AppException catch (e) {
          // a smaller quantity may now leave a later sale below zero
          if (!negative || !e.message.contains('لا تكفي')) rethrow;
          result = await _editReposting(old, i, newProducts);
        }
      }
    });
    // money already spent from a box must still be covered at the end
    await acc.assertCash([?(old['cashbox_id'] as int?), ?i.cashboxId], boxes);

    await acc.audit(
      'update',
      'invoice',
      result,
      oldData: {...old, 'items': lines, 'entries': was},
      newData: {'reason': reason.trim()},
    );
    return result;
  }

  bool _reposting = false;

  /// Takes every document of the purchase's materials from its date on out of
  /// the books and posts them again in date order with the new purchase among
  /// them, so negative layers, their settlements, averages and costs of sales
  /// come out as if it had been typed right. Quantities, prices, numbers and
  /// money of the other documents stay as they are.
  Future<int> _editReposting(
    DRow old,
    InvoiceInput i,
    Set<int> newProducts,
  ) async {
    final id = old['id'] as int;
    final plan = await recost.reposting(id, newProducts, i.date);
    final result = await _runPlan(plan, edit: i);
    await recost.checkCounts(plan, result);
    await recost.checkSound(plan.products);
    return result;
  }

  /// Posts the documents of [plan] again in order; [edit] is the new content
  /// of the purchase being edited. Returns that purchase's id.
  /// With [removed] the edited document is taken away instead of replaced.
  Future<int> _runPlan(
    Reposting plan, {
    InvoiceInput? edit,
    Future<void> Function()? removed,
  }) async {
    var result = plan.edited ?? 0;
    // the edited document's own entry is kept, not taken out with the rest
    if (edit != null && plan.edited != null) {
      await acc.supersede('invoice', plan.edited!);
    }
    await recost.takeOut(plan);
    await removed?.call();
    _reposting = true;
    inv.backdating = true;
    try {
      for (final step in plan.steps) {
        if (step.source == 'invoice' && step.id == plan.edited) {
          if (edit == null) continue;
          await db.upd("UPDATE invoices SET status='draft' WHERE id=?", [
            step.id,
          ]);
          result = await updateDraft(step.id, edit, post: true);
        } else if (step.source == 'invoice') {
          final was = (await db.q1(
            'SELECT posted_at FROM invoices WHERE id=?',
            [step.id],
          ))!;
          try {
            await _post(step.id);
          } on AppException catch (e) {
            throw AppException(
              'تعذّر إعادة ترحيل مستند (${step.label}).\n${e.message}',
            );
          }
          await db.upd('UPDATE invoices SET posted_at=? WHERE id=?', [
            was['posted_at'],
            step.id,
          ]);
        } else if (step.source == 'stock_count') {
          await recost.putBack(step);
        } else {
          for (final m in step.moves) {
            if (step.source == 'custody') {
              await goods.receive(
                productId: m['product_id'] as int,
                date: m['date'] as String,
                type: m['type'] as String,
                qtyBase: m['qty_base'] as int,
                valueBase: m['value_base'] as int,
                sourceType: step.source,
                sourceId: step.id,
                docNo: m['doc_no'] as String?,
                notes: m['notes'] as String?,
              );
            } else {
              await recost.putBackReceipt(m);
            }
          }
        }
      }
    } finally {
      _reposting = false;
      inv.backdating = false;
    }
    return result;
  }

  /// Costs every movement of [products] again from the first one. Quantities
  /// and everyone's balances must come out as they were; only costs may move.
  /// Call inside a transaction.
  Future<void> recostFromStart(Set<int> products) async {
    final plan = await recost.reposting(null, products);
    final marks = List.filled(plan.products.length, '?').join(',');
    Future<String> untouched() async {
      final qty = await db.q(
        'SELECT product_id p, SUM(qty_base) q FROM inventory_movements WHERE product_id IN ($marks) GROUP BY product_id ORDER BY product_id',
        [...plan.products],
      );
      // what people owe, what the boxes hold and what was sold
      final money = await db.q(
        'SELECT a.code, l.contact_id c, l.employee_id e, l.cashbox_id b, l.currency_code u, SUM(l.debit_orig-l.credit_orig) v '
        'FROM journal_lines l JOIN accounts a ON a.id=l.account_id '
        "WHERE (l.contact_id IS NOT NULL OR l.employee_id IS NOT NULL OR l.cashbox_id IS NOT NULL OR a.code IN ('4100','4200')) "
        'GROUP BY a.code,l.contact_id,l.employee_id,l.cashbox_id,l.currency_code HAVING v<>0 '
        'ORDER BY 1,2,3,4,5',
      );
      return '${[for (final r in qty) r.values.toList()]}${[for (final r in money) r.values.toList()]}';
    }

    final before = await untouched();
    await _runPlan(plan);
    await recost.checkSound(plan.products);
    if (await untouched() != before) {
      throw AppException(
        'إعادة الاحتساب كانت ستغيّر كميات أو أرصدة، فلم تُطبَّق.',
      );
    }
  }

  Future<int> _insert(
    InvoiceInput i, {
    ({int id, int no, int year})? keep,
  }) async {
    if (i.items.isEmpty) throw AppException('أضف مادة واحدة على الأقل');
    final dec = await _decimals(i.currency);
    if (i.rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    final base = await acc.baseCurrency();
    if (i.currency == base && i.rate != Fx.rScale) {
      throw AppException('سعر صرف العملة المحاسبية يساوي 1');
    }
    final cact = await db.q1('SELECT active FROM currencies WHERE code=?', [
      i.currency,
    ]);
    if (cact == null || cact['active'] != 1)
      throw AppException('العملة موقوفة');
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(i.date)) {
      throw AppException('تاريخ غير صالح');
    }
    final isSale = i.docType.startsWith('sale');
    final isReturn = i.docType.endsWith('_return');
    if (i.discount < 0 ||
        i.transportAmount < 0 ||
        i.paid < 0 ||
        i.freightAmount < 0 ||
        i.freightPaid < 0) {
      throw AppException('لا يُسمح بمبالغ سالبة');
    }
    if (i.contactId != null) {
      final c = await db.q1('SELECT active FROM contacts WHERE id=?', [
        i.contactId,
      ]);
      if (c == null) throw AppException('الطرف غير موجود');
      if (c['active'] != 1 && !isReturn) throw AppException('الطرف موقوف');
    }
    DRow? orig;
    if (isReturn) {
      if (i.originalInvoiceId == null) {
        throw AppException('المرتجع يجب أن يرتبط بالفاتورة الأصلية');
      }
      orig = await db.q1('SELECT * FROM invoices WHERE id=?', [
        i.originalInvoiceId,
      ]);
      final want = i.docType == 'sale_return' ? 'sale' : 'purchase';
      if (orig == null ||
          orig['doc_type'] != want ||
          orig['status'] != 'posted') {
        throw AppException('الفاتورة الأصلية غير صالحة للإرجاع');
      }
      if (orig['currency_code'] != i.currency || orig['rate'] != i.rate) {
        throw AppException(
          'عملة وسعر صرف المرتجع يجب أن تطابق الفاتورة الأصلية',
        );
      }
      if (i.contactId != null && i.contactId != orig['contact_id']) {
        throw AppException('طرف المرتجع يجب أن يطابق طرف الفاتورة الأصلية');
      }
    }
    var sub = 0;
    final lines =
        <
          ({
            ItemInput it,
            int unit,
            int factor,
            int qb,
            int lt,
            int price,
            int disc,
          })
        >[];
    final retSum = <int, int>{};
    final retDisc = <int, int>{}, retLt = <int, int>{};
    for (final it in i.items) {
      if (it.qty <= 0) throw AppException('الكمية يجب أن تكون أكبر من صفر');
      if (it.unitPrice < 0) throw AppException('السعر لا يمكن أن يكون سالباً');
      final p = await db.q1('SELECT active,name FROM products WHERE id=?', [
        it.productId,
      ]);
      if (p == null) throw AppException('مادة غير موجودة');
      if (isReturn) {
        // Returns use ONLY the historical data of the original item.
        if (it.originalItemId == null) {
          throw AppException('بند المرتجع غير مرتبط بالفاتورة الأصلية');
        }
        final oi = await db.q1(
          'SELECT * FROM invoice_items WHERE id=? AND invoice_id=?',
          [it.originalItemId, orig!['id']],
        );
        if (oi == null)
          throw AppException('بند المرتجع غير مرتبط بالفاتورة الأصلية');
        if (oi['product_id'] != it.productId) {
          throw AppException('المادة تختلف عن مادة البند الأصلي');
        }
        if (it.unitId != oi['unit_id']) {
          throw AppException('وحدة المرتجع يجب أن تطابق وحدة الفاتورة الأصلية');
        }
        final qb = Fx.toBaseQty(it.qty, oi['factor'] as int);
        final acc2 = (retSum[oi['id'] as int] ?? 0) + qb;
        retSum[oi['id'] as int] = acc2;
        final prior = await db.scalarInt(
          "SELECT COALESCE(SUM(ii.qty_base),0) FROM invoice_items ii JOIN invoices v ON v.id=ii.invoice_id WHERE ii.original_item_id=? AND v.status='posted'",
          [oi['id']],
        );
        if (acc2 + prior > (oi['qty_base'] as int)) {
          throw AppException(
            'كمية المرتجع للمادة ${p['name']} تتجاوز الكمية المتبقية القابلة للإرجاع',
          );
        }
        final price = oi['unit_price'] as int;
        final prs = await _priorReturns(oi['id'] as int);
        final sh = _returnShare(
          oi,
          qb,
          prs.qty + (acc2 - qb),
          prs.disc + (retDisc[oi['id'] as int] ?? 0),
          prs.lt + (retLt[oi['id'] as int] ?? 0),
          Fx.roundMoney(Fx.lineTotal(it.qty, price), dec),
        );
        retDisc[oi['id'] as int] = (retDisc[oi['id'] as int] ?? 0) + sh.disc;
        retLt[oi['id'] as int] = (retLt[oi['id'] as int] ?? 0) + sh.lt;
        final lt = sh.lt;
        final disc = sh.disc;
        sub += lt;
        lines.add((
          it: it,
          unit: oi['unit_id'] as int,
          factor: oi['factor'] as int,
          qb: qb,
          lt: lt,
          price: price,
          disc: disc,
        ));
      } else {
        if (p['active'] != 1) throw AppException('المادة ${p['name']} موقوفة');
        final u = await inv.unitInfo(it.productId, it.unitId);
        // a document being rewritten keeps the unit as it was written
        final kept = _factors[(it.productId, it.unitId)];
        if (!u.active && kept == null) {
          throw AppException('الوحدة موقوفة للمادة ${p['name']}');
        }
        if (i.docType == 'purchase' && !u.canBuy) {
          throw AppException('الوحدة غير متاحة للشراء للمادة ${p['name']}');
        }
        if (i.docType == 'sale' && !u.canSell) {
          throw AppException('الوحدة غير متاحة للبيع للمادة ${p['name']}');
        }
        if (!u.confirmed) {
          throw AppException(
            'معامل تحويل هذه الوحدة للمادة ${p['name']} غير معتمد بعد؛ اعتمده من بطاقة المادة',
          );
        }
        final lt = Fx.roundMoney(Fx.lineTotal(it.qty, it.unitPrice), dec);
        sub += lt;
        lines.add((
          it: it,
          unit: it.unitId,
          factor: kept ?? u.factor,
          qb: InventoryService.convert(it.qty, kept ?? u.factor),
          lt: lt,
          price: it.unitPrice,
          disc: 0,
        ));
      }
    }
    var discount = i.discount;
    if (isReturn) {
      discount = lines.fold<int>(0, (a, l) => a + l.disc);
    } else {
      if (discount > sub) throw AppException('الخصم أكبر من الإجمالي');
      final max = int.parse(await acc.policy(Policy.maxDiscount));
      if (i.docType == 'sale' && discount * 100 > sub * max) {
        throw AppException('الخصم أكبر من المسموح ($max%)');
      }
      final al = shareOut(discount, [for (final l in lines) l.lt]);
      for (var k = 0; k < lines.length; k++) {
        final l = lines[k];
        lines[k] = (
          it: l.it,
          unit: l.unit,
          factor: l.factor,
          qb: l.qb,
          lt: l.lt,
          price: l.price,
          disc: al[k],
        );
      }
    }
    final totals = InvoiceTotals.of(
      docType: i.docType,
      lineTotals: [sub],
      discount: discount,
      transportMode: i.transportMode,
      transport: i.transportAmount,
      paid: i.paid,
    );
    final total = totals.total, remaining = totals.remaining;
    if (i.paid > total) {
      throw AppException('المبلغ المدفوع أكبر من صافي الفاتورة');
    }
    if (i.docType == 'sale' &&
        remaining > 0 &&
        !await acc.allows(Policy.creditSales)) {
      throw AppException('البيع الآجل ممنوع من «السياسات»: أدخل المبلغ كاملاً');
    }
    if (remaining > 0 &&
        i.contactId == null &&
        (i.docType == 'sale' || i.docType == 'purchase')) {
      throw AppException(
        isSale
            ? 'حدد الزبون في المبيعات الآجلة أو الجزئية، أو اقبض المبلغ كاملاً للبيع النقدي'
            : 'حدد المورد في المشتريات الآجلة أو الجزئية',
      );
    }
    if ((i.paid > 0 || i.freightPaid > 0) && i.cashboxId == null) {
      throw AppException('حدد الصندوق');
    }
    if (i.cashboxId != null) {
      final cb = await db.q1(
        'SELECT currency_code,active FROM cashboxes WHERE id=?',
        [i.cashboxId],
      );
      if (cb == null) throw AppException('صندوق غير موجود');
      if (cb['active'] != 1) throw AppException('الصندوق موقوف');
      if (cb['currency_code'] != i.currency) {
        throw AppException('عملة الصندوق يجب أن تطابق عملة الفاتورة');
      }
    }
    if (i.freightMode == 'external' &&
        i.freightAmount > i.freightPaid &&
        i.freightCarrierId == null) {
      throw AppException('حدد الناقل لأجرة النقل الآجلة');
    }
    if (i.freightPaid > i.freightAmount) {
      throw AppException('المدفوع للناقل أكبر من أجرة النقل');
    }
    final driver = i.docType == 'purchase' && i.freightMode == 'own'
        ? i.driverId
        : null;
    if (driver != null) {
      if (i.driverTrips < 1) throw AppException('حدد عدد نقلات السائق');
      if (i.driverRate < 0) throw AppException('لا يُسمح بقيم سالبة');
      final e = await db.q1('SELECT id FROM employees WHERE id=?', [driver]);
      if (e == null) throw AppException('السائق غير موجود');
    }
    // the pay's own rate to the accounting currency, fixed with the invoice
    final payCur = driver == null ? null : i.driverCurrency ?? i.currency;
    int? payFx;
    if (payCur != null) {
      if (payCur == i.currency) {
        payFx = i.rate;
      } else if (payCur == await acc.baseCurrency()) {
        payFx = Fx.rScale;
      } else {
        payFx =
            (await db.q1(
                  'SELECT rate_to_base r FROM exchange_rates WHERE currency_code=? AND date<=? ORDER BY date DESC,id DESC LIMIT 1',
                  [payCur, i.date],
                ))?['r']
                as int?;
        if (payFx == null) {
          throw AppException(
            'لا يوجد سعر صرف لعملة $payCur بتاريخ الفاتورة. أدخله من الإعدادات أولاً',
          );
        }
      }
    }
    final area = driver == null ? null : i.driverArea?.trim();
    final year = keep?.year ?? acc.fiscalYear(i.date);
    final no = keep?.no ?? await acc.nextNumber(i.docType, year);
    final id = await db.ins(
      'INSERT INTO invoices(${keep != null ? 'id,' : ''}doc_type,number,fiscal_year,date,status,contact_id,currency_code,rate,supplier_ref,subtotal,discount,transport_mode,transport_amount,total,paid,remaining,cashbox_id,original_invoice_id,freight_mode,freight_amount,freight_carrier_id,freight_paid,freight_equipment_id,driver_id,driver_trips,driver_rate,driver_area,driver_currency,driver_fx,alloc_method,notes,request_key,request_hash,created_by,created_at) '
      "VALUES(${keep != null ? '?,' : ''}?,?,?,?,'draft',?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
      [
        if (keep != null) keep.id,
        i.docType,
        no,
        year,
        i.date,
        i.contactId ?? orig?['contact_id'],
        i.currency,
        i.rate,
        i.supplierRef,
        sub,
        discount,
        i.docType == 'sale' ? i.transportMode : 'none',
        i.docType == 'sale' ? i.transportAmount : 0,
        total,
        i.paid,
        remaining,
        i.cashboxId,
        i.originalInvoiceId,
        i.freightMode,
        await _standardFreight(i),
        i.freightCarrierId,
        i.freightPaid,
        i.freightEquipmentId,
        driver,
        driver == null ? 0 : i.driverTrips,
        driver == null ? 0 : i.driverRate,
        area == null || area.isEmpty ? null : area,
        payCur,
        payFx,
        i.allocMethod,
        i.notes,
        i.requestKey,
        i.fingerprint,
        acc.userId,
        DateTime.now().toIso8601String(),
      ],
    );
    for (final l in lines) {
      await db.ins(
        'INSERT INTO invoice_items(invoice_id,product_id,unit_id,qty,factor,qty_base,unit_price,line_total,original_item_id,alloc_discount,est_unit_cost,price_source) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
        [
          id,
          l.it.productId,
          l.unit,
          l.it.qty,
          l.factor,
          l.qb,
          l.price,
          l.lt,
          l.it.originalItemId,
          l.disc,
          l.it.estUnitCost,
          l.it.priceSource,
        ],
      );
    }
    if (i.docType == 'purchase' && i.allocations.isNotEmpty) {
      await _reserveTrips(id, i);
    }
    await acc.audit(
      'create',
      'invoice',
      id,
      newData: {'type': i.docType, 'no': '$year-$no', 'total': total},
    );
    return id;
  }

  /// Links ONLY the trips the user selected to this purchase invoice and stores
  /// how much of each one it bills. The own-transport charge is verified here
  /// from those quantities, never trusted from the screen.
  /// The trips invoice [id] let go of point at another invoice that still
  /// takes part of them, when there is one.
  Future<void> _releaseTrips(int id) => db.upd(
    'UPDATE equipment_trips SET purchase_invoice_id=(SELECT a.invoice_id FROM trip_allocations a JOIN invoices v ON v.id=a.invoice_id '
    "WHERE a.trip_id=equipment_trips.id AND v.status='posted' AND v.id<>? ORDER BY a.id DESC LIMIT 1) WHERE purchase_invoice_id=?",
    [id, id],
  );

  /// Writes the loads of a posted purchase or sale to the trips log of truck
  /// [equipmentId], one for each material. A record only: the invoice already
  /// moved the goods and the money. Asking twice writes nothing more.
  Future<void> recordTrip(int invoiceId, int equipmentId) async {
    _req('equipment.trips');
    await db.transaction(() async {
      final h = await db.q1('SELECT * FROM invoices WHERE id=?', [invoiceId]);
      final type = h?['doc_type'];
      if (h == null ||
          h['status'] != 'posted' ||
          (type != 'purchase' && type != 'sale')) {
        throw AppException(
          'تُرحَّل إلى النقلات فواتير الشراء والبيع المرحَّلة',
        );
      }
      final there = await db.q1(
        "SELECT 1 FROM equipment_trips WHERE request_key=? AND stock_state<>'cancelled'",
        ['invoice:$invoiceId'],
      );
      if (there != null) return;
      if ((await tripsOf(invoiceId)).isNotEmpty) {
        throw AppException('الفاتورة مرتبطة بنقلات مسجَّلة مسبقاً');
      }
      await _writeTrips(invoiceId, equipmentId);
      await acc.audit('create', 'equipment_trip', invoiceId);
    });
  }

  Future<void> _writeTrips(int invoiceId, int equipmentId) async {
    final h = (await db.q1(
      'SELECT v.*, c.name party, e.name dname FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id LEFT JOIN employees e ON e.id=v.driver_id WHERE v.id=?',
      [invoiceId],
    ))!;
    final purchase = h['doc_type'] == 'purchase';
    final rows = await db.q(
      'SELECT i.product_id p, p.base_unit_id u, SUM(i.qty_base) q FROM invoice_items i JOIN products p ON p.id=i.product_id WHERE i.invoice_id=? GROUP BY i.product_id ORDER BY MIN(i.id)',
      [invoiceId],
    );
    // one invoice is one load of the truck, whatever it carried; the driver's
    // own count stands when he made several
    final paid = (h['driver_trips'] as int?) ?? 0;
    final oneUnit = rows.map((r) => r['u']).toSet().length == 1;
    await db.ins(
      'INSERT INTO equipment_trips(equipment_id,date,kind,quarry,product_id,trips_count,qty_actual,driver,purchase_invoice_id,sale_invoice_id,notes,created_by,request_key) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        equipmentId,
        h['date'],
        purchase ? 'inbound' : 'outbound',
        purchase ? h['party'] : null,
        rows.length == 1 ? rows.single['p'] : null,
        paid > 0 ? paid : 1,
        // cubic metres and bags are not added together
        oneUnit ? rows.fold<int>(0, (a, r) => a + (r['q'] as int)) : 0,
        h['dname'],
        purchase ? invoiceId : null,
        purchase ? null : invoiceId,
        'من فاتورة ${purchase ? 'شراء' : 'بيع'} ${h['fiscal_year']}-${h['number']}',
        acc.userId,
        'invoice:$invoiceId',
      ],
    );
  }

  /// The truck whose log invoice [id] was written to, if it was.
  Future<int?> _loggedTruck(int id) async =>
      (await db.q1(
            "SELECT equipment_id e FROM equipment_trips WHERE request_key=? AND stock_state<>'cancelled'",
            ['invoice:$id'],
          ))?['e']
          as int?;

  Future<void> _dropTrips(int id) => db.upd(
    "UPDATE equipment_trips SET stock_state='cancelled' WHERE request_key=?",
    ['invoice:$id'],
  );

  /// The trips purchase [id] takes, whichever invoice the trip points at.
  Future<Set<int>> tripsOf(int id) async => {
    for (final r in await db.q(
      'SELECT trip_id t FROM trip_allocations WHERE invoice_id=? UNION '
      "SELECT id FROM equipment_trips t WHERE purchase_invoice_id=? AND COALESCE(t.request_key,'') NOT LIKE 'invoice:%' AND NOT EXISTS(SELECT 1 FROM trip_allocations a WHERE a.trip_id=t.id)",
      [id, id],
    ))
      r['t'] as int,
  };

  /// Received trips of the materials of [i] that are waiting for a bill and
  /// that it does not take: its goods would enter the stock a second time.
  Future<List<int>> unselectedTrips(InvoiceInput i) async {
    if (i.docType != 'purchase') return [];
    final taken = {for (final a in i.allocations) a.tripId};
    final products = {for (final l in i.items) l.productId};
    return [
      for (final r in await db.q(
        "SELECT t.id, t.product_id p FROM equipment_trips t JOIN goods_receipts g ON g.trip_id=t.id WHERE t.stock_state='received' "
        "AND g.status<>'invoiced' AND g.status<>'cancelled' AND g.qty_invoiced<g.qty_received AND t.date<=? ORDER BY t.id",
        [i.date],
      ))
        if (!taken.contains(r['id']) && products.contains(r['p']))
          r['id'] as int,
    ];
  }

  /// What does not add up about the own truck on a purchase. Said, not
  /// refused: the person entering it may know better.
  Future<List<String>> tripWarnings(InvoiceInput i) async {
    if (i.docType != 'purchase' || i.freightMode != 'own') return [];
    final ids = {for (final a in i.allocations) a.tripId};
    if (ids.isEmpty) {
      return ['النقل بآلياتك مسجَّل دون أي نقلة.'];
    }
    if (i.driverId == null) return [];
    final done = await db.scalarInt(
      'SELECT COALESCE(SUM(trips_count),0) FROM equipment_trips WHERE id IN (${ids.join(',')})',
    );
    return [
      if (done != i.driverTrips)
        'أجرة السائق عن ${i.driverTrips} نقلة، والمسجَّل في النقلات المختارة $done.',
    ];
  }

  /// The set cost of the own truck's trips, when the purchase names no freight.
  Future<int> _standardFreight(InvoiceInput i) async {
    if (i.docType != 'purchase' ||
        i.freightMode != 'own' ||
        i.freightAmount != 0 ||
        i.allocations.isNotEmpty ||
        i.driverTrips < 1 ||
        !await _freightIsCost(i.date)) {
      return i.freightAmount;
    }
    final perTrip = int.tryParse(await acc.setting('own_trip_cost')) ?? 0;
    final base = perTrip * i.driverTrips;
    return i.rate == Fx.rScale ? base : Fx.mulDiv(base, Fx.rScale, i.rate);
  }

  /// From the cut-over date the own truck's charge takes cost into stock
  /// instead of being counted as revenue.
  Future<bool> _freightIsCost(String date) async {
    final from = await acc.setting('own_freight_cost_from');
    return from.isNotEmpty && date.compareTo(from) >= 0;
  }

  Future<void> _reserveTrips(int invoiceId, InvoiceInput i) async {
    // base quantity of each product still available for allocation
    final left = <int, int>{
      for (final r in await db.q(
        'SELECT product_id p, SUM(qty_base) q FROM invoice_items WHERE invoice_id=? GROUP BY product_id',
        [invoiceId],
      ))
        r['p'] as int: r['q'] as int,
    };
    final prods = left.keys.toSet();
    final seen = <int>{};
    var freight = 0;
    for (final al in i.allocations) {
      final tid = al.tripId;
      if (!seen.add(tid)) throw AppException('النقلة مكررة في التخصيص');
      final t = await db.q1('SELECT * FROM equipment_trips WHERE id=?', [tid]);
      if (t == null || t['stock_state'] == 'cancelled') {
        throw AppException('نقلة غير موجودة أو ملغاة');
      }
      if (t['kind'] != 'inbound')
        throw AppException('النقلة المختارة ليست واردة');
      final gr = await db.q1(
        'SELECT status,qty_received,qty_invoiced FROM goods_receipts WHERE trip_id=?',
        [tid],
      );
      if (t['purchase_invoice_id'] != null && gr?['status'] != 'partial') {
        throw AppException('النقلة مرتبطة بفاتورة أخرى مسبقاً');
      }
      if (gr?['status'] == 'invoiced') {
        throw AppException('النقلة مفوترة بالكامل مسبقاً');
      }
      final heldBy = t['purchase_invoice_id'] as int?;
      if (heldBy != null && heldBy != invoiceId) {
        final hs = await db.q1('SELECT status FROM invoices WHERE id=?', [
          heldBy,
        ]);
        if (hs?['status'] == 'draft') {
          throw AppException('النقلة محجوزة لمسودة فاتورة أخرى؛ حرّرها أولاً');
        }
      }
      if (i.freightMode == 'own' && t['equipment_id'] != i.freightEquipmentId) {
        throw AppException('النقلة تخص آلية مختلفة عن المختارة');
      }
      if ((t['date'] as String).compareTo(i.date) > 0) {
        throw AppException('تاريخ النقلة بعد تاريخ الفاتورة');
      }
      if (t['product_id'] != null && !prods.contains(t['product_id'])) {
        throw AppException('مادة النقلة غير موجودة في الفاتورة');
      }
      if (t['currency_code'] != null && t['currency_code'] != i.currency) {
        throw AppException('عملة تكلفة النقلة تختلف عن عملة الفاتورة');
      }
      final rec = (gr?['qty_received'] as int?) ?? (t['qty_actual'] as int);
      final done = (gr?['qty_invoiced'] as int?) ?? 0;
      final pid = t['product_id'] as int?;
      var q = al.billingQty ?? rec - done;
      if (pid != null) {
        final avail = left[pid] ?? 0;
        if (al.billingQty == null && q > avail) q = avail;
        if (al.billingQty != null && (q <= 0 || q > rec - done)) {
          throw AppException(
            'كمية الفوترة للنقلة #$tid يجب أن تكون بين صفر والمتبقي ${Fx.qty(rec - done)}',
          );
        }
        if (q > avail) {
          throw AppException(
            'الكميات المخصصة من النقلات تتجاوز كمية المادة في الفاتورة',
          );
        }
        left[pid] = avail - q;
      }
      final total = (t['trips_count'] as int) * (t['trip_cost'] as int);
      freight += EquipmentService.freightFor(total, rec, done, q);
      await db.upd(
        'UPDATE equipment_trips SET purchase_invoice_id=? WHERE id=?',
        [invoiceId, tid],
      );
      await db.ins(
        'INSERT INTO trip_allocations(invoice_id,trip_id,qty) VALUES(?,?,?)',
        [invoiceId, tid, q],
      );
    }
    if (i.freightMode == 'own' && i.freightAmount != freight) {
      throw AppException(
        'أجرة النقل لا تطابق الكميات المخصصة من النقلات (المطلوب ${Fx.fmt(freight, Fx.mScale, trim: true)})',
      );
    }
  }

  /// Deterministic proportional split (Largest Remainder): the parts sum to
  /// [total] exactly and none is negative for a non-negative total. When every
  /// weight is zero the amount is split evenly (explicit, never "all to the
  /// last line").
  static List<int> shareOut(int total, List<int> weights) {
    if (weights.any((w) => w < 0)) {
      throw AppException('أوزان التوزيع لا تكون سالبة');
    }
    if (weights.isEmpty) return [];
    final allZero = weights.every((w) => w == 0);
    return Fx.largestRemainder(
      total,
      allZero ? List.filled(weights.length, 1) : weights,
    );
  }

  Future<void> _post(int id) async {
    var h = await db.q1('SELECT * FROM invoices WHERE id=?', [id]);
    if (h == null) throw AppException('الفاتورة غير موجودة');
    if (h['status'] != 'draft')
      throw AppException('المستند مرحّل أو ملغى مسبقاً');
    var items = await db.q(
      'SELECT * FROM invoice_items WHERE invoice_id=? ORDER BY id',
      [id],
    );
    final date = h['date'] as String;
    await acc.checkPeriodOpen(date);
    final type = h['doc_type'] as String;
    final no = '${h['fiscal_year']}-${h['number']}';
    if (type == 'sale_return' || type == 'purchase_return') {
      h = await _revalidateReturn(h, items);
      items = await db.q(
        'SELECT * FROM invoice_items WHERE invoice_id=? ORDER BY id',
        [id],
      );
    }
    switch (type) {
      case 'purchase':
        await _postPurchase(h, items, no);
      case 'sale':
        await _postSale(h, items, no);
      case 'sale_return':
        await _postSaleReturn(h, items, no);
      case 'purchase_return':
        await _postPurchaseReturn(h, items, no);
    }
    await db.upd(
      "UPDATE invoices SET status='posted', posted_at=? WHERE id=?",
      [DateTime.now().toIso8601String(), id],
    );
    // the party's balance as this invoice is first issued; documents being
    // posted again keep the one they had
    if (!_reposting) {
      await db.upd(
        'UPDATE invoices SET balance_before=$_balanceBefore '
        'WHERE id=? AND balance_before IS NULL AND contact_id IS NOT NULL',
        [id],
      );
    }
    await acc.audit('post', 'invoice', id, newData: {'type': type, 'no': no});
  }

  Future<void> _postPurchase(DRow h, List<DRow> items, String no) async {
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final contact = h['contact_id'] as int?, cashbox = h['cashbox_id'] as int?;
    final disc = h['discount'] as int;
    final f = h['freight_amount'] as int;
    final mode = h['freight_mode'] as String;
    final fPaid = mode == 'external' ? h['freight_paid'] as int : 0;
    final net = shareOut(
      h['subtotal'] as int,
      items.map((e) => e['line_total'] as int).toList(),
    );
    final discs = shareOut(
      disc,
      items.map((e) => e['line_total'] as int).toList(),
    );
    final nets = [
      for (var k = 0; k < items.length; k++)
        (items[k]['line_total'] as int) - discs[k],
    ];
    // Quantity-based freight sharing only makes sense for homogeneous items.
    final byQty =
        h['alloc_method'] == 'qty' &&
        items.map((e) => '${e['product_id']}/${e['unit_id']}').toSet().length ==
            1;
    final fAlloc = f == 0
        ? List.filled(items.length, 0)
        : shareOut(
            f,
            items
                .map(
                  (e) => byQty
                      ? e['qty_base'] as int
                      : (e['line_total'] as int) - 0,
                )
                .toList(),
          );
    final total = h['total'] as int,
        paid = h['paid'] as int,
        remaining = h['remaining'] as int;
    if (net.isEmpty) return;
    final cashOut = paid + fPaid;
    final apCarrier = mode == 'external' ? f - fPaid : 0;
    final lines = <JLine>[
      if (cashOut > 0)
        JLine.cr(
          '1010',
          cashOut,
          currency: cur,
          rate: rate,
          cashboxId: cashbox,
        ),
      if (remaining > 0)
        JLine.cr(
          '2100',
          remaining,
          currency: cur,
          rate: rate,
          contactId: contact,
        ),
      if (apCarrier > 0)
        JLine.cr(
          '2100',
          apCarrier,
          currency: cur,
          rate: rate,
          contactId: h['freight_carrier_id'] as int?,
          memo: 'أجرة نقل',
        ),
      if (mode == 'own' && f > 0)
        JLine.cr(
          await _freightIsCost(date) ? '5390' : '4900',
          f,
          currency: cur,
          rate: rate,
          memo: 'تحميل نقل داخلي',
        ),
    ];
    var creditBase = 0;
    for (final l in lines) {
      creditBase += Fx.toBase(l.amount, l.rate);
    }
    lines.insert(
      0,
      JLine.dr(
        '1100',
        total + f,
        currency: cur,
        rate: rate,
        baseOverride: creditBase,
      ),
    );
    final shares = Fx.largestRemainder(creditBase, [
      for (var k = 0; k < items.length; k++) nets[k] + fAlloc[k],
    ]);
    await goods.adoptLegacyTrips(id);
    var provTotal = 0, cogsTotal = 0, lossTotal = 0;
    for (var k = 0; k < items.length; k++) {
      final it = items[k];
      final qb = it['qty_base'] as int;
      final pid = it['product_id'] as int;
      // quarry receipts already in stock (GRNI) are billed, not re-received
      final billed = await goods.billItem(
        invoiceId: id,
        date: date,
        productId: pid,
        itemQty: qb,
        itemValue: shares[k],
        docNo: 'ش-$no',
      );
      provTotal += billed.prov;
      cogsTotal += billed.cogs;
      lossTotal += billed.loss;
      if (qb - billed.qty > 0) {
        await goods.receive(
          productId: pid,
          date: date,
          type: 'purchase',
          qtyBase: qb - billed.qty,
          valueBase: shares[k] - billed.actual,
          sourceType: 'invoice',
          sourceId: id,
          itemId: it['id'] as int,
          docNo: 'ش-$no',
        );
      }
      await db.upd(
        'UPDATE invoice_items SET unit_cost_base=?, alloc_freight=?, cost_value=? WHERE id=?',
        [Fx.mulDiv(shares[k], Fx.qScale, qb), fAlloc[k], shares[k], it['id']],
      );
    }
    if (provTotal != 0 || cogsTotal != 0 || lossTotal != 0) {
      final base = await acc.baseCurrency();
      // net stock effect = actual cost less what GRNI already holds and what
      // went to COGS; it may be negative (actual below provisional).
      final stockDelta = creditBase - provTotal - cogsTotal - lossTotal;
      lines.removeAt(0);
      if (stockDelta > 0) {
        lines.add(JLine.dr('1100', stockDelta, currency: base));
      } else if (stockDelta < 0) {
        lines.add(JLine.cr('1100', -stockDelta, currency: base));
      }
      if (provTotal > 0) lines.add(JLine.dr('2150', provTotal, currency: base));
      if (cogsTotal > 0) {
        lines.add(JLine.dr('5100', cogsTotal, currency: base));
      } else if (cogsTotal < 0) {
        lines.add(JLine.cr('5100', -cogsTotal, currency: base));
      }
      if (lossTotal > 0) {
        lines.add(JLine.dr('5600', lossTotal, currency: base));
      } else if (lossTotal < 0) {
        lines.add(JLine.cr('5600', -lossTotal, currency: base));
      }
    }
    // the driver's pay is owed to him, settled later by a wage voucher
    final driverPay = (h['driver_trips'] as int) * (h['driver_rate'] as int);
    if (h['driver_id'] != null && driverPay > 0) {
      final to = h['driver_area'] == null ? '' : ' إلى ${h['driver_area']}';
      final memo = 'أجرة ${h['driver_trips']} نقلة$to - فاتورة مشتريات $no';
      final payCur = (h['driver_currency'] as String?) ?? cur;
      final payFx = (h['driver_fx'] as int?) ?? rate;
      lines.addAll([
        JLine.dr('5200', driverPay, currency: payCur, rate: payFx, memo: memo),
        JLine.cr(
          '2200',
          driverPay,
          currency: payCur,
          rate: payFx,
          employeeId: h['driver_id'] as int,
          memo: memo,
        ),
      ]);
    }
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'فاتورة مشتريات $no',
      lines: lines,
    );
  }

  Future<void> _postSale(DRow h, List<DRow> items, String no) async {
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final contact = h['contact_id'] as int?, cashbox = h['cashbox_id'] as int?;
    final base = await acc.baseCurrency();
    // a sale posted again for its cost was accepted when it was made
    if (contact != null && !_reposting) {
      await acc.checkCreditLimit(
        contact,
        Fx.toBase(h['remaining'] as int, rate),
      );
    }
    var cogs = 0;
    final negOk =
        _reposting ||
        await acc.setting('allow_negative_stock', '0') == '1' &&
            session().allows('stock.sell_negative');
    final belowCostOk = _reposting || await acc.allows(Policy.belowCost);
    for (final it in items) {
      final qb = it['qty_base'] as int;
      int? uncQty, uncCost;
      var uncSrc = 'last_cost';
      final cost = await inv.move(
        productId: it['product_id'] as int,
        date: date,
        type: 'sale',
        qtyBase: -qb,
        sourceType: 'invoice',
        sourceId: id,
        docNo: 'ب-$no',
        allowNegative: negOk,
        sourceItemId: it['id'] as int,
        estUnitCost: it['est_unit_cost'] as int?,
        onUncovered: (q, c, src) {
          uncQty = q;
          uncCost = c;
          uncSrc = src;
        },
      );
      if (uncQty != null && uncQty! > 0) {
        await neg.openLayer(
          productId: it['product_id'] as int,
          invoiceId: id,
          itemId: it['id'] as int,
          date: date,
          qty: uncQty!,
          cost: uncCost!,
          source: uncSrc,
        );
      }
      if (!belowCostOk &&
          cost >
              Fx.toBase(
                (it['line_total'] as int) - (it['alloc_discount'] as int),
                rate,
              )) {
        final p = await db.q1('SELECT name FROM products WHERE id=?', [
          it['product_id'],
        ]);
        throw AppException(
          'سعر ${p?['name']} أقل من كلفته، والبيع تحت الكلفة ممنوع من «السياسات»',
        );
      }
      cogs += cost;
      await db.upd(
        'UPDATE invoice_items SET unit_cost_base=?, cost_value=? WHERE id=?',
        [Fx.mulDiv(cost, Fx.qScale, qb), cost, it['id']],
      );
    }
    final paid = h['paid'] as int, remaining = h['remaining'] as int;
    final transport = h['transport_mode'] == 'separate'
        ? h['transport_amount'] as int
        : 0;
    final dPaid = paid > 0 ? Fx.toBase(paid, rate) : 0;
    final dRem = remaining > 0 ? Fx.toBase(remaining, rate) : 0;
    final tBase = transport > 0 ? Fx.toBase(transport, rate) : 0;
    final revenue = (h['subtotal'] as int) - (h['discount'] as int);
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'فاتورة مبيعات $no',
      lines: [
        if (paid > 0)
          JLine.dr('1010', paid, currency: cur, rate: rate, cashboxId: cashbox),
        if (remaining > 0)
          JLine.dr(
            '1200',
            remaining,
            currency: cur,
            rate: rate,
            contactId: contact,
          ),
        JLine.cr(
          '4100',
          revenue,
          currency: cur,
          rate: rate,
          baseOverride: dPaid + dRem - tBase,
        ),
        if (transport > 0)
          JLine.cr('4200', transport, currency: cur, rate: rate),
        if (cogs > 0) JLine.dr('5100', cogs, currency: base),
        if (cogs > 0) JLine.cr('1100', cogs, currency: base),
      ],
    );
  }

  Future<DRow> _original(DRow h, String expectType) async {
    final o = await db.q1('SELECT * FROM invoices WHERE id=?', [
      h['original_invoice_id'],
    ]);
    if (o == null || o['doc_type'] != expectType || o['status'] != 'posted')
      throw AppException('الفاتورة الأصلية غير صالحة للإرجاع');
    if (o['currency_code'] != h['currency_code'] || o['rate'] != h['rate'])
      throw AppException('عملة وسعر صرف المرتجع يجب أن تطابق الفاتورة الأصلية');
    return o;
  }

  /// Sums of what earlier POSTED returns already took from an original item.
  /// What a return of [qty] (in the original line's unit) will post for that
  /// line: the same share rules as posting, over what was already returned.
  Future<({int lt, int disc})> returnPreview(
    int originalItemId,
    int qty,
    int decimals,
  ) async {
    final oi = await db.q1('SELECT * FROM invoice_items WHERE id=?', [
      originalItemId,
    ]);
    if (oi == null || qty <= 0) return (lt: 0, disc: 0);
    final qb = InventoryService.convert(qty, oi['factor'] as int);
    final p = await _priorReturns(originalItemId);
    final sh = _returnShare(
      oi,
      qb,
      p.qty,
      p.disc,
      p.lt,
      Fx.roundMoney(Fx.lineTotal(qty, oi['unit_price'] as int), decimals),
    );
    return (lt: sh.lt, disc: sh.disc);
  }

  Future<({int qty, int disc, int lt})> _priorReturns(int origItemId) async {
    final r = await db.q1(
      "SELECT COALESCE(SUM(ii.qty_base),0) q, COALESCE(SUM(ii.alloc_discount),0) d, COALESCE(SUM(ii.line_total),0) l FROM invoice_items ii JOIN invoices v ON v.id=ii.invoice_id WHERE ii.original_item_id=? AND v.status='posted'",
      [origItemId],
    );
    return (qty: r!['q'] as int, disc: r['d'] as int, lt: r['l'] as int);
  }

  /// Discount and value of a (partial) return, from what REMAINS of the
  /// original item: the last return takes the exact remainder, earlier ones the
  /// cumulative pro-rata share, so the sum of all returns equals the original
  /// and never exceeds it (rounding is settled deterministically).
  ({int disc, int lt}) _returnShare(
    DRow oi,
    int qb,
    int priorQty,
    int priorDisc,
    int priorLt,
    int lt0,
  ) {
    final total = oi['qty_base'] as int;
    final origDisc = oi['alloc_discount'] as int;
    final origLt = oi['line_total'] as int;
    var lt = lt0;
    int disc;
    if (priorQty + qb >= total) {
      disc = origDisc - priorDisc;
      lt = origLt - priorLt;
    } else {
      int cum(int q) => total == 0 ? 0 : Fx.mulDiv(origDisc, q, total);
      disc = cum(priorQty + qb) - priorDisc;
      final maxD = origDisc - priorDisc;
      if (disc < 0) disc = 0;
      if (disc > maxD) disc = maxD;
    }
    if (lt < 0 || priorLt + lt > origLt) {
      throw AppException('قيمة المرتجع تتجاوز قيمة البند الأصلي');
    }
    if (disc > lt) disc = lt;
    return (disc: disc, lt: lt);
  }

  /// Re-validates a return draft at posting time against what other returns
  /// have posted since it was saved; allocations are recomputed in place.
  Future<DRow> _revalidateReturn(DRow h, List<DRow> items) async {
    final o = await db.q1('SELECT * FROM invoices WHERE id=?', [
      h['original_invoice_id'],
    ]);
    if (o == null) return h;
    var discTotal = 0, subTotal = 0;
    final sameQ = <int, int>{}, sameD = <int, int>{}, sameL = <int, int>{};
    for (final it in items) {
      final oid = it['original_item_id'] as int;
      final oi = await _origItem(it, o['id'] as int);
      final prs = await _priorReturns(oid);
      final cur = it['qty_base'] as int;
      final price = oi['unit_price'] as int;
      final lt0 = it['line_total'] as int;
      final sh = _returnShare(
        oi,
        cur,
        prs.qty + (sameQ[oid] ?? 0),
        prs.disc + (sameD[oid] ?? 0),
        prs.lt + (sameL[oid] ?? 0),
        lt0 > 0 ? lt0 : Fx.roundMoney(Fx.lineTotal(it['qty'] as int, price), 2),
      );
      sameQ[oid] = (sameQ[oid] ?? 0) + cur;
      sameD[oid] = (sameD[oid] ?? 0) + sh.disc;
      sameL[oid] = (sameL[oid] ?? 0) + sh.lt;
      discTotal += sh.disc;
      subTotal += sh.lt;
      if (sh.disc != it['alloc_discount'] || sh.lt != lt0) {
        await db.upd(
          'UPDATE invoice_items SET alloc_discount=?, line_total=? WHERE id=?',
          [sh.disc, sh.lt, it['id']],
        );
      }
    }
    if (discTotal != h['discount'] || subTotal != h['subtotal']) {
      final newTotal = subTotal - discTotal;
      final oldTotal = h['total'] as int;
      final extra = oldTotal - (h['subtotal'] as int) + (h['discount'] as int);
      final total = newTotal + extra;
      if ((h['paid'] as int) > total) {
        throw AppException(
          'تغيّرت قيمة المرتجع بسبب مرتجعات أخرى رُحّلت؛ أعد فتح المسودة وصحّح المبلغ المدفوع',
        );
      }
      await db.upd(
        'UPDATE invoices SET subtotal=?, discount=?, total=?, remaining=? WHERE id=?',
        [subTotal, discTotal, total, total - (h['paid'] as int), h['id']],
      );
      return (await db.q1('SELECT * FROM invoices WHERE id=?', [h['id']]))!;
    }
    return h;
  }

  Future<DRow> _origItem(DRow it, int origInvoice) async {
    final oi = await db.q1(
      'SELECT * FROM invoice_items WHERE id=? AND invoice_id=?',
      [it['original_item_id'], origInvoice],
    );
    if (oi == null)
      throw AppException('بند المرتجع غير مرتبط بالفاتورة الأصلية');
    final returned = await db.scalarInt(
      "SELECT COALESCE(SUM(ii.qty_base),0) FROM invoice_items ii JOIN invoices v ON v.id=ii.invoice_id WHERE ii.original_item_id=? AND (v.status='posted' OR (v.id=? AND ii.id<?))",
      [oi['id'], it['invoice_id'], it['id']],
    );
    if ((it['qty_base'] as int) + returned > (oi['qty_base'] as int))
      throw AppException('كمية المرتجع تتجاوز الكمية المتبقية القابلة للإرجاع');
    return oi;
  }

  Future<void> _postSaleReturn(DRow h, List<DRow> items, String no) async {
    final o = await _original(h, 'sale');
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final base = await acc.baseCurrency();
    var cost = 0;
    for (final it in items) {
      final oi = await _origItem(it, o['id'] as int);
      final qb = it['qty_base'] as int;
      final rc = await neg.returnCost(
        oi,
        qb,
        invoiceId: id,
        itemId2: it['id'] as int,
      );
      final c = rc.c;
      await db.upd('UPDATE invoice_items SET cost_value=? WHERE id=?', [
        c,
        it['id'],
      ]);
      final pid = it['product_id'] as int;
      if (rc.r1 > 0) {
        // units that only existed as this item's own negative layer
        await inv.move(
          productId: pid,
          date: date,
          type: 'sale_return',
          qtyBase: rc.r1,
          valueBase: rc.c1,
          sourceType: 'invoice',
          sourceId: id,
          sourceItemId: it['id'] as int,
          docNo: 'مب-$no',
          costBasis: 'layer_cancel',
        );
      }
      if (rc.r2 > 0) {
        // real goods coming back: through the central inbound path so any other
        // open negative layer of the product is covered
        await goods.receive(
          productId: pid,
          date: date,
          type: 'sale_return',
          qtyBase: rc.r2,
          valueBase: rc.c2,
          sourceType: 'invoice',
          sourceId: id,
          itemId: it['id'] as int,
          docNo: 'مب-$no',
        );
      }
      await db.upd('UPDATE invoice_items SET unit_cost_base=? WHERE id=?', [
        oi['unit_cost_base'],
        it['id'],
      ]);
      cost += c;
    }
    final total = h['total'] as int,
        paid = h['paid'] as int,
        remaining = h['remaining'] as int;
    if (remaining > 0 && o['contact_id'] == null)
      throw AppException('زبون نقدي: يجب أن يكون المرتجع نقدياً بالكامل');
    final cr =
        (paid > 0 ? Fx.toBase(paid, rate) : 0) +
        (remaining > 0 ? Fx.toBase(remaining, rate) : 0);
    // money goes back only as far as money came in
    if (paid > 0 && o['contact_id'] != null) {
      final refunded = await db.scalarInt(
        "SELECT COALESCE(SUM(paid),0) FROM invoices WHERE original_invoice_id=? AND status='posted' AND id<>?",
        [o['id'], id],
      );
      final owed = await db.scalarInt(
        'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id '
        "WHERE a.code='1200' AND l.contact_id=? AND l.currency_code=?",
        [o['contact_id'], cur],
      );
      final atCounter = (o['paid'] as int) - refunded;
      final overOwed = total - (owed > 0 ? owed : 0);
      if (paid > atCounter && paid > overOwed) {
        final most = atCounter > overOwed ? atCounter : overOwed;
        throw AppException(
          'لا يمكن رد ${Fx.money(paid)} $cur نقداً: الزبون لم يدفع هذا المبلغ. أقصى ما يُرد ${Fx.money(most > 0 ? most : 0)}، والباقي يُخصم من دينه.',
        );
      }
    }
    await db.upd('UPDATE invoices SET contact_id=? WHERE id=?', [
      o['contact_id'],
      id,
    ]);
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'مرتجع مبيعات $no',
      lines: [
        JLine.dr('4100', total, currency: cur, rate: rate, baseOverride: cr),
        if (paid > 0)
          JLine.cr(
            '1010',
            paid,
            currency: cur,
            rate: rate,
            cashboxId: h['cashbox_id'] as int?,
          ),
        if (remaining > 0)
          JLine.cr(
            '1200',
            remaining,
            currency: cur,
            rate: rate,
            contactId: o['contact_id'] as int?,
          ),
        if (cost > 0) JLine.dr('1100', cost, currency: base),
        if (cost > 0) JLine.cr('5100', cost, currency: base),
      ],
    );
  }

  Future<void> _postPurchaseReturn(DRow h, List<DRow> items, String no) async {
    final o = await _original(h, 'purchase');
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final base = await acc.baseCurrency();
    var cost = 0;
    for (final it in items) {
      final oi = await _origItem(it, o['id'] as int);
      final qb = it['qty_base'] as int;
      final rc = await neg.returnCost(
        oi,
        qb,
        invoiceId: id,
        itemId2: it['id'] as int,
      );
      await db.upd('UPDATE invoice_items SET cost_value=? WHERE id=?', [
        rc.c,
        it['id'],
      ]);
      // stock leaves at the CURRENT weighted-average cost; the difference to
      // the amount refunded by the supplier goes to 5600 below
      final used = await inv.move(
        productId: it['product_id'] as int,
        date: date,
        type: 'purchase_return',
        qtyBase: -qb,
        sourceType: 'invoice',
        sourceId: id,
        docNo: 'مش-$no',
      );
      await db.upd('UPDATE invoice_items SET unit_cost_base=? WHERE id=?', [
        oi['unit_cost_base'],
        it['id'],
      ]);
      cost += used;
    }
    final paid = h['paid'] as int, remaining = h['remaining'] as int;
    if (remaining > 0 && o['contact_id'] == null)
      throw AppException('مورد غير محدد: يجب أن يكون الاسترداد نقدياً بالكامل');
    final dr =
        (paid > 0 ? Fx.toBase(paid, rate) : 0) +
        (remaining > 0 ? Fx.toBase(remaining, rate) : 0);
    await db.upd('UPDATE invoices SET contact_id=? WHERE id=?', [
      o['contact_id'],
      id,
    ]);
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'مرتجع مشتريات $no',
      lines: [
        if (paid > 0)
          JLine.dr(
            '1010',
            paid,
            currency: cur,
            rate: rate,
            cashboxId: h['cashbox_id'] as int?,
          ),
        if (remaining > 0)
          JLine.dr(
            '2100',
            remaining,
            currency: cur,
            rate: rate,
            contactId: o['contact_id'] as int?,
          ),
        JLine.cr('1100', cost, currency: base),
        if (dr > cost)
          JLine.cr('5600', 0, currency: base, baseOverride: dr - cost),
        if (cost > dr)
          JLine.dr('5600', 0, currency: base, baseOverride: cost - dr),
      ],
    );
  }

  /// Cancel a posted (or draft) document. Posted: reverses journal and stock.
  /// Refuses a cancellation whose cost effects other documents depend on:
  /// later cost adjustments on a sale's items, or sales priced after a
  /// purchase invoice re-costed stock. The user is pointed to a return /
  /// correcting document instead of a silent partial reversal.
  Future<void> _guardCostDependencies(int id, String docType) async {
    if (docType == 'sale') {
      // per line and per source: two opposite adjustments are still two
      // dependencies, so a zero total proves nothing
      // any adjustment from a document that is still in force, whatever it sums
      // to (a cancelled source has already undone its own rows)
      final net = await db.scalarInt(
        "SELECT COUNT(*) FROM cost_adjustments ca JOIN invoice_items ii ON ii.id=ca.invoice_item_id WHERE ii.invoice_id=? AND NOT (ca.source_type='invoice' AND (ca.source_id=? OR ca.source_id IN (SELECT id FROM invoices WHERE status='cancelled')))",
        [id, id],
      );
      if (net != 0) {
        throw AppException(
          'لا يمكن إلغاء الفاتورة: عُدّلت تكلفة بنودها لاحقاً بتسوية تكلفة (نقلة أو مخزون سالب). أنشئ مرتجعاً أو مستند تصحيح.',
        );
      }
    }
    if (docType == 'purchase') {
      await _guardLaterBillings(id);
      for (final m in await db.q(
        "SELECT product_id, MIN(id) first FROM inventory_movements WHERE source_type='invoice' AND source_id=? AND type='cost_adjustment' AND reverses_id IS NULL GROUP BY product_id",
        [id],
      )) {
        final later = await db.scalarInt(
          "SELECT COUNT(*) FROM inventory_movements WHERE product_id=? AND id>? AND qty_base<0 AND type<>'reversal' AND NOT (source_type='invoice' AND source_id=?)",
          [m['product_id'], m['first'], id],
        );
        if (later > 0) {
          throw AppException(
            'لا يمكن إلغاء الفاتورة: توجد حركات صرف لاحقة سُعّرت على التكلفة بعد تسوية هذه الفاتورة. أنشئ مرتجع شراء أو مستند تصحيح.',
          );
        }
      }
    }
  }

  /// A receipt's cost was allocated invoice by invoice (and re-costed on top
  /// of the earlier ones): only the latest allocation can be undone. Judged by
  /// the records themselves, so a zero cost difference is still a dependency.
  Future<void> _guardLaterBillings(int id) async {
    final later = await db.q(
      "SELECT DISTINCT v.fiscal_year, v.number FROM invoices v WHERE v.status='posted' AND v.id<>? AND (v.id IN ("
      "SELECT b.invoice_id FROM receipt_billings b JOIN receipt_billings m ON m.receipt_id=b.receipt_id AND b.id>m.id WHERE m.invoice_id=? AND m.status='active' AND b.status='active') "
      "OR v.id IN (SELECT r2.source_id FROM cost_reprices r1 JOIN cost_reprices r2 ON r2.movement_id=r1.movement_id AND r2.id>r1.id WHERE r1.source_type='invoice' AND r1.source_id=? AND r2.source_type='invoice'))",
      [id, id, id],
    );
    if (later.isNotEmpty) {
      throw AppException(
        'لا يمكن إلغاء هذه الفاتورة قبل إلغاء الفواتير اللاحقة التي اعتمدت على تكلفتها: ${later.map((r) => '${r['fiscal_year']}-${r['number']}').join('، ')}',
      );
    }
  }

  Future<void> cancel(
    int id,
    String reason, {
    String? reverseDate,
    bool forCorrection = false,
  }) async {
    AccountingService.needReason(reason);
    final h = await db.q1('SELECT * FROM invoices WHERE id=?', [id]);
    if (h == null) throw AppException('الفاتورة غير موجودة');
    _req('${_mod(h['doc_type'] as String)}:cancel');
    await db.transaction(() async {
      final st = h['status'];
      if (st == 'cancelled') throw AppException('المستند ملغى مسبقاً');
      if (!forCorrection) await _dropTrips(id);
      final sound = st == 'posted'
          ? await neg.consistentProducts(id)
          : const <int, String>{};
      if (st == 'posted') {
        final rets = await db.scalarInt(
          "SELECT COUNT(*) FROM invoices WHERE original_invoice_id=? AND status='posted'",
          [id],
        );
        if (rets > 0)
          throw AppException(
            'لا يمكن إلغاء فاتورة لها مرتجعات مرحلة. ألغِ المرتجعات أولاً',
          );
        final today = reverseDate ?? await acc.reversalDate('invoice', id);
        // pre-GRNI invoices replaced the cost of received trips; undoing them
        // would put goods back at zero cost with nothing owed to anyone.
        final legacy = await db.scalarInt(
          "SELECT COUNT(*) FROM equipment_trips WHERE purchase_invoice_id=? AND stock_state='replaced'",
          [id],
        );
        if (legacy > 0) {
          throw AppException(
            'لا يمكن إلغاء فاتورة قديمة حلّت محل نقلات مستلمة. استخدم مرتجع شراء أو مستند تصحيح.',
          );
        }
        await _guardCostDependencies(id, h['doc_type'] as String);
        if (h['doc_type'] == 'purchase') {
          // a correction posts the goods again, which settles them again
          if (forCorrection) await neg.unsettle('invoice', id, today);
          await neg.guardReceiptCancel('invoice', id);
        }
        if (h['doc_type'] == 'sale') await neg.onSaleCancel(id);
        if (h['doc_type'] == 'sale_return') await neg.onReturnCancel(id);
        await inv.reverseSource('invoice', id, today);
        await acc.reverse(
          'invoice',
          id,
          today,
          'إلغاء فاتورة ${h['fiscal_year']}-${h['number']}',
          checkCash: !forCorrection,
        );
      }
      // Trips whose goods were replaced by this invoice are physically at the
      // center: receive them back into stock (provisional again).
      if (st == 'posted') {
        // same accounting date as the journal/stock reversal above
        await goods.reverseBillings(
          id,
          reverseDate ?? await acc.reversalDate('invoice', id),
        );
        // e.g. a return that closed a negative sale, after new stock arrived:
        // undoing it would leave a negative sale open beside positive stock
        final now = await neg.consistentProducts(id);
        for (final p in sound.entries) {
          if (!now.containsKey(p.key)) {
            throw AppException(
              'لا يمكن إلغاء هذا المستند: حركات لاحقة للمادة ${p.value} (بيع بالسالب أو بضاعة وصلت بعده) تعتمد عليه. سجّل التصحيح بفاتورة جديدة.',
            );
          }
        }
      }
      await _releaseTrips(id);
      await db.upd(
        "UPDATE invoices SET status='cancelled', cancelled_at=?, notes=COALESCE(notes,'')||? WHERE id=?",
        [DateTime.now().toIso8601String(), ' [إلغاء: $reason]', id],
      );
      await acc.audit(
        'cancel',
        'invoice',
        id,
        oldData: {'status': st},
        newData: {'reason': reason},
      );
    });
  }
}
