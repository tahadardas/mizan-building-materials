import 'dart:convert';
import 'chart_service.dart';
import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';

class AppException implements Exception {
  AppException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Period close found open negative stock / unbilled receipts: a manager
/// may confirm them explicitly and retry with `acknowledgeOpen: true`.
class OpenBalancesException extends AppException {
  OpenBalancesException(super.message);
}

/// One side of a journal entry. [amount] is a scaled int (1e4) in the
/// *original* currency; the base value = amount*rate unless [baseOverride].
class JLine {
  JLine.dr(
    this.code,
    this.amount, {
    required this.currency,
    this.rate = 10000000000,
    this.baseOverride,
    this.contactId,
    this.cashboxId,
    this.employeeId,
    this.equipmentId,
    this.memo,
  }) : isDebit = true;
  JLine.cr(
    this.code,
    this.amount, {
    required this.currency,
    this.rate = 10000000000,
    this.baseOverride,
    this.contactId,
    this.cashboxId,
    this.employeeId,
    this.equipmentId,
    this.memo,
  }) : isDebit = false;
  final String code;
  final int amount;
  final bool isDebit;
  final String currency;
  final int rate;
  final int? baseOverride;
  final int? contactId, cashboxId, employeeId, equipmentId;
  final String? memo;
}

class AccountingService {
  AccountingService(this.db, this.session);
  final AppDatabase db;
  final Session? Function() session;
  final Map<String, int> _acc = {};

  int? get userId => session()?.userId;

  /// A posted document is cancelled and kept. Nothing stored in the database
  /// can change that; only code that builds this service can.
  bool erasePosted = false;

  /// Wired by Services: re-validates the logged-in user before any mutation.
  Future<void> Function(Session s)? sessionValidator;

  Future<void> _validateSession() async {
    final s = session();
    if (s != null && sessionValidator != null) await sessionValidator!(s);
  }

  Future<String> setting(String key, [String def = '']) async {
    final r = await db.q1(
      'SELECT svalue AS value FROM app_settings WHERE skey=?',
      [key],
    );
    return (r?['value'] as String?) ?? def;
  }

  Future<void> setSetting(String key, String value) async {
    if (key == 'base_currency') {
      final cur = await db.q1(
        'SELECT svalue AS v FROM app_settings WHERE skey=?',
        [key],
      );
      final used = await db.scalarInt('SELECT COUNT(*) FROM journal_entries');
      if (cur != null && cur['v'] != value && used > 0) {
        throw AppException(
          'لا يمكن تغيير العملة المحاسبية بعد وجود قيود مرحّلة',
        );
      }
    }
    await db.ins(
      'INSERT INTO app_settings(skey,svalue) VALUES(?,?) ON CONFLICT(skey) DO UPDATE SET svalue=excluded.svalue',
      [key, value],
    );
  }

  Future<String> baseCurrency() async => setting('base_currency', 'USD');

  /// Where an expense of this type is posted: the account of the chart the type
  /// stands for, or its category's account if it has none.
  Future<String> expenseAccount(int typeId, String category) async {
    final levies = await setting('levy_types');
    final own = levies.isEmpty
        ? null
        : (jsonDecode(levies) as Map)['$typeId'] as String?;
    return own ?? {'labor': '5200', 'equipment': '5300'}[category] ?? '5400';
  }

  /// A removed account's id must not be remembered.
  void forgetAccount(String code) => _acc.remove(code);

  Future<int> accountId(String code) async {
    final c = _acc[code];
    if (c != null) return c;
    final r = await db.q1('SELECT id FROM accounts WHERE code=?', [code]);
    if (r == null) throw AppException('حساب غير موجود: $code');
    return _acc[code] = r['id'] as int;
  }

  int fiscalYear(String date) => int.parse(date.substring(0, 4));

  /// The entries of a document as they stand, for the audit log: an edit or a
  /// deletion rewrites the journal, and this is what stays of what was there.
  Future<List<Map<String, Object?>>> entriesOf(String source, int id) async => [
    for (final r in await db.q(
      'SELECT e.entry_no,e.date,e.kind,a.code,l.debit_base d,l.credit_base c,l.currency_code cur,l.debit_orig do,l.credit_orig co '
      'FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id JOIN accounts a ON a.id=l.account_id '
      'WHERE e.source_type=? AND e.source_id=? ORDER BY e.id,l.id',
      [source, id],
    ))
      Map.of(r),
  ];

  /// The number an edited document keeps, waiting for its new content.
  final _keep = <(String, int), int>{};

  /// Keeps the entry of a document that is about to be posted again under the
  /// same id: it moves to "<source>_v", beside an entry that takes it back on
  /// the same day, so nothing posted is erased and no balance changes.
  Future<void> supersede(String source, int id, {String? why}) async {
    final orig = await db.q1(
      "SELECT * FROM journal_entries WHERE source_type=? AND source_id=? AND kind='orig'",
      [source, id],
    );
    if (orig == null) return;
    final eid = orig['id'] as int;
    final undone = await db.q1(
      "SELECT 1 FROM journal_entries WHERE source_type=? AND source_id=? AND kind='reversal'",
      [source, id],
    );
    await db.upd(
      'UPDATE journal_entries SET source_type=?,source_id=? WHERE source_type=? AND source_id=?',
      ['${source}_v', eid, source, id],
    );
    if (undone != null) return;
    final date = orig['date'] as String;
    final mirror = await db.ins(
      "INSERT INTO journal_entries(entry_no,date,source_type,source_id,kind,description,created_by,ts) VALUES(?,?,?,?,'reversal',?,?,?)",
      [
        await nextNumber('entry', fiscalYear(date)),
        date,
        '${source}_v',
        eid,
        'تصحيح: ${orig['description'] ?? ''}${why == null ? '' : ' - $why'}',
        userId,
        DateTime.now().toIso8601String(),
      ],
    );
    await db.upd(
      'INSERT INTO journal_lines(entry_id,account_id,debit_base,credit_base,currency_code,debit_orig,credit_orig,rate,contact_id,cashbox_id,employee_id,equipment_id,memo) '
      'SELECT ?,account_id,credit_base,debit_base,currency_code,credit_orig,debit_orig,rate,contact_id,cashbox_id,employee_id,equipment_id,memo FROM journal_lines WHERE entry_id=?',
      [mirror, eid],
    );
  }

