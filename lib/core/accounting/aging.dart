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

int _days(String from, String to) =>
    DateTime.parse(to).difference(DateTime.parse(from)).inDays;

/// FIFO aging: credits (payments, returns) settle the oldest debits first;
/// what remains is aged from the date of each remaining debit.
/// [receivable]: true for account 1200 (debit = amount owed to us), false for 2100.
Future<Aging> agingFor(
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
    'SELECT e.date d, $dc inc, $cc dec FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.contact_id=? AND l.currency_code=? AND e.date<=? ORDER BY e.date,e.id,l.id',
    [accountId, contactId, cur, asOf],
  );
  var credit = 0;
  final items = <List<Object>>[];
  for (final r in rows) {
    credit += r['dec'] as int;
    final inc = r['inc'] as int;
    if (inc > 0) items.add([r['d'] as String, inc]);
  }
  final b = [0, 0, 0, 0, 0];
  for (final it in items) {
    var amt = it[1] as int;
    final used = credit < amt ? credit : amt;
    credit -= used;
    amt -= used;
    if (amt <= 0) continue;
    final age = _days(it[0] as String, asOf);
    final k = age <= 30
        ? 0
        : age <= 60
        ? 1
        : age <= 90
        ? 2
        : age <= 120
        ? 3
        : 4;
    b[k] += amt;
  }
  return Aging(b[0], b[1], b[2], b[3], b[4]);
}
