import '../database/app_database.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';

/// Read-only financial reconciliation. It never creates or fixes entries:
/// it only reports differences and their source documents.
class IntegrityService {
  IntegrityService(this.db, this.acc, this.inv);
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;

  Future<List<({String title, bool ok, List<String> details})>> run() async {
    final out = <({String title, bool ok, List<String> details})>[];
    void add(String t, List<String> bad) =>
        out.add((title: t, ok: bad.isEmpty, details: bad.take(12).toList()));
    String m(int v) => (v / 10000).toStringAsFixed(2);

    // 1. every entry balanced
    final unbal = await db.q(
      'SELECT e.id,e.source_type,e.source_id FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id GROUP BY e.id HAVING SUM(l.debit_base)<>SUM(l.credit_base)',
    );
    add('توازن كل قيد منفرد', [
      for (final r in unbal)
        'قيد ${r['id']} (${r['source_type']}/${r['source_id']})',
    ]);
    // 2. trial balance
    final tb = await acc.trialBalance();
    final d = tb.fold<int>(0, (a, r) => a + (r['debit'] as int));
    final c = tb.fold<int>(0, (a, r) => a + (r['credit'] as int));
    add('توازن ميزان المراجعة', d == c ? [] : ['مدين ${m(d)} ≠ دائن ${m(c)}']);
    // 3. movements vs cache
    final vb = await inv.verifyBalances();
    add('حركات المخزون مقابل الرصيد المخزن', [
      for (final r in vb)
        '${r['name']}: مخزن ${r['cached_qty']}/${r['cached_value']} ≠ سجل ${r['ledger_qty']}/${r['ledger_value']}',
    ]);
    // 4. stock value vs account 1100
    final sv = await db.scalarInt(
      'SELECT COALESCE(SUM(value_base),0) FROM stock_balances',
    );
    final a1100 = await db.scalarInt(
      "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1100'",
    );
    add(
      'قيمة المخزون مقابل حساب 1100',
      sv == a1100 ? [] : ['المخزون ${m(sv)} ≠ الحساب ${m(a1100)}'],
    );
    // 5. negative quantities vs open layers; sign rules
    final neg = await db.q(
      "SELECT p.name,b.qty,b.value_base,COALESCE((SELECT SUM(remaining_negative_qty) FROM negative_stock_layers WHERE product_id=b.product_id AND status IN ('open','partial')),0) lq,COALESCE((SELECT SUM(remaining_provisional_cost) FROM negative_stock_layers WHERE product_id=b.product_id AND status IN ('open','partial')),0) lc FROM stock_balances b JOIN products p ON p.id=b.product_id",
    );
    final bad5 = <String>[];
    for (final r in neg) {
      final q = r['qty'] as int, v = r['value_base'] as int;
      if (q > 0 && v < 0) bad5.add('${r['name']}: كمية موجبة بقيمة سالبة');
      if (q == 0 && v != 0) bad5.add('${r['name']}: كمية صفرية بقيمة ${m(v)}');
      if (q < 0 && (-q != r['lq'] || -v != r['lc'])) {
        bad5.add('${r['name']}: رصيد سالب لا يطابق الطبقات المفتوحة');
      }
      if (q >= 0 && (r['lq'] as int) > 0)
        bad5.add('${r['name']}: طبقات سالبة مفتوحة مع رصيد غير سالب');
    }
    add('الكميات السالبة مقابل الطبقات المفتوحة', bad5);
    // 6. settlements vs journal
    final bad6 = await db.q(
      'SELECT s.id FROM negative_stock_settlements s WHERE s.cost_diff<>0 AND s.journal_entry_id IS NULL',
    );
    final over = await db.q(
      "SELECT id FROM negative_stock_layers WHERE remaining_negative_qty>original_negative_qty OR (SELECT COALESCE(SUM(qty),0) FROM negative_stock_settlements WHERE layer_id=negative_stock_layers.id)>original_negative_qty",
    );
    add('تسويات السالب مقابل القيود', [
      for (final r in bad6) 'تسوية ${r['id']} بلا قيد',
      for (final r in over) 'طبقة ${r['id']} تجاوزت كميتها الأصلية',
    ]);
    // 7. cashboxes: no residual base value with zero original balance. A box
    // below zero is a fault only when the center refuses it.
    final strict = await acc.strictLimits();
    final cb = await db.q(
      'SELECT c.name,SUM(l.debit_orig-l.credit_orig) o,SUM(l.debit_base-l.credit_base) b FROM cashboxes c JOIN journal_lines l ON l.cashbox_id=c.id GROUP BY c.id HAVING (o=0 AND b<>0) OR (o<0 AND ?)',
      [strict ? 1 : 0],
    );
    add('الصناديق (لا رصيد سالب ولا قيمة دفترية دون رصيد)', [
      for (final r in cb)
        '${r['name']}: أصلي ${m(r['o'] as int)} / محاسبي ${m(r['b'] as int)}',
    ]);
    // 8-12. party sub-ledgers: original balance zero but carrying base left
    for (final x in [
      ('1200', 'contact_id', 'ذمم الزبائن'),
      ('2100', 'contact_id', 'ذمم الموردين'),
      ('1300', 'employee_id', 'سلف العمال'),
      ('2200', 'employee_id', 'مستحقات الأجور'),
      ('1310', 'employee_id', 'العهد'),
    ]) {
      final rows = await db.q(
        'SELECT l.${x.$2} k,l.currency_code cur,SUM(l.debit_orig-l.credit_orig) o,SUM(l.debit_base-l.credit_base) b FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=? GROUP BY l.${x.$2},l.currency_code HAVING o=0 AND b<>0',
        [x.$1],
      );
      add(x.$3, [
        for (final r in rows)
          'الطرف ${r['k']} (${r['cur']}): رصيد أصلي صفر وقيمة محاسبية ${m(r['b'] as int)}',
      ]);
    }
    // 13. posted documents without entries
    final orphans = await db.q(
      "SELECT v.doc_type,v.fiscal_year,v.number FROM invoices v WHERE v.status='posted' AND NOT EXISTS (SELECT 1 FROM journal_entries e WHERE e.source_type='invoice' AND e.source_id=v.id AND e.kind='orig')",
    );
    final orphanV = await db.q(
      "SELECT v.voucher_type,v.fiscal_year,v.number FROM vouchers v WHERE v.status='posted' AND NOT EXISTS (SELECT 1 FROM journal_entries e WHERE e.source_type='voucher' AND e.source_id=v.id AND e.kind='orig')",
    );
    add('مستندات مرحّلة بلا أثر محاسبي', [
      for (final r in orphans)
        'فاتورة ${r['doc_type']} ${r['fiscal_year']}-${r['number']}',
      for (final r in orphanV)
        'سند ${r['voucher_type']} ${r['fiscal_year']}-${r['number']}',
    ]);
    // 14. duplicate numbers
    final dups = await db.q(
      'SELECT doc_type,fiscal_year,number,COUNT(*) c FROM invoices GROUP BY doc_type,fiscal_year,number HAVING c>1',
    );
    add('مستندات مكررة', [
      for (final r in dups)
        '${r['doc_type']} ${r['fiscal_year']}-${r['number']} ×${r['c']}',
    ]);
    // GRNI (2150) vs receipts still unbilled
    final grni = -await db.scalarInt(
      "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='2150'",
    );
    final unbilled = await db.scalarInt(
      "SELECT COALESCE(SUM(remaining_unbilled_cost),0) FROM goods_receipts WHERE status IN ('unbilled','partial')",
    );
    add(
      'الاستلامات غير المفوترة مقابل حساب GRNI (2150)',
      grni == unbilled
          ? []
          : ['الحساب ${m(grni)} ≠ الاستلامات غير المفوترة ${m(unbilled)}'],
    );
    final overBilled = await db.q(
      'SELECT trip_id,qty_received,qty_invoiced FROM goods_receipts WHERE qty_invoiced>qty_received OR qty_invoiced<0',
    );
    add('كمية مفوترة أكبر من المستلمة', [
      for (final r in overBilled) 'نقلة ${r['trip_id']}',
    ]);
    final dupSettle = await db.q(
      'SELECT layer_id,in_source_type,in_source_id,in_item_id,COUNT(*) c FROM negative_stock_settlements GROUP BY 1,2,3,4 HAVING c>1',
    );
    add('تخصيص تكلفة مكرر لطبقة سالبة', [
      for (final r in dupSettle)
        'طبقة ${r['layer_id']} - ${r['in_source_type']}/${r['in_source_id']}',
    ]);
    final settleJe = await db.q(
      'SELECT s.id FROM negative_stock_settlements s WHERE s.cost_diff<>0 AND (s.journal_entry_id IS NULL OR NOT EXISTS(SELECT 1 FROM journal_entries e WHERE e.id=s.journal_entry_id))',
    );
    add('تسوية تكلفة بلا قيد محاسبي', [
      for (final r in settleJe) 'تسوية ${r['id']}',
    ]);
    final cashBook = await db.q(
      "SELECT c.name,SUM(l.debit_orig-l.credit_orig) o,SUM(l.debit_base-l.credit_base) b FROM journal_lines l JOIN cashboxes c ON c.id=l.cashbox_id JOIN accounts a ON a.id=l.account_id WHERE a.code='1010' GROUP BY l.cashbox_id HAVING o=0 AND b<>0",
    );
    add('قيمة دفترية لصندوق فارغ', [
      for (final r in cashBook) '${r['name']}: ${m(r['b'] as int)}',
    ]);
    final noEntry = await db.q(
      "SELECT 'invoice' k,id,number,fiscal_year FROM invoices WHERE status IN ('posted','cancelled') AND doc_type IN ('sale','purchase','sale_return','purchase_return') AND total>0 AND number>0 AND NOT EXISTS(SELECT 1 FROM journal_entries e WHERE e.source_type='invoice' AND e.source_id=invoices.id AND e.kind='orig') "
      "UNION ALL SELECT 'voucher',id,number,fiscal_year FROM vouchers WHERE status IN ('posted','cancelled') AND amount>0 AND number>0 AND NOT EXISTS(SELECT 1 FROM journal_entries e WHERE e.source_type='voucher' AND e.source_id=vouchers.id AND e.kind='orig')",
    );
    add('مستند مرحّل بلا قيد', [
      for (final r in noEntry) '${r['k']} ${r['fiscal_year']}-${r['number']}',
    ]);
    // 15. foreign keys + sqlite integrity
    final fk = await db.q('PRAGMA foreign_key_check');
    add('سلامة المفاتيح الخارجية', [
      for (final r in fk.take(12)) '${r.values.join(' / ')}',
    ]);
    final ic = await db.q('PRAGMA integrity_check');
    add(
      'سلامة ملف قاعدة البيانات',
      ic.first.values.first == 'ok' ? [] : ['${ic.first.values.first}'],
    );
    // legacy boxes are only reported
    add('أرصدة الصناديق النقدية السالبة', [
      if (strict)
        for (final r in await db.q(
          "SELECT c.name,l.currency_code cur,SUM(l.debit_orig-l.credit_orig) o FROM journal_lines l JOIN cashboxes c ON c.id=l.cashbox_id JOIN accounts a ON a.id=l.account_id WHERE a.code='1010' GROUP BY l.cashbox_id,l.currency_code HAVING o<0",
        ))
          'الصندوق ${r['name']} (${r['cur']}) رصيده سالب',
    ]);
    // billing cost adjustments (net of their reversals) agree with the
    // billing records they came from
    add('تسويات تكلفة الفوترة مقابل سجلات الفوترة', [
      for (final r in await db.q("""SELECT b.invoice_id,
             COALESCE((SELECT SUM(amount) FROM cost_adjustments WHERE source_type='invoice' AND source_id=b.invoice_id),0) adj,
             SUM(CASE WHEN b.status='active' THEN b.cogs_diff ELSE 0 END) rec
           FROM receipt_billings b GROUP BY b.invoice_id
           HAVING adj<>rec"""))
        'فاتورة ${r['invoice_id']}: تسويات ${r['adj']} مقابل ${r['rec']}',
    ]);
    // a trip cannot be billed (and its freight charged) beyond what it carried
    add('تحميل أجرة أو كمية نقلة أكثر من مرة', [
      for (final r in await db.q(
        "SELECT a.trip_id,SUM(a.qty) q FROM trip_allocations a JOIN invoices v ON v.id=a.invoice_id JOIN equipment_trips t ON t.id=a.trip_id WHERE v.status<>'cancelled' GROUP BY a.trip_id HAVING q>MAX(t.qty_actual)",
      ))
        'نقلة ${r['trip_id']}',
    ]);
    add('تسوية تكلفة بلا مستند مصدر', [
      for (final r in await db.q(
        "SELECT c.id FROM cost_adjustments c WHERE (c.source_type='neg_settle' AND NOT EXISTS(SELECT 1 FROM negative_stock_settlements s WHERE s.id=c.source_id)) OR (c.source_type='invoice' AND NOT EXISTS(SELECT 1 FROM invoices v WHERE v.id=c.source_id))",
      ))
        'تسوية ${r['id']}',
    ]);
    // each stock movement / journal entry reversed at most once
    add('حركات أو قيود معكوسة أكثر من مرة', [
      for (final r in await db.q(
        'SELECT reverses_id id,COUNT(*) n FROM inventory_movements WHERE reverses_id IS NOT NULL GROUP BY reverses_id HAVING n>1',
      ))
        'حركة مخزون ${r['id']} عُكست ${r['n']} مرات',
      for (final r in await db.q(
        "SELECT source_type st,source_id si,COUNT(*) n FROM journal_entries WHERE kind='reversal' GROUP BY source_type,source_id HAVING n>1",
      ))
        'قيد ${r['st']}/${r['si']} عُكس ${r['n']} مرات',
    ]);
    // legacy migration exceptions
    final mig =
        await db.scalarInt(
              "SELECT COUNT(*) FROM sqlite_master WHERE name='migration_exceptions'",
            ) >
            0
        ? await db.q(
            "SELECT ref,detail FROM migration_exceptions WHERE status<>'resolved' ORDER BY id LIMIT 12",
          )
        : <DRow>[];
    add('استثناءات الترحيل التاريخي', [
      for (final r in mig) '${r['ref']}: ${r['detail']}',
    ]);
    return out;
  }