  /// Whoever takes back something posted says why.
  static String needReason(String? reason) {
    final r = reason?.trim() ?? '';
    if (r.isEmpty) throw AppException('اكتب سبب التصحيح');
    return r;
  }

  /// Edits a posted document as itself: [cancelOld] undoes it (with all its
  /// guards) and [create] posts the new content under the old number. The old
  /// row stays cancelled, with its entry and the one undoing it, under a
  /// negative number which every list skips.
  Future<T> editInPlace<T>({
    required String table,
    required String source,
    required String docType,
    required int id,
    required Future<void> Function() cancelOld,
    required Future<T> Function() create,
    required String reason,
  }) => db.transaction(() async {
    final why = needReason(reason);
    final old = await db.q1('SELECT * FROM $table WHERE id=?', [id]);
    if (old == null) throw AppException('المستند غير موجود');
    // removing an entry rewrites its day: that day must still be open
    await checkPeriodOpen((old['date'] ?? old['end_date']) as String);
    final was = await entriesOf(source, id);
    await cancelOld();
    await db.upd('UPDATE $table SET number=? WHERE id=?', [-id, id]);
    _keep[(docType, old['fiscal_year'] as int)] = old['number'] as int;
    try {
      final result = await create();
      // the new row is the same document: who made it first, and when
      if (result is int && (table == 'invoices' || table == 'vouchers')) {
        await db.upd('UPDATE $table SET created_by=?,created_at=? WHERE id=?', [
          old['created_by'],
          old['created_at'],
          result,
        ]);
      }
      if (result is int && table == 'invoices') {
        await db.upd('UPDATE invoices SET corrects_id=? WHERE id=?', [
          id,
          result,
        ]);
        await db.upd('UPDATE invoices SET corrected_by_id=? WHERE id=?', [
          result,
          id,
        ]);
      }
      await audit(
        'update',
        source,
        id,
        oldData: {...old, 'entries': was},
        newData: {'reason': why, 'new_id': result is int ? result : id},
      );
      return result;
    } finally {
      _keep.clear();
    }
  });

  /// Deletes a document into the recycle bin: [cancelOld] undoes it (with all
  /// its guards), its entries are removed and the row is left under a negative
  /// number, which every list skips. What it was stays in the audit log.
  Future<void> discard({
    required String table,
    required String source,
    required int id,
    required Future<void> Function() cancelOld,
    Map<String, Object?> extra = const {},
    bool postedToo = false,
  }) => db.transaction(() async {
    final old = await db.q1('SELECT * FROM $table WHERE id=?', [id]);
    if (old == null || (old['number'] as int) < 0) {
      throw AppException('المستند غير موجود أو محذوف');
    }
    if (!postedToo && !erasePosted && old['status'] != 'draft') {
      throw AppException(
        'المستند المرحّل لا يُحذف حفاظاً على التاريخ المحاسبي. استعمل «إلغاء»: يبقى محفوظاً مع قيده العكسي. ',
      );
    }
    final was = await entriesOf(source, id);
    if (old['status'] != 'cancelled') await cancelOld();
    // removing an entry rewrites its day: every such day must still be open
    for (final e in await db.q(
      'SELECT date FROM journal_entries WHERE source_type=? AND source_id=?',
      [source, id],
    )) {
      await checkPeriodOpen(e['date'] as String);
    }
    await db.upd(
      'DELETE FROM journal_lines WHERE entry_id IN (SELECT id FROM journal_entries WHERE source_type=? AND source_id=?)',
      [source, id],
    );
    await db.upd(
      'DELETE FROM journal_entries WHERE source_type=? AND source_id=?',
      [source, id],
    );
    await db.upd("UPDATE $table SET number=?,status='cancelled' WHERE id=?", [
      -id,
      id,
    ]);
    await audit(
      'delete',
      source,
      id,
      oldData: {...old, ...extra, 'entries': was},
    );
  });

  /// Next number for a document type in a fiscal year (call inside a transaction).
  Future<int> nextNumber(String docType, int year) async {
    final kept = _keep.remove((docType, year));
    if (kept != null) return kept;
    await db.ins(
      'INSERT INTO doc_sequences(doc_type,fiscal_year,last_no) VALUES(?,?,0) ON CONFLICT DO NOTHING',
      [docType, year],
    );
    await db.upd(
      'UPDATE doc_sequences SET last_no=last_no+1 WHERE doc_type=? AND fiscal_year=?',
      [docType, year],
    );
    return db.scalarInt(
      'SELECT last_no FROM doc_sequences WHERE doc_type=? AND fiscal_year=?',
      [docType, year],
    );
  }

  /// Closes every period up to [through]. Refuses when drafts, a missing
  /// cash closing, or an unbalanced ledger would make the closed period
  /// untrustworthy.
  /// Summary of the balances that stay open across a period close.
  Future<
    ({
      int negProducts,
      int negQty,
      int negCost,
      int unbilled,
      int unbilledValue,
    })
  >
  openBalances(String through) async {
    // from the dated movement ledger, never from today's layer/receipt status
    final n = await db.q1(
      'SELECT COUNT(*) p, COALESCE(-SUM(q),0) q, COALESCE(-SUM(v),0) c FROM (SELECT product_id, SUM(qty_base) q, SUM(value_base) v FROM inventory_movements WHERE date<=? GROUP BY product_id HAVING q<0)',
      [through],
    );
    final u = await db.q1(
      'SELECT COUNT(*) n, COALESCE(SUM(v),0) v FROM ($_receiptsAsOf) WHERE q>0',
      List.filled(5, through),
    );
    return (
      negProducts: n!['p'] as int,
      negQty: n['q'] as int,
      negCost: n['c'] as int,
      unbilled: u!['n'] as int,
      unbilledValue: u['v'] as int,
    );
  }

