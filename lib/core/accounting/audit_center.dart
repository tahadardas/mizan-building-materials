// The audit and reconciliation center: it reads and compares, and never writes.
import '../database/app_database.dart';
import '../fixed.dart';
import 'aging.dart' show notCancelledBy;
import 'integrity_service.dart';
import 'inventory_service.dart';

enum AuditStatus {
  pass('سليم'),
  warning('تنبيه'),
  error('خطأ'),
  critical('حرج'),
  notApplicable('لا ينطبق');

  const AuditStatus(this.label);
  final String label;
}

/// One document, party or material behind a finding.
class AuditItem {
  const AuditItem(
    this.what, {
    this.date = '',
    this.ref,
    this.expected,
    this.actual,
    this.currency = '',
  });
  final String what, date, currency;

  /// `kind:id`, to open the document.
  final String? ref;
  final int? expected, actual;
  int? get difference =>
      expected == null || actual == null ? null : actual! - expected!;
}

class AuditCheck {
  AuditCheck(
    this.title,
    this.kind,
    this.severity,
    this.items, {
    this.explanation = '',
    this.action = '',
    this.applies = true,
  });
  final String title, kind, explanation, action;

  /// What a finding of this check means; [status] is PASS without findings.
  final AuditStatus severity;
  final List<AuditItem> items;
  final bool applies;
  AuditStatus get status => !applies
      ? AuditStatus.notApplicable
      : items.isEmpty
      ? AuditStatus.pass
      : severity;
}

class AuditCenter {
  AuditCenter(this.db, this.integrity, this.inv);
  final AppDatabase db;
  final IntegrityService integrity;
  final InventoryService inv;

  /// Balances are taken as of [to]; documents are those dated [from]..[to].
  Future<List<AuditCheck>> run(String from, String to) async {
    final out = <AuditCheck>[];
    final strictStock = await integrity.acc.setting(
          'allow_negative_stock',
          '0',
        ) !=
        '1';

    Future<List<AuditItem>> items(
      String sql,
      List<Object?> args,
      AuditItem Function(DRow r) item,
    ) async => [for (final r in await db.q(sql, args)) item(r)];

    // ---- ledger against what it summarises, as of the end date ----
    Future<int> ledger(String code) => db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND e.date<=?',
      [code, to],
    );
    final stockValue = await db.scalarInt(
      'SELECT COALESCE(SUM(value_base),0) FROM inventory_movements WHERE date<=?',
      [to],
    );
    final account = await ledger('1100');
    out.add(
      AuditCheck(
        'قيمة المخزون مقابل حساب 1100 حتى التاريخ',
        'مخزون',
        AuditStatus.critical,
        [
          if (stockValue != account)
            AuditItem('حساب 1100', expected: stockValue, actual: account),
        ],
        explanation: 'مجموع قيم حركات المخزون يجب أن يساوي رصيد الحساب',
        action: 'راجع آخر مستندات المخزون قبل التاريخ',
      ),
    );

    for (final x in [
      ('1200', 'contact_id', 'ذمم الزبائن دون زبون'),
      ('2100', 'contact_id', 'ذمم الموردين دون مورد'),
      ('1010', 'cashbox_id', 'حركة صندوق دون صندوق'),
      ('1300', 'employee_id', 'سلفة دون عامل'),
      ('1310', 'employee_id', 'عهدة دون موظف'),
      ('2200', 'employee_id', 'أجور دون عامل'),
    ]) {
      out.add(
        AuditCheck(
          x.$3,
          'ذمم وصناديق',
          AuditStatus.error,
          await items(
            'SELECT e.id,e.date,e.source_type s,e.source_id si,SUM(l.debit_base-l.credit_base) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND l.${x.$2} IS NULL AND e.date<=? GROUP BY e.id HAVING v<>0',
            [x.$1, to],
            (r) => AuditItem(
              'حساب ${x.$1}',
              date: '${r['date']}',
              ref: '${r['s']}:${r['si']}',
              actual: r['v'] as int,
              expected: 0,
            ),
          ),
          explanation: 'رصيد الحساب لا يتوزع على أصحابه',
          action: 'صحّح المستند المصدر',
        ),
      );
    }