  /// Unresolved legacy/migration exceptions (open or reviewed).
  Future<List<DRow>> openExceptions() => db.q(
    "SELECT id,kind,ref,detail,status,resolution,created_at FROM migration_exceptions WHERE status<>'resolved' ORDER BY id",
  );

  /// Records that a manager looked at the case. It stays unresolved.
  Future<void> reviewException(int id, String note) =>
      _setException(id, 'reviewed', note, null);

  /// Resolved only with the correcting document and after the related check
  /// passes. Never posts anything: corrections are normal documents.
  Future<void> resolveException(int id, String note, {String docRef = ''}) =>
      _setException(id, 'resolved', note, docRef.trim());

  Future<void> _setException(
    int id,
    String status,
    String note,
    String? docRef,
  ) async {
    acc.session().need('period.close');
    if (note.trim().isEmpty) throw AppException('اكتب سبب/وصف المعالجة');
    await db.transaction(() async {
      final e = await db.q1('SELECT * FROM migration_exceptions WHERE id=?', [
        id,
      ]);
      if (e == null || e['status'] == 'resolved') {
        throw AppException('الاستثناء غير موجود أو معالَج مسبقاً');
      }
      if (status == 'resolved') {
        final kind = e['kind'] as String;
        // database-level checks need no document; data cases do
        if (kind != 'foreign_key' &&
            kind != 'integrity_check' &&
            docRef!.isEmpty) {
          throw AppException('أدخل رقم مستند التصحيح');
        }
        if (docRef != null && docRef.isNotEmpty && !await _postedDoc(docRef)) {
          throw AppException(
            'لا يوجد مستند مرحّل بالرقم $docRef (فاتورة أو سند أو جرد)',
          );
        }
        final problem = await _exceptionProblem(kind, '${e['ref']}');
        if (problem != null) {
          throw AppException('لا يمكن اعتبار الحالة معالَجة: $problem');
        }
      }
      final text = docRef == null || docRef.isEmpty
          ? note.trim()
          : '${note.trim()} — المستند: $docRef';
      await db.upd(
        'UPDATE migration_exceptions SET status=?, resolution=?, resolved_by=?, resolved_at=? WHERE id=?',
        [status, text, acc.userId, DateTime.now().toIso8601String(), id],
      );
      await acc.audit(
        status == 'resolved' ? 'resolve' : 'review',
        'migration_exception',
        id,
        newData: {'note': text, 'kind': e['kind'], 'ref': e['ref']},
      );
    });
  }