  /// Per goods receipt: quantity [q] and provisional value [v] still unbilled
  /// at a date (cancellations and billings dated later do not count).
  static const _receiptsAsOf =
      "SELECT g.qty_received - COALESCE(SUM(b.qty),0) q, g.provisional_cost - COALESCE(SUM(b.provisional_cost),0) v FROM goods_receipts g "
      "LEFT JOIN (SELECT rb.receipt_id, rb.qty, rb.provisional_cost FROM receipt_billings rb JOIN invoices i ON i.id=rb.invoice_id WHERE i.date<=? "
      "AND NOT EXISTS(SELECT 1 FROM journal_entries r WHERE r.source_type='invoice' AND r.source_id=i.id AND r.kind='reversal' AND r.date<=?) "
      "AND (rb.status='active' OR EXISTS(SELECT 1 FROM journal_entries r WHERE r.source_type='invoice' AND r.source_id=i.id AND r.kind='reversal' AND r.date>?))) b ON b.receipt_id=g.id "
      "WHERE g.receipt_date<=? AND NOT EXISTS(SELECT 1 FROM journal_entries r WHERE r.source_type='trip' AND r.source_id=g.trip_id AND r.kind='reversal' AND r.date<=?) "
      "GROUP BY g.id";

  /// Products whose open negative layers AT [through] do not equal their
  /// negative stock at that date.
  Future<List<String>> layerMismatchAsOf(String through) async {
    String reversedBy(String type, String id) =>
        "EXISTS(SELECT 1 FROM inventory_movements x WHERE x.type='reversal' AND x.source_type=$type AND x.source_id=$id AND x.date<=?)";
    final rows = await db.q(
      """SELECT p.name FROM products p
         LEFT JOIN (SELECT product_id, SUM(qty_base) q FROM inventory_movements WHERE date<=? GROUP BY product_id) m ON m.product_id=p.id
         LEFT JOIN (
           SELECT l.product_id, SUM(l.original_negative_qty
             - COALESCE((SELECT SUM(s.qty) FROM negative_stock_settlements s WHERE s.layer_id=l.id
                 AND COALESCE((SELECT MIN(i.date) FROM inventory_movements i WHERE i.source_id=s.in_source_id AND (i.source_type=s.in_source_type OR (s.in_source_type=i.source_type||'_cancel' AND i.type='reversal'))),substr(s.settled_at,1,10))<=?
                 AND NOT ${reversedBy('s.in_source_type', 's.in_source_id')}),0)
             - COALESCE((SELECT SUM(y.qty) FROM layer_returns y JOIN invoices v ON v.id=y.return_invoice_id WHERE y.layer_id=l.id AND v.date<=?
                 AND NOT ${reversedBy("'invoice'", 'v.id')}),0)) q
           FROM negative_stock_layers l WHERE l.sale_date<=? AND NOT ${reversedBy("'invoice'", 'l.source_invoice_id')}
           GROUP BY l.product_id) x ON x.product_id=p.id
         WHERE COALESCE(x.q,0) <> MAX(0,-COALESCE(m.q,0))""",
      List.filled(7, through),
    );
    return [for (final r in rows) '${r['name']}'];
  }

  /// [acknowledgeOpen]: a manager's explicit confirmation that open negative
  /// stock / unbilled receipts at the closing date are real and justified.
  /// Without it the close is refused with a summary of what is open.
  Future<void> closePeriod(
    String through, {
    bool acknowledgeOpen = false,
  }) => db.transaction(() async {
    session().need('period.close');
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(through)) {
      throw AppException('تاريخ غير صالح');
    }
    final cur = await setting('closed_through');
    if (cur.isNotEmpty && through.compareTo(cur) < 0) {
      throw AppException('لا يمكن إعادة فتح فترة مغلقة من هنا');
    }
    if (through.compareTo(DateTime.now().toIso8601String().substring(0, 10)) >
        0) {
      throw AppException('لا يمكن إغلاق فترة في المستقبل');
    }
    final drafts = await db.scalarInt(
      "SELECT COUNT(*) FROM invoices WHERE status='draft' AND date<=?",
      [through],
    );
    if (drafts > 0) {
      throw AppException(
        'توجد $drafts فواتير مسودة حتى $through؛ رحّلها أو احذفها أولاً',
      );
    }
    final unbalanced = await db.scalarInt(
      'SELECT COUNT(*) FROM (SELECT entry_id FROM journal_lines GROUP BY entry_id HAVING SUM(debit_base)<>SUM(credit_base))',
    );
    if (unbalanced > 0) {
      throw AppException(
        'يوجد $unbalanced قيود غير متوازنة؛ شغّل فحص سلامة النظام',
      );
    }
    // hard stops: books that do not agree with their own sub-ledgers
    final stock = await db.scalarInt(
      'SELECT COALESCE(SUM(value_base),0) FROM stock_balances',
    );
    final ledger =
        (await db.q1(
              "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1100'",
            ))!['b']
            as int;
    if (stock != ledger) {
      throw AppException(
        'قيمة المخزون لا تطابق الحساب 1100؛ شغّل فحص سلامة النظام قبل الإغلاق',
      );
    }
    // today: open layer quantity must equal max(0, -stock) for every product
    final badLayers = await db.scalarInt("""SELECT COUNT(*) FROM products p
         LEFT JOIN stock_balances b ON b.product_id=p.id
         LEFT JOIN (SELECT product_id, SUM(remaining_negative_qty) q FROM negative_stock_layers WHERE status IN ('open','partial') GROUP BY product_id) x ON x.product_id=p.id
         WHERE COALESCE(x.q,0) <> MAX(0,-COALESCE(b.qty,0))""");
    if (badLayers > 0) {
      throw AppException(
        'كميات الطبقات السالبة لا تطابق الأرصدة السالبة في $badLayers مادة؛ شغّل فحص سلامة النظام',
      );
    }
    final badThen = await layerMismatchAsOf(through);
    if (badThen.isNotEmpty) {
      throw AppException(
        'تعذر إثبات المخزون السالب بتاريخ $through للمواد: ${badThen.join('، ')}',
      );
    }
    // stock value and GRNI as of the closing date must match the ledger
    Future<int> ledgerAsOf(String code) async =>
        (await db.q1(
              'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND e.date<=?',
              [code, through],
            ))!['b']
            as int;
    final stockThen = await db.scalarInt(
      'SELECT COALESCE(SUM(value_base),0) FROM inventory_movements WHERE date<=?',
      [through],
    );
    if (stockThen != await ledgerAsOf('1100')) {
      throw AppException(
        'قيمة المخزون بتاريخ $through لا تطابق الحساب 1100؛ شغّل فحص سلامة النظام',
      );
    }
    final grniLedger = -await ledgerAsOf('2150');
    final unbilled = await db.scalarInt(
      'SELECT COALESCE(SUM(v),0) FROM ($_receiptsAsOf)',
      List.filled(5, through),
    );
    if (grniLedger != unbilled) {
      throw AppException(
        'الاستلامات غير المفوترة (${Fx.money(unbilled)}) لا تطابق الحساب 2150 (${Fx.money(grniLedger)}) حتى $through؛ شغّل فحص سلامة النظام',
      );
    }
    final o = await openBalances(through);
    if ((o.negProducts > 0 || o.unbilled > 0) && !acknowledgeOpen) {
      throw OpenBalancesException(
        'توجد أرصدة مفتوحة حتى $through: ${o.negProducts} مادة بالسالب '
        '(كمية ${Fx.qty(o.negQty)}، تكلفة مؤقتة ${Fx.money(o.negCost)}) و'
        '${o.unbilled} استلامات غير مفوترة (${Fx.money(o.unbilledValue)}). '
        'أكّد صراحةً أنها صحيحة ومبررة لإتمام الإغلاق.',
      );
    }
    await setSetting('closed_through', through);
    await audit(
      'close_period',
      'settings',
      through,
      newData: {
        'acknowledged_open': acknowledgeOpen,
        'neg_products': o.negProducts,
        'unbilled_receipts': o.unbilled,
      },
    );
  });