    // ---- stock ----
    final lows = strictStock
        ? await inv.lows([
            for (final r in await db.q('SELECT id FROM products')) r['id'] as int,
          ])
        : const <int, int>{};
    final names = {
      for (final r in await db.q('SELECT id,name FROM products'))
        r['id'] as int: '${r['name']}',
    };
    out.add(
      AuditCheck(
        'مخزون سالب في تاريخ سابق',
        'مخزون',
        AuditStatus.error,
        [
          for (final e in lows.entries)
            if (e.value < 0)
              AuditItem('${names[e.key]}: ${Fx.qty(e.value)}'),
        ],
        applies: strictStock,
        explanation: 'خرجت كمية قبل وصولها',
        action: 'راجع تواريخ المشتريات والمبيعات للمادة',
      ),
    );
    out.add(
      AuditCheck(
        'مبيعات بكلفة صفرية',
        'مخزون',
        AuditStatus.warning,
        await items(
          "SELECT m.date,m.source_id si,p.name FROM inventory_movements m JOIN products p ON p.id=m.product_id WHERE m.type='sale' AND m.value_base=0 AND m.source_type='invoice' AND m.date BETWEEN ? AND ? AND NOT EXISTS(SELECT 1 FROM inventory_movements r WHERE r.reverses_id=m.id)",
          [from, to],
          (r) => AuditItem(
            '${r['name']}',
            date: '${r['date']}',
            ref: 'invoice:${r['si']}',
          ),
        ),
        explanation: 'ربح هذه المبيعات مبالغ فيه',
        action: 'أدخل شراء المادة أو صحّح كلفتها',
      ),
    );
    out.add(
      AuditCheck(
        'حركات مخزون دون مستند',
        'مخزون',
        AuditStatus.error,
        await items(
          "SELECT m.id,m.date,m.source_type s,m.source_id si FROM inventory_movements m WHERE m.date BETWEEN ? AND ? AND ((m.source_type='invoice' AND NOT EXISTS(SELECT 1 FROM invoices x WHERE x.id=m.source_id)) "
          "OR (m.source_type='stock_count' AND NOT EXISTS(SELECT 1 FROM stock_counts x WHERE x.id=m.source_id)) "
          "OR (m.source_type='trip' AND NOT EXISTS(SELECT 1 FROM equipment_trips x WHERE x.id=m.source_id)) "
          "OR (m.source_type='custody' AND NOT EXISTS(SELECT 1 FROM custody_txns x WHERE x.id=m.source_id)))",
          [from, to],
          (r) => AuditItem(
            'حركة ${r['id']} (${r['s']}/${r['si']})',
            date: '${r['date']}',
          ),
        ),
      ),
    );