  /// "year-number" of a posted invoice, voucher or stock count.
  Future<bool> _postedDoc(String ref) async {
    for (final t in ['invoices', 'vouchers', 'stock_counts']) {
      if (await db.q1(
            "SELECT 1 FROM $t WHERE fiscal_year||'-'||number=? AND status='posted'",
            [ref],
          ) !=
          null) {
        return true;
      }
    }
    return false;
  }

  /// Why the case behind an exception is still open (null = check passes).
  Future<String?> _exceptionProblem(String kind, String ref) async {
    final n = int.tryParse(ref.split(':').last);
    Future<bool> none(String sql, [List<Object?> a = const []]) async =>
        (await db.q(sql, a)).isEmpty;
    switch (kind) {
      case 'foreign_key':
        return await none('PRAGMA foreign_key_check')
            ? null
            : 'ما زالت هناك مفاتيح خارجية مكسورة';
      case 'integrity_check':
        final r = await db.q('PRAGMA integrity_check');
        return r.length == 1 && r.first.values.first == 'ok'
            ? null
            : 'فحص قاعدة البيانات ما زال يفشل';
      case 'negative_without_layer':
        return await none(
              "SELECT 1 FROM stock_balances b WHERE b.product_id=? AND MAX(0,-b.qty)<>(SELECT COALESCE(SUM(remaining_negative_qty),0) FROM negative_stock_layers l WHERE l.product_id=b.product_id AND l.status IN ('open','partial'))",
              [n],
            )
            ? null
            : 'الرصيد السالب لا يطابق الطبقات المفتوحة';
      case 'zero_qty_with_value':
      case 'balance_ledger_mismatch':
        return await none(
              'SELECT 1 FROM products p LEFT JOIN stock_balances b ON b.product_id=p.id LEFT JOIN (SELECT product_id, SUM(qty_base) q, SUM(value_base) v FROM inventory_movements GROUP BY product_id) m ON m.product_id=p.id WHERE p.id=? AND (COALESCE(b.qty,0)<>COALESCE(m.q,0) OR COALESCE(b.value_base,0)<>COALESCE(m.v,0) OR (COALESCE(b.qty,0)=0 AND COALESCE(b.value_base,0)<>0))',
              [n],
            )
            ? null
            : 'رصيد المادة ما زال غير مطابق';
      case 'legacy_trip_zero_cost':
        return await none(
              "SELECT 1 FROM equipment_trips t WHERE t.id=? AND t.stock_state='received' AND NOT EXISTS(SELECT 1 FROM goods_receipts g WHERE g.trip_id=t.id)",
              [n],
            )
            ? null
            : 'النقلة ما زالت بلا استلام مقوَّم';
      default:
        // unmapped_sale_item, item_cost, partial_billing_before_v7: the whole
        // integrity report must be clean apart from the exceptions themselves.
        final bad = (await run()).where(
          (c) => !c.ok && c.title != 'استثناءات الترحيل التاريخي',
        );
        return bad.isEmpty ? null : bad.first.title;
    }
  }
}