  Future<void> checkPeriodOpen(String date) async {
    final closed = await setting('closed_through');
    if (closed.isNotEmpty && date.compareTo(closed) <= 0) {
      throw AppException(
        'الفترة المالية مغلقة حتى $closed ولا يمكن الترحيل بتاريخ $date',
      );
    }
  }

  /// A cancellation is dated the day it is made, so earlier reports keep what
  /// was true then; never earlier than the document itself. Dating a correction
  /// on the original day is asked for explicitly by the caller.
  Future<String> reversalDate(String source, int id) async {
    final r = await db.q1(
      "SELECT COALESCE((SELECT date FROM journal_entries WHERE source_type=? AND source_id=? AND kind='orig'),"
      '(SELECT MIN(date) FROM inventory_movements WHERE source_type=? AND source_id=?)) d',
      [source, id, source, id],
    );
    final date = r?['d'] as String?;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    return date != null && date.compareTo(today) > 0 ? date : today;
  }

  /// Set while a closing books or takes back its own adjustment.
  bool closingWork = false;

  /// The last day [cashboxId] was counted and closed, unless the policy lets
  /// such days be changed.
  Future<String?> closedDay(int cashboxId) async {
    if (closingWork || await setting('allow_closed_day', '0') == '1') {
      return null;
    }
    final r = await db.q1(
      "SELECT MAX(date) d FROM cash_closings WHERE cashbox_id=? AND status='active'",
      [cashboxId],
    );
    return r?['d'] as String?;
  }

  Future<void> _guardClosedDay(Iterable<int> boxes, String date) async {
    for (final id in boxes.toSet()) {
      final closed = await closedDay(id);
      if (closed != null && date.compareTo(closed) <= 0) {
        await _closedDayRefusal(id, closed);
      }
    }
  }

  Future<Never> _closedDayRefusal(int cashboxId, String closed) async {
    final b = await db.q1('SELECT name FROM cashboxes WHERE id=?', [cashboxId]);
    throw AppException(
      'الصندوق ${b!['name']} مغلق حتى $closed. ألغِ الإغلاق، أو سجّل بتاريخ بعده، أو اسمح بذلك من «السياسات».',
    );
  }

  Future<void> audit(
    String action,
    String entity,
    Object? id, {
    Object? oldData,
    Object? newData,
  }) async {
    await _validateSession();
    await db.ins(
      'INSERT INTO audit_logs(ts,user_id,act,entity,entity_id,old_data,new_data) VALUES(?,?,?,?,?,?,?)',
      [
        DateTime.now().toIso8601String(),
        userId,
        action,
        entity,
        id?.toString(),
        oldData == null ? null : jsonEncode(oldData),
        newData == null ? null : jsonEncode(newData),
      ],
    );
    await setSetting('last_change_at', DateTime.now().toIso8601String());
  }

  static int _toBase(int orig, int rate) => Fx.toBase(orig, rate);

  static const _sourceTables = {
    'invoice': 'invoices',
    'voucher': 'vouchers',
    'payroll': 'payroll_entries',
    'rental': 'equipment_rentals',
    'equip_exp': 'equipment_expenses',
    'custody': 'custody_txns',
    'stock_count': 'stock_counts',
  };

