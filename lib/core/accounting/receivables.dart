import '../database/app_database.dart';

/// One party's open balance in one currency. [ours] is what the party owes the
/// center, [theirs] what the center owes it (a prepayment flips the side).
typedef Due = ({
  int id,
  String name,
  String phone,
  String cur,
  int ours,
  int theirs,
});

class Dues {
  Dues(this.customers, this.suppliers, this.wages);
  final List<Due> customers, suppliers;

  /// Unpaid wages and trip pay, per currency.
  final Map<String, int> wages;

  static Map<String, int> _sum(Iterable<Due> list, int Function(Due) of) {
    final out = <String, int>{};
    for (final d in list) {
      if (of(d) != 0) out[d.cur] = (out[d.cur] ?? 0) + of(d);
    }
    return out;
  }

  /// Everything owed to the center in the market, per currency.
  Map<String, int> get ours =>
      _sum([...customers, ...suppliers], (d) => d.ours);

  /// Everything the center owes customers and suppliers, per currency.
  Map<String, int> get theirs =>
      _sum([...customers, ...suppliers], (d) => d.theirs);
}

Future<Dues> duesOf(AppDatabase db) async {
  Future<List<Due>> side(String account) async => [
    for (final r in await db.q(
      "SELECT c.id,c.name,COALESCE(c.phone,'') phone,l.currency_code cur,SUM(l.debit_orig-l.credit_orig) v FROM journal_lines l JOIN accounts a ON a.id=l.account_id JOIN contacts c ON c.id=l.contact_id WHERE a.code=? GROUP BY c.id,l.currency_code HAVING v<>0 ORDER BY ABS(v) DESC,c.name",
      [account],
    ))
      (
        id: r['id'] as int,
        name: r['name'] as String,
        phone: r['phone'] as String,
        cur: r['cur'] as String,
        ours: (r['v'] as int) > 0 ? r['v'] as int : 0,
        theirs: (r['v'] as int) < 0 ? -(r['v'] as int) : 0,
      ),
  ];
  final wages = {
    for (final r in await db.q(
      "SELECT l.currency_code cur,SUM(l.credit_orig-l.debit_orig) v FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='2200' GROUP BY l.currency_code HAVING v>0",
    ))
      r['cur'] as String: r['v'] as int,
  };
  return Dues(await side('1200'), await side('2100'), wages);
}
