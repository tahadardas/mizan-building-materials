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
    // 7. cashboxes: no residual base value with zero original balance
    final cb = await db.q(
      'SELECT c.name,SUM(l.debit_orig-l.credit_orig) o,SUM(l.debit_base-l.credit_base) b FROM cashboxes c JOIN journal_lines l ON l.cashbox_id=c.id GROUP BY c.id HAVING (o=0 AND b<>0) OR o<0',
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
        'طبقة ${r['layer_id']} ← ${r['in_source_type']}/${r['in_source_id']}',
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
      "SELECT 'invoice' k,id,number,fiscal_year FROM invoices WHERE status IN ('posted','cancelled') AND doc_type IN ('sale','purchase','sale_return','purchase_return') AND total>0 AND NOT EXISTS(SELECT 1 FROM journal_entries e WHERE e.source_type='invoice' AND e.source_id=invoices.id AND e.kind='orig') "
      "UNION ALL SELECT 'voucher',id,number,fiscal_year FROM vouchers WHERE status IN ('posted','cancelled') AND amount>0 AND NOT EXISTS(SELECT 1 FROM journal_entries e WHERE e.source_type='voucher' AND e.source_id=vouchers.id AND e.kind='orig')",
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
    // negative cash is never legitimate (legacy boxes are only reported)
    add('أرصدة الصناديق النقدية السالبة', [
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
            "SELECT ref,detail FROM migration_exceptions WHERE status='open' ORDER BY id LIMIT 12",
          )
        : <DRow>[];
    add('استثناءات الترحيل التاريخي', [
      for (final r in mig) '${r['ref']}: ${r['detail']}',
    ]);
    return out;
  }

  /// Open legacy/migration exceptions (for the system-integrity screen).
  Future<List<DRow>> openExceptions() => db.q(
    "SELECT id,kind,ref,detail,created_at FROM migration_exceptions WHERE status='open' ORDER BY id",
  );

  /// A manager acknowledges / resolves an exception. Never posts anything:
  /// corrections are made through normal documents, this only records that the
  /// case was reviewed, by whom and why (audited).
  Future<void> resolveException(int id, String note) async {
    acc.session().need('period.close');
    if (note.trim().isEmpty) throw AppException('اكتب سبب/وصف المعالجة');
    await db.transaction(() async {
      final e = await db.q1('SELECT * FROM migration_exceptions WHERE id=?', [
        id,
      ]);
      if (e == null || e['status'] != 'open') {
        throw AppException('الاستثناء غير موجود أو معالَج مسبقاً');
      }
      await db.upd(
        "UPDATE migration_exceptions SET status='resolved', resolution=?, resolved_by=?, resolved_at=? WHERE id=?",
        [note.trim(), acc.userId, DateTime.now().toIso8601String(), id],
      );
      await acc.audit(
        'resolve',
        'migration_exception',
        id,
        newData: {'note': note.trim(), 'kind': e['kind'], 'ref': e['ref']},
      );
    });
  }
}