  /// Structural checks on every journal line before anything is written.
  Future<void> _validateLines(List<JLine> lines) async {
    final base = await baseCurrency();
    final curs = <String, bool>{};
    for (final l in lines) {
      if (l.amount < 0 || (l.baseOverride ?? 0) < 0) {
        throw AppException('مبلغ سالب غير مسموح في القيد');
      }
      if (l.rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
      if (curs[l.currency] == null) {
        final c = await db.q1('SELECT active FROM currencies WHERE code=?', [
          l.currency,
        ]);
        if (c == null || c['active'] != 1) {
          throw AppException('عملة غير موجودة أو موقوفة: ${l.currency}');
        }
        curs[l.currency] = true;
      }
      if (l.currency == base && l.baseOverride == null && l.rate != Fx.rScale) {
        throw AppException('سعر صرف العملة المحاسبية ($base) يجب أن يساوي 1');
      }
      await accountId(l.code);
      if (l.cashboxId != null) {
        final b = await db.q1(
          'SELECT currency_code FROM cashboxes WHERE id=?',
          [l.cashboxId],
        );
        if (b == null) throw AppException('صندوق غير موجود');
        if (b['currency_code'] != l.currency) {
          throw AppException('عملة الصندوق لا تطابق عملة الحركة');
        }
      }
      if (l.contactId != null &&
          await db.q1('SELECT 1 FROM contacts WHERE id=?', [l.contactId]) ==
              null) {
        throw AppException('الطرف المرتبط بالقيد غير موجود');
      }
      if (l.employeeId != null &&
          await db.q1('SELECT 1 FROM employees WHERE id=?', [l.employeeId]) ==
              null) {
        throw AppException('العامل المرتبط بالقيد غير موجود');
      }
      if (l.equipmentId != null &&
          await db.q1('SELECT 1 FROM equipment WHERE id=?', [l.equipmentId]) ==
              null) {
        throw AppException('الآلية المرتبطة بالقيد غير موجودة');
      }
    }
  }

  /// Post a balanced double-entry journal for a source document.
  /// Must run inside the caller's transaction. Throws if unbalanced or duplicated.
  Future<int> post({
    required String date,
    required String sourceType,
    required int sourceId,
    required String description,
    required List<JLine> lines,
    bool checkPeriod = true,
  }) async {
    await _validateSession();
    if (checkPeriod) await checkPeriodOpen(date);
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date)) {
      throw AppException('تاريخ غير صالح: $date');
    }
    if (checkPeriod &&
        date.compareTo(DateTime.now().toIso8601String().substring(0, 10)) > 0 &&
        await setting('allow_future_dates', '1') != '1') {
      throw AppException(
        'التسجيل بتاريخ لاحق لليوم ($date) ممنوع من «السياسات»',
      );
    }
    final table = _sourceTables[sourceType];
    if (table != null &&
        await db.q1('SELECT 1 FROM $table WHERE id=?', [sourceId]) == null) {
      throw AppException('المستند المصدر غير موجود ($sourceType/$sourceId)');
    }
    await _validateLines(lines);
    final groups = await accountGroups(db);
    if (lines.any((l) => groups.contains(l.code))) {
      throw AppException('لا يُرحَّل إلى حساب تجميعي');
    }
    final dup = await db.q1(
      "SELECT id FROM journal_entries WHERE source_type=? AND source_id=? AND kind='orig'",
      [sourceType, sourceId],
    );
    if (dup != null)
      throw AppException(
        'تم ترحيل هذا المستند محاسبياً مسبقاً ($sourceType/$sourceId)',
      );
    await _guardForeignBackdate(lines, date);
    // an edit is judged by what it leaves in the box, in assertCash
    if (!_rewriting) {
      await _guardClosedDay([
        for (final l in lines)
          if (l.code == '1010' && l.cashboxId != null) l.cashboxId!,
      ], date);
    }
    await _guardCashOut(lines, date);
    var dr = 0, cr = 0;
    final rows = <(JLine, int)>[];
    // Foreign cash leaves the box at its CARRYING value; the difference to the
    // value of the other side of the entry is an exchange gain/loss (5500).
    final baseCur = await baseCurrency();
    final netting = await _netting(lines, baseCur);
    final pend = <int, (int, int)>{}; // cashbox -> (orig, base) already leaving
    final carried = <JLine, int>{};
    var fxDiff = 0;
    for (final l in lines) {
      if (l.isDebit ||
          l.code != '1010' ||
          l.cashboxId == null ||
          l.currency == baseCur ||
          l.baseOverride != null ||
          l.amount <= 0) {
        continue;
      }
      final pd = pend[l.cashboxId] ?? (0, 0);
      final b = await cashBookValue(
        l.cashboxId!,
        l.currency,
        l.amount,
        date,
        pendingOrig: pd.$1,
        pendingBase: pd.$2,
      );
      if (b == null) continue;
      carried[l] = b;
      pend[l.cashboxId!] = (pd.$1 + l.amount, pd.$2 + b);
      fxDiff += b - _toBase(l.amount, l.rate);
    }
    final ordered = [...lines, ...netting];
    if (fxDiff != 0) {
      ordered.add(
        fxDiff > 0
            ? JLine.dr('5500', 0, currency: baseCur, baseOverride: fxDiff)
            : JLine.cr('5500', 0, currency: baseCur, baseOverride: -fxDiff),
      );
    }
    for (final l in ordered) {
      if (l.amount == 0 && (l.baseOverride ?? 0) == 0) continue;
      final base = carried[l] ?? l.baseOverride ?? _toBase(l.amount, l.rate);
      if (l.isDebit) {
        dr += base;
      } else {
        cr += base;
      }
      rows.add((l, base));
    }
    if (dr != cr) throw AppException('القيد غير متوازن: مدين $dr دائن $cr');
    if (rows.isEmpty) throw AppException('قيد فارغ');
    final no = await nextNumber('entry', fiscalYear(date));
    final eid = await db.ins(
      'INSERT INTO journal_entries(entry_no,date,source_type,source_id,description,created_by,ts) VALUES(?,?,?,?,?,?,?)',
      [
        no,
        date,
        sourceType,
        sourceId,
        description,
        userId,
        DateTime.now().toIso8601String(),
      ],
    );
    for (final (l, base) in rows) {
      await db.ins(
        'INSERT INTO journal_lines(entry_id,account_id,debit_base,credit_base,currency_code,debit_orig,credit_orig,rate,contact_id,cashbox_id,employee_id,equipment_id,memo) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)',
        [
          eid,
          await accountId(l.code),
          l.isDebit ? base : 0,
          l.isDebit ? 0 : base,
          l.currency,
          l.isDebit ? l.amount : 0,
          l.isDebit ? 0 : l.amount,
          l.rate,
          l.contactId,
          l.cashboxId,
          l.employeeId,
          l.equipmentId,
          l.memo,
        ],
      );
    }
    return eid;
  }

  /// A new debt that eats a credit balance (an overpayment or a payment in
  /// advance) closes that part at the rate the money was taken at; what the two
  /// rates differ by is an exchange difference, booked in the same entry.
  Future<List<JLine>> _netting(List<JLine> lines, String base) async {
    const debitNormal = {'1200': true, '2100': false, '2200': false};
    final out = <JLine>[];
    final seen = <(String, int, String)>{};
    for (final l in lines) {
      final side = debitNormal[l.code];
      final who = l.code == '2200' ? l.employeeId : l.contactId;
      if (side == null || who == null || l.currency == base) continue;
      if (l.isDebit != side || !seen.add((l.code, who, l.currency))) continue;
      var added = 0, addedBase = 0;
      for (final x in lines) {
        if (x.code != l.code || x.currency != l.currency) continue;
        if ((x.code == '2200' ? x.employeeId : x.contactId) != who) continue;
        final sign = x.isDebit == side ? 1 : -1;
        added += sign * x.amount;
        addedBase += sign * (x.baseOverride ?? _toBase(x.amount, x.rate));
      }
      final col = l.code == '2200' ? 'employee_id' : 'contact_id';
      final r = await db.q1(
        'SELECT COALESCE(SUM(debit_orig-credit_orig),0) o, COALESCE(SUM(debit_base-credit_base),0) b FROM journal_lines WHERE account_id=? AND $col=? AND currency_code=?',
        [await accountId(l.code), who, l.currency],
      );
      // seen from the side the account normally stands on
      final held = (side ? 1 : -1) * (r!['o'] as int);
      final heldBase = (side ? 1 : -1) * (r['b'] as int);
      if (held >= 0 || added <= 0) continue;
      final left = held + added;
      final leftBase = left == 0
          ? 0
          : left < 0
          ? Fx.mulDiv(heldBase, left, held)
          : Fx.mulDiv(addedBase, left, added);
      final diff = leftBase - (heldBase + addedBase);
      if (diff == 0) continue;
      final onDebit = (diff > 0) == side;
      JLine line(
        String code,
        bool debit,
        String cur, {
        int? contactId,
        int? employeeId,
      }) => debit
          ? JLine.dr(
              code,
              0,
              currency: cur,
              baseOverride: diff.abs(),
              contactId: contactId,
              employeeId: employeeId,
            )
          : JLine.cr(
              code,
              0,
              currency: cur,
              baseOverride: diff.abs(),
              contactId: contactId,
              employeeId: employeeId,
            );
      out.add(
        line(
          l.code,
          onDebit,
          l.currency,
          contactId: l.contactId,
          employeeId: l.employeeId,
        ),
      );
      out.add(line('5500', !onDebit, base));
    }
    return out;
  }

  /// Negative STOCK is a business decision, negative CASH is not: money that is
  /// not in the box cannot be paid out. Every credit on 1010 (also those that
  /// carry an explicit base override, such as transfers) must find an active
  /// box of the same currency with enough balance both at the entry date and
  /// overall (a back-dated payment must not overdraw later balances).
  /// Off by default, the center's choice: recording a payment comes first, so
  /// a box may go below zero and a debt may be over-paid. Switched on, the
  /// books refuse both.
  Future<bool> strictLimits() async =>
      await setting('strict_limits', '0') == '1';

  Future<void> _guardCashOut(List<JLine> lines, String date) async {
    final strict = await strictLimits();
    final need = <int, int>{}; // cashbox -> amount leaving (orig)
    final cur = <int, String>{};
    for (final l in lines) {
      if (l.isDebit || l.code != '1010' || l.amount <= 0) continue;
      final cb = l.cashboxId;
      if (cb == null) continue;
      need[cb] = (need[cb] ?? 0) + l.amount;
      cur[cb] = l.currency;
    }
    for (final e in need.entries) {
      final b = await db.q1(
        'SELECT name,currency_code,active FROM cashboxes WHERE id=?',
        [e.key],
      );
      if (b == null) throw AppException('الصندوق غير موجود');
      if (b['active'] != 1) {
        throw AppException('الصندوق ${b['name']} غير مفعّل');
      }
      if (b['currency_code'] != cur[e.key]) {
        throw AppException('عملة الصندوق ${b['name']} لا تطابق عملة العملية');
      }
      if (!strict || _rewriting) continue;
      final h = await cashAvailable(e.key, cur[e.key]!, date);
      if (e.value > h) {
        throw AppException(
          'رصيد الصندوق ${b['name']} لا يكفي: المتوفر ${Fx.money(h < 0 ? 0 : h)} ${cur[e.key]} والمطلوب ${Fx.money(e.value)}. يمكنك السماح بذلك من «السياسات».',
        );
      }
    }
  }

  /// What can leave the box on [date]: the lowest running balance, entry by
  /// entry (date, then posting order), from the point a new entry of that date
  /// would take. A back-dated payment must not overdraw anything after it.
  Future<int> cashAvailable(int cashboxId, String cur, String date) async {
    final rows = await db.q(
      'SELECT e.date d, SUM(l.debit_orig-l.credit_orig) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.cashbox_id=? AND l.currency_code=? GROUP BY e.id ORDER BY e.date, e.id',
      [await accountId('1010'), cashboxId, cur],
    );
    var run = 0, asOf = 0;
    int? later;
    for (final r in rows) {
      run += r['v'] as int;
      if ((r['d'] as String).compareTo(date) <= 0) {
        asOf = run;
      } else if (later == null || run < later) {
        later = run;
      }
    }
    return later == null || asOf < later ? asOf : later;
  }

  /// The lowest point each box ever reaches and where it ends; taken before a
  /// change so that [assertCash] judges the change and not what was there.
  Future<Map<int, (int, int, int?)>> cashLows(Iterable<int> cashboxIds) async => {
    for (final id in cashboxIds.toSet())
      id: await () async {
        final cur =
            (await db.q1('SELECT currency_code FROM cashboxes WHERE id=?', [
                  id,
                ]))!['currency_code']
                as String;
        final closed = await closedDay(id);
        return (
          await cashAvailable(id, cur, '0000-00-00'),
          await cashAvailable(id, cur, '9999-99-99'),
          closed == null ? null : await cashboxBalance(id, asOf: closed),
        );
      }(),
  };

  /// While a document is taken out and posted again, its own payment is judged
  /// once, at the end, by [assertCash].
  Future<T> rewriting<T>(Future<T> Function() act) async {
    final was = _rewriting;
    _rewriting = true;
    try {
      return await act();
    } finally {
      _rewriting = was;
    }
  }

  bool _rewriting = false;
  bool get isRewriting => _rewriting;

  /// With limits on, a change may not take a box below zero, nor deeper than
  /// it already was ([before]).
  Future<void> assertCash(
    Iterable<int> cashboxIds, [
    Map<int, (int, int, int?)> before = const {},
  ]) async {
    final now = await cashLows(cashboxIds);
    for (final e in now.entries) {
      final was = before[e.key]?.$3;
      if (was != null && e.value.$3 != was) {
        await _closedDayRefusal(e.key, (await closedDay(e.key))!);
      }
    }
    if (!await strictLimits()) return;
    for (final e in now.entries) {
      final (low, end, _) = e.value;
      final (wasLow, wasEnd, _) = before[e.key] ?? (0, 0, null);
      if ((low < 0 && low < wasLow) || (end < 0 && end < wasEnd)) {
        final b = await db.q1('SELECT name FROM cashboxes WHERE id=?', [e.key]);
        throw AppException(
          'العملية تجعل رصيد الصندوق ${b!['name']} سالباً (${Fx.money(low < end ? low : end)}). يمكنك السماح بذلك من «السياسات».',
        );
      }
    }
  }

  /// A movement of foreign cash dated before later payments would change the
  /// cost those payments were already booked at.
  Future<void> _guardForeignBackdate(List<JLine> lines, String date) async {
    // without limits a forgotten payment is entered on its own date; later
    // payments keep the exchange cost they were booked at
    if (!await strictLimits()) return;
    final base = await baseCurrency();
    final boxes = {
      for (final l in lines)
        if (l.code == '1010' && l.cashboxId != null && l.currency != base)
          l.cashboxId!,
    };
    for (final cb in boxes) {
      final later = await db.scalarInt(
        "SELECT COUNT(*) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.cashbox_id=? AND l.credit_orig>0 AND e.date>? AND NOT EXISTS(SELECT 1 FROM journal_entries x WHERE x.source_type=e.source_type AND x.source_id=e.source_id AND x.kind='reversal')",
        [await accountId('1010'), cb, date],
      );
      if (later > 0) {
        throw AppException(
          'لا يمكن تسجيل حركة عملة أجنبية بتاريخ سابق لحركات صرف لاحقة من الصندوق؛ سجّلها بتاريخ حالي',
        );
      }
    }
  }

  /// Checks BEFORE mirroring [entryId]: the cash it brought in must still be
  /// there, and (foreign cash) no later payment may depend on its cost.
  Future<void> _guardReversal(int entryId, String date, bool checkCash) async {
    if (!await strictLimits()) return;
    final base = await baseCurrency();
    final cash = await db.q(
      'SELECT cashbox_id cb, currency_code cur, SUM(debit_orig-credit_orig) v FROM journal_lines WHERE entry_id=? AND account_id=? AND cashbox_id IS NOT NULL GROUP BY cashbox_id, currency_code',
      [entryId, await accountId('1010')],
    );
    for (final c in cash) {
      final cb = c['cb'] as int, v = c['v'] as int;
      if (v <= 0) continue;
      final name = (await db.q1('SELECT name FROM cashboxes WHERE id=?', [
        cb,
      ]))!['name'];
      if (c['cur'] != base) {
        final used = await db.scalarInt(
          "SELECT COUNT(*) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.cashbox_id=? AND l.credit_orig>0 AND e.id>? AND e.kind='orig' AND NOT EXISTS(SELECT 1 FROM journal_entries x WHERE x.source_type=e.source_type AND x.source_id=e.source_id AND x.kind='reversal')",
          [await accountId('1010'), cb, entryId],
        );
        if (used > 0) {
          throw AppException(
            'لا يمكن الإلغاء: صُرف من الصندوق $name بعد هذه العملية واعتمد على تكلفتها. استخدم مستند تصحيح.',
          );
        }
      }
      if (checkCash && v > await cashAvailable(cb, c['cur'] as String, date)) {
        throw AppException(
          'لا يمكن الإلغاء: المبلغ لم يعد متوفراً في الصندوق $name. استخدم مستند تصحيح مالي.',
        );
      }
    }
  }

  /// Reverse a posted source document's entry (mirror lines, kind='reversal').
  Future<void> reverse(
    String sourceType,
    int sourceId,
    String date,
    String why, {
    bool checkCash = true,
  }) async {
    await checkPeriodOpen(date);
    final e = await db.q1(
      "SELECT * FROM journal_entries WHERE source_type=? AND source_id=? AND kind='orig'",
      [sourceType, sourceId],
    );
    if (e == null) return;
    final done = await db.q1(
      "SELECT id FROM journal_entries WHERE source_type=? AND source_id=? AND kind='reversal'",
      [sourceType, sourceId],
    );
    if (done != null) throw AppException('المستند معكوس مسبقاً');
    await _guardReversal(e['id'] as int, date, checkCash);
    if (!_rewriting) {
      await _guardClosedDay([
        for (final r in await db.q(
          'SELECT DISTINCT cashbox_id c FROM journal_lines WHERE entry_id=? AND account_id=? AND cashbox_id IS NOT NULL',
          [e['id'], await accountId('1010')],
        ))
          r['c'] as int,
      ], date);
    }
    final no = await nextNumber('entry', fiscalYear(date));
    final eid = await db.ins(
      "INSERT INTO journal_entries(entry_no,date,source_type,source_id,kind,description,created_by,ts) VALUES(?,?,?,?,'reversal',?,?,?)",
      [
        no,
        date,
        sourceType,
        sourceId,
        'عكس: $why',
        userId,
        DateTime.now().toIso8601String(),
      ],
    );
    await db.upd(
      'INSERT INTO journal_lines(entry_id,account_id,debit_base,credit_base,currency_code,debit_orig,credit_orig,rate,contact_id,cashbox_id,employee_id,equipment_id,memo) '
      'SELECT ?,account_id,credit_base,debit_base,currency_code,credit_orig,debit_orig,rate,contact_id,cashbox_id,employee_id,equipment_id,memo FROM journal_lines WHERE entry_id=?',
      [eid, e['id']],
    );
  }

  /// Carrying (book) value in base currency of [amt] leaving a foreign cash
  /// box, from the box's own ledger up to [asOf]. Null when the box does not
  /// hold that much (negative cash falls back to the document rate).
  Future<int?> cashBookValue(
    int cashboxId,
    String cur,
    int amt,
    String asOf, {
    int pendingOrig = 0,
    int pendingBase = 0,
  }) async {
    final r = await db.q1(
      'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) o, COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.cashbox_id=? AND l.currency_code=? AND e.date<=?',
      [await accountId('1010'), cashboxId, cur, asOf],
    );
    final held = (r!['o'] as int) - pendingOrig;
    final heldBase = (r['b'] as int) - pendingBase;
    if (held <= 0 || amt > held) return null;
    return amt == held ? heldBase : Fx.mulDiv(amt, heldBase, held);
  }

  /// Base-currency carrying value of settling [amt] (original currency) of a
  /// party's open balance. [debitNormal] = the account normally holds a debit
  /// balance (1200 receivables, 1300 advances) vs credit (2100, 2200).
  /// The direction of the balance matters: settling a debt that does not exist
  /// (or going past it) is refused instead of silently using abs().
  Future<int> carry({
    required String account,
    int? contactId,
    int? employeeId,
    required String cur,
    required int amt,
    required bool debitNormal,
    String what = 'الرصيد',
    int? cashboxId,
    String? asOf,
    int? excessBase,
    bool overpay = false,
  }) async {
    final col = cashboxId != null
        ? 'cashbox_id'
        : (employeeId != null ? 'employee_id' : 'contact_id');
    // Carrying value is measured up to the document date, never from the future.
    // A cancelled document and its reversal never happened.
    Future<DRow> upTo(String? date) async => (await db.q1(
      'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) o, COALESCE(SUM(l.debit_base-l.credit_base),0) b FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.$col=? AND l.currency_code=? AND (? IS NULL OR e.date<=?) '
      "AND e.kind<>'reversal' AND NOT EXISTS(SELECT 1 FROM journal_entries x WHERE x.source_type=e.source_type AND x.source_id=e.source_id AND x.kind='reversal')",
      [
        await accountId(account),
        cashboxId ?? employeeId ?? contactId,
        cur,
        date,
        date,
      ],
    ))!;
    var r = await upTo(asOf);
    final sign = debitNormal ? 1 : -1;
    // what a later document already settled cannot be settled again
    if (asOf != null) {
      final now = await upTo(null);
      if (sign * (now['o'] as int) < sign * (r['o'] as int)) r = now;
    }
    final held = sign * (r['o'] as int);
    final heldBase = sign * (r['b'] as int);
    // what exceeds the debt is carried at the value of the money itself
    // ([excessBase] is that value for the whole of [amt]) and stays as credit
    if (excessBase != null && amt > held && (overpay || !await strictLimits())) {
      if (held <= 0) return excessBase;
      return heldBase + Fx.mulDiv(excessBase, amt - held, amt);
    }
    if (held <= 0) {
      throw AppException('لا يوجد $what مستحق بعملة $cur للتسديد');
    }
    if (amt > held) {
      throw AppException(
        'المبلغ يتجاوز $what المستحق (${Fx.money(held)} $cur)',
      );
    }
    return amt == held ? heldBase : Fx.mulDiv(amt, heldBase, held);
  }

  /// Balance (debit-credit) in original currency for an account/party/box.
  Future<int> partyBalance(
    String accountCode,
    int contactId,
    String currency,
  ) async {
    final r = await db.q1(
      'SELECT COALESCE(SUM(debit_orig-credit_orig),0) b FROM journal_lines WHERE account_id=? AND contact_id=? AND currency_code=?',
      [await accountId(accountCode), contactId, currency],
    );
    return r!['b'] as int;
  }

  Future<int> cashboxBalance(int cashboxId, {String? asOf}) async {
    final r = await db.q1(
      'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) b FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.cashbox_id=? AND (? IS NULL OR e.date<=?)',
      [cashboxId, asOf, asOf],
    );
    return r!['b'] as int;
  }

  /// Internal trial balance (base currency). Total debit must equal total credit.
  /// Trial balance with opening balance, period movement and closing balance
  /// (base currency). Accounts that only carry a balance from before [from]
  /// still appear. `debit`/`credit` = period movement.
  Future<List<DRow>> trialBalance({String? from, String? to}) async {
    final rows = await db.q(
      'SELECT a.code, a.name, a.type, '
      'COALESCE(SUM(CASE WHEN ? IS NOT NULL AND e.date<? THEN l.debit_base-l.credit_base ELSE 0 END),0) opening, '
      'COALESCE(SUM(CASE WHEN (? IS NULL OR e.date>=?) AND (? IS NULL OR e.date<=?) THEN l.debit_base ELSE 0 END),0) debit, '
      'COALESCE(SUM(CASE WHEN (? IS NULL OR e.date>=?) AND (? IS NULL OR e.date<=?) THEN l.credit_base ELSE 0 END),0) credit '
      'FROM accounts a LEFT JOIN journal_lines l ON l.account_id=a.id '
      'LEFT JOIN journal_entries e ON e.id=l.entry_id '
      'GROUP BY a.id ORDER BY a.code',
      [from, from, from, from, to, to, from, from, to, to],
    );
    final out = <DRow>[];
    for (final r in rows) {
      final open = r['opening'] as int;
      final dr = r['debit'] as int, cr = r['credit'] as int;
      if (open == 0 && dr == 0 && cr == 0) continue;
      final close = open + dr - cr;
      out.add({
        ...r,
        'opening_debit': open > 0 ? open : 0,
        'opening_credit': open < 0 ? -open : 0,
        'closing_debit': close > 0 ? close : 0,
        'closing_credit': close < 0 ? -close : 0,
      });
    }
    return out;
  }
}
