// A customer's ceiling and term, who is late, and the paper a party signs to
// confirm a balance. All of it is read from the journal.
import '../fixed.dart';
import '../printing/export_service.dart';
import 'accounting_service.dart';
import 'policies.dart';

extension Credit on AccountingService {
  /// Refuses a credit sale that would take the customer over the ceiling.
  /// [adding] is what the sale leaves unpaid, in the base currency.
  Future<void> checkCreditLimit(int contactId, int adding) async {
    if (adding <= 0 || !await allows(Policy.creditLimit)) return;
    final c = await db.q1('SELECT name,credit_limit FROM contacts WHERE id=?', [
      contactId,
    ]);
    final limit = c?['credit_limit'] as int? ?? 0;
    if (limit <= 0) return;
    final debt = await db.scalarInt(
      "SELECT COALESCE(SUM(l.debit_base-l.credit_base),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1200' AND l.contact_id=?",
      [contactId],
    );
    if (debt + adding > limit) {
      throw AppException(
        'دين ${c!['name']} سيصبح ${Fx.money(debt + adding)} وهو فوق سقفه ${Fx.money(limit)}. اقبض جزءاً من الفاتورة أو عدّل السقف في بطاقته.',
      );
    }
  }

  /// Debts older than the term on the customer's card: what is owed, less what
  /// was added within the term (payments settle the oldest first).
  Future<TableDoc> overdue(String today) async {
    final rows = <List<String>>[];
    for (final r in await db.q(
      "SELECT c.id,c.name,COALESCE(c.phone,'') phone,c.credit_days days,l.currency_code cur,SUM(l.debit_orig-l.credit_orig) bal FROM journal_lines l JOIN accounts a ON a.id=l.account_id JOIN contacts c ON c.id=l.contact_id WHERE a.code='1200' AND c.credit_days>0 GROUP BY c.id,l.currency_code HAVING bal>0 ORDER BY c.name",
    )) {
      final from = DateTime.parse(
        '${today}T00:00:00Z',
      ).subtract(Duration(days: r['days'] as int));
      final recent = await db.scalarInt(
        "SELECT COALESCE(SUM(l.debit_orig),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code='1200' AND l.contact_id=? AND l.currency_code=? AND e.date>=? AND e.kind='orig' AND NOT EXISTS(SELECT 1 FROM journal_entries x WHERE x.kind='reversal' AND x.source_type=e.source_type AND x.source_id=e.source_id)",
        [r['id'], r['cur'], from.toIso8601String().substring(0, 10)],
      );
      final late = (r['bal'] as int) - recent;
      if (late <= 0) continue;
      rows.add([
        '${r['name']}',
        '${r['phone']}',
        '${r['days']}',
        '${r['cur']}',
        Fx.money(r['bal'] as int),
        Fx.money(late),
      ]);
    }
    return TableDoc(
      module: 'contacts',
      needs: const {'contacts:view'},
      title: 'ديون متأخرة عن مهلتها حتى $today',
      subtitle: await setting('center_name'),
      headers: const [
        'الزبون',
        'الهاتف',
        'المهلة (يوم)',
        'العملة',
        'كامل الدين',
        'المتأخر',
      ],
      numeric: const {2, 4, 5},
      rows: rows,
    );
  }

  /// The paper a party signs: «رصيدي كذا بتاريخ كذا».
  Future<TableDoc> balanceConfirmation(int contactId, String date) async {
    final c = (await db.q1('SELECT * FROM contacts WHERE id=?', [contactId]))!;
    final sums = await db.q(
      "SELECT l.currency_code cur,SUM(l.debit_orig-l.credit_orig) v FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE a.code IN ('1200','2100') AND l.contact_id=? AND e.date<=? GROUP BY l.currency_code HAVING v<>0",
      [contactId, date],
    );
    final center = await setting('center_name');
    return TableDoc(
      module: 'contacts',
      needs: const {'contacts:view'},
      title: 'كشف مطابقة رصيد',
      subtitle: center,
      signatures: const ['صاحب الحساب', 'المحاسب', 'المدير'],
      info: [
        'السيد: ${c['name']}${c['phone'] == null ? '' : '   هاتف: ${c['phone']}'}',
        'رصيد حسابكم لدى $center حتى تاريخ $date هو ما يلي:',
      ],
      headers: const ['العملة', 'المبلغ', 'بيانه'],
      numeric: const {1},
      rows: [
        for (final s in sums)
          [
            '${s['cur']}',
            Fx.money((s['v'] as int).abs()),
            (s['v'] as int) > 0 ? 'لنا بذمتكم' : 'لكم بذمتنا',
          ],
        if (sums.isEmpty) ['—', Fx.money(0), 'لا رصيد'],
      ],
      footer: const [
        'أقرّ بصحة الرصيد المبيَّن أعلاه. ويرجى مراجعتنا خلال خمسة عشر يوماً عند وجود أي اعتراض.',
      ],
    );
  }
}