    // ---- documents ----
    out.add(
      AuditCheck(
        'كلفة المبيعات 5100 مقابل حركات المخزون',
        'كلفة',
        AuditStatus.warning,
        await items(
          // one pass over each side, not one look-up for every invoice
          "WITH m AS (SELECT source_id id, -SUM(value_base) v FROM inventory_movements WHERE source_type='invoice' GROUP BY source_id), "
          "j AS (SELECT e.source_id id, SUM(l.debit_base-l.credit_base) v FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id WHERE e.source_type='invoice' AND +l.account_id=(SELECT id FROM accounts WHERE code='5100') GROUP BY e.source_id) "
          "SELECT v.id,v.date,v.fiscal_year||'-'||v.number no,COALESCE(m.v,0) moved,COALESCE(j.v,0) booked "
          "FROM invoices v LEFT JOIN m ON m.id=v.id LEFT JOIN j ON j.id=v.id WHERE v.doc_type IN ('sale','sale_return') AND v.status='posted' AND v.date BETWEEN ? AND ? AND COALESCE(m.v,0)<>COALESCE(j.v,0)",
          [from, to],
          (r) => AuditItem(
            'فاتورة ${r['no']}',
            date: '${r['date']}',
            ref: 'invoice:${r['id']}',
            expected: r['moved'] as int,
            actual: r['booked'] as int,
          ),
        ),
        explanation: 'قد يكون الفرق من تسوية كلفة لاحقة',
        action: 'افتح الفاتورة وراجع تسوياتها',
      ),
    );
    out.add(
      AuditCheck(
        'مرتجعات تتجاوز الأصل',
        'مستندات',
        AuditStatus.error,
        await items(
          "SELECT o.id,o.date,o.fiscal_year||'-'||o.number no,p.name,oi.qty_base sold,SUM(ri.qty_base) back FROM invoice_items oi JOIN invoices o ON o.id=oi.invoice_id JOIN invoice_items ri ON ri.original_item_id=oi.id JOIN invoices r ON r.id=ri.invoice_id AND r.status='posted' JOIN products p ON p.id=oi.product_id WHERE o.date BETWEEN ? AND ? GROUP BY oi.id HAVING back>sold",
          [from, to],
          (r) => AuditItem(
            '${r['no']} — ${r['name']}: بيع ${Fx.qty(r['sold'] as int)} وأُرجع ${Fx.qty(r['back'] as int)}',
            date: '${r['date']}',
            ref: 'invoice:${r['id']}',
          ),
        ),
      ),
    );
    out.add(
      AuditCheck(
        'قيود أو أرصدة افتتاحية مكررة',
        'قيود',
        AuditStatus.critical,
        await items(
          "SELECT source_type s,source_id si,COUNT(*) n,MIN(date) d FROM journal_entries WHERE kind='orig' GROUP BY source_type,source_id HAVING n>1",
          const [],
          (r) => AuditItem(
            '${r['s']}/${r['si']} ×${r['n']}',
            date: '${r['d']}',
            ref: '${r['s']}:${r['si']}',
          ),
        ),
      ),
    );
    out.add(
      AuditCheck(
        'أرصدة دائنة للزبائن أو مدينة للموردين',
        'ذمم وصناديق',
        AuditStatus.warning,
        await items(
          "SELECT c.name,l.currency_code cur,a.code,SUM(l.debit_orig-l.credit_orig) o FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id JOIN contacts c ON c.id=l.contact_id WHERE a.code IN ('1200','2100') AND e.date<=? AND ${notCancelledBy('e')} GROUP BY c.id,l.currency_code,a.code HAVING (a.code='1200' AND o<0) OR (a.code='2100' AND o>0)",
          [to, to],
          (r) => AuditItem(
            '${r['name']}: ${r['code'] == '1200' ? 'دفع زيادة' : 'دُفع له زيادة'}',
            actual: (r['o'] as int).abs(),
            currency: '${r['cur']}',
          ),
        ),
        explanation: 'دفعة مقدمة أو زيادة في التسديد',
        action: 'تأكد أنها مقصودة',
      ),
    );
    out.add(
      AuditCheck(
        'أيام صناديق مغلقة تغيّر رصيدها بعد الإغلاق',
        'ذمم وصناديق',
        AuditStatus.error,
        await items(
          "SELECT c.id,c.date,b.name,b.currency_code cur,c.actual_balance counted,(SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code='1010' AND l.cashbox_id=c.cashbox_id AND e.date<=c.date) now_ FROM cash_closings c JOIN cashboxes b ON b.id=c.cashbox_id WHERE c.status='active' AND c.date BETWEEN ? AND ? AND counted<>now_",
          [from, to],
          (r) => AuditItem(
            '${r['name']}',
            date: '${r['date']}',
            expected: r['counted'] as int,
            actual: r['now_'] as int,
            currency: '${r['cur']}',
          ),
        ),
        explanation: 'أُدخلت أو أُلغيت حركة في يوم أُغلق',
        action: 'ألغِ الإغلاق وأعد الجرد',
      ),
    );
    out.add(
      AuditCheck(
        'أجرة نقل بآليتنا دون نقلات أو سائق',
        'نقل',
        AuditStatus.warning,
        await items(
          "SELECT v.id,v.date,v.fiscal_year||'-'||v.number no,v.freight_amount f,v.currency_code cur FROM invoices v WHERE v.doc_type='purchase' AND v.status='posted' AND v.freight_mode='own' AND v.freight_amount>0 AND v.driver_id IS NULL AND NOT EXISTS(SELECT 1 FROM trip_allocations a WHERE a.invoice_id=v.id) AND v.date BETWEEN ? AND ?",
          [from, to],
          (r) => AuditItem(
            'فاتورة ${r['no']}',
            date: '${r['date']}',
            ref: 'invoice:${r['id']}',
            actual: r['f'] as int,
            currency: '${r['cur']}',
          ),
        ),
        action: 'تأكد من النقلة والسائق',
      ),
    );
    out.add(
      AuditCheck(
        'أجرة سائق لعدد نقلات يخالف المسجل',
        'نقل',
        AuditStatus.warning,
        await items(
          "SELECT v.id,v.date,v.fiscal_year||'-'||v.number no,v.driver_trips paid,SUM(t.trips_count) done FROM invoices v JOIN trip_allocations a ON a.invoice_id=v.id JOIN equipment_trips t ON t.id=a.trip_id WHERE v.status='posted' AND v.driver_id IS NOT NULL AND v.date BETWEEN ? AND ? GROUP BY v.id HAVING paid<>done",
          [from, to],
          (r) => AuditItem(
            'فاتورة ${r['no']}: دُفع عن ${r['paid']} والمسجل ${r['done']}',
            date: '${r['date']}',
            ref: 'invoice:${r['id']}',
          ),
        ),
      ),
    );

    // ---- the structural checks of the database, as of now ----
    for (final c in await integrity.run()) {
      out.add(
        AuditCheck(c.title, 'بنية', AuditStatus.error, [
          for (final d in c.details) AuditItem(d),
        ], explanation: 'يُفحص على كامل البيانات الحالية'),
      );
    }
    return out;
  }
}
