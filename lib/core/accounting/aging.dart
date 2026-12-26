import '../database/app_database.dart';

/// Aging buckets (original currency) of the open items of one party.
class Aging {
  Aging(this.current, this.d30, this.d60, this.d90, this.over90);
  final int current,
      d30,
      d60,
      d90,
      over90; // 0-30, 31-60, 61-90, 91-120, >120? see labels
  int get total => current + d30 + d60 + d90 + over90;
  static const labels = [
    '0 - 30 يوماً',
    '31 - 60 يوماً',
    '61 - 90 يوماً',
    '91 - 120 يوماً',
    'أكثر من 120',
  ];
  List<int> get values => [current, d30, d60, d90, over90];
}

/// SQL that drops a journal entry [e] and its reversal once the reversal is
/// dated by the bound date: between them, nothing happened.
String notCancelledBy(String e) =>
    'NOT EXISTS(SELECT 1 FROM journal_entries x WHERE x.source_type=$e.source_type AND x.source_id=$e.source_id AND x.kind=\'reversal\' AND x.date<=?)';

int _days(String from, String to) =>
    DateTime.parse(to).difference(DateTime.parse(from)).inDays;

/// One debit of a party's account that is not paid off yet.
typedef OpenItem = ({
  String date,
  String source,
  int sourceId,
  int amount,
  int left,
});

/// FIFO: credits (payments, returns) settle the oldest debits first. Worked
/// out from the ledger, so a cancellation or an edit needs nothing more, and
/// what is allocated can never exceed what was owed or paid.
/// [receivable]: true for account 1200 (debit = amount owed to us), false for 2100.
Future<List<OpenItem>> openItems(
  AppDatabase db,
  int accountId,
  int contactId,
  String cur,
  String asOf, {
  bool receivable = true,
}) async {
  final dc = receivable ? 'l.debit_orig' : 'l.credit_orig';
  final cc = receivable ? 'l.credit_orig' : 'l.debit_orig';
  final rows = await db.q(
    'SELECT e.date d, e.source_type s, e.source_id si, $dc inc, $cc dec FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.contact_id=? AND l.currency_code=? AND e.date<=? AND ${notCancelledBy('e')} ORDER BY e.date,e.id,l.id',
    [accountId, contactId, cur, asOf, asOf],
  );
  var credit = rows.fold<int>(0, (a, r) => a + (r['dec'] as int));
  final out = <OpenItem>[];
  for (final r in rows) {
    final inc = r['inc'] as int;
    if (inc <= 0) continue;
    final used = credit < inc ? credit : inc;
    credit -= used;
    if (inc > used) {
      out.add((
        date: r['d'] as String,
        source: r['s'] as String,
        sourceId: r['si'] as int,
        amount: inc,
        left: inc - used,
      ));
    }
  }
  return out;
}

/// What is still open, aged from the date of each debit.
Future<Aging> agingFor(
  AppDatabase db,
  int accountId,
  int contactId,
  String cur,
  String asOf, {
  bool receivable = true,
}) async {
  final b = [0, 0, 0, 0, 0];
  for (final it in await openItems(
    db,
    accountId,
    contactId,
    cur,
    asOf,
    receivable: receivable,
  )) {
    final age = _days(it.date, asOf);
    final k = age <= 30
        ? 0
        : age <= 60
        ? 1
        : age <= 90
        ? 2
        : age <= 120
        ? 3
        : 4;
    b[k] += it.left;
  }
  return Aging(b[0], b[1], b[2], b[3], b[4]);
}
