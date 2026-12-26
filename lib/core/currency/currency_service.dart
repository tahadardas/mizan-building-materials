import '../accounting/accounting_service.dart';
import '../database/app_database.dart';
import '../fixed.dart';

class CurrencyService {
  CurrencyService(this.db, this.acc);
  final AppDatabase db;
  final AccountingService acc;

  Future<List<DRow>> active() => db.q(
    'SELECT * FROM currencies WHERE active=1 ORDER BY is_base DESC, code',
  );

  Future<int> decimals(String cur) async =>
      (await db.q1('SELECT decimals FROM currencies WHERE code=?', [
            cur,
          ]))?['decimals']
          as int? ??
      2;

  /// Latest manually entered rate (base units per 1 unit of [cur]); 1 for base.
  Future<int?> latestRate(String cur) async {
    if (cur == await acc.baseCurrency()) return Fx.rScale;
    final r = await db.q1(
      'SELECT rate_to_base FROM exchange_rates WHERE currency_code=? ORDER BY date DESC, id DESC LIMIT 1',
      [cur],
    );
    return r?['rate_to_base'] as int?;
  }

  /// Rate in force on [date] (latest entry dated on or before it).
  /// Null when no rate was recorded yet for that date.
  Future<int?> rateOn(String cur, String date) async {
    if (cur == await acc.baseCurrency()) return Fx.rScale;
    final r = await db.q1(
      'SELECT rate_to_base FROM exchange_rates WHERE currency_code=? AND date<=? ORDER BY date DESC, id DESC LIMIT 1',
      [cur, date],
    );
    return r?['rate_to_base'] as int?;
  }

  Future<void> setRate(String cur, int rate, String date) async {
    if (rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    if (cur == await acc.baseCurrency())
      throw AppException('العملة المحاسبية سعرها 1 دائماً');
    await db.ins(
      'INSERT INTO exchange_rates(currency_code,rate_to_base,date) VALUES(?,?,?)',
      [cur, rate, date],
    );
    await acc.audit(
      'rate',
      'exchange_rates',
      cur,
      newData: {'rate': rate, 'date': date},
    );
  }

  /// Corrects a rate typed wrong. Documents already saved keep their own.
  Future<void> updateRate(int id, int rate, String date) async {
    if (rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    final old = await _rateRow(id);
    await db.upd('UPDATE exchange_rates SET rate_to_base=?,date=? WHERE id=?', [
      rate,
      date,
      id,
    ]);
    await acc.audit(
      'update',
      'exchange_rates',
      id,
      oldData: old,
      newData: {'rate': rate, 'date': date},
    );
  }

  Future<void> deleteRate(int id) async {
    final old = await _rateRow(id);
    await db.upd('DELETE FROM exchange_rates WHERE id=?', [id]);
    await acc.audit('delete', 'exchange_rates', id, oldData: old);
  }

  Future<Map<String, Object?>> _rateRow(int id) async =>
      (await db.q1('SELECT * FROM exchange_rates WHERE id=?', [id])) ??
      (throw AppException('السعر غير موجود'));

  /// User-facing quote "1 USD = n X". Returns stored rate (base per 1 [cur], scale 1e10).
  static int rateFromQuote(String cur, String base, int n) {
    if (n <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    if (cur == 'USD' && base != 'USD')
      return Fx.mulDiv(n, Fx.rScale, Fx.mScale); // 1 USD = n base
    if (base == 'USD' && cur != 'USD')
      return Fx.mulDiv(Fx.rScale, Fx.mScale, n); // 1 USD = n cur
    return Fx.mulDiv(n, Fx.rScale, Fx.mScale);
  }

  static int quoteFromRate(String cur, String base, int rate) {
    if (base == 'USD' && cur != 'USD')
      return Fx.mulDiv(Fx.rScale, Fx.mScale, rate);
    return Fx.mulDiv(rate, Fx.mScale, Fx.rScale);
  }

  static String quoteLabel(String cur, String base) {
    if (base == 'USD' && cur != 'USD') return '1 USD = ؟ $cur';
    if (cur == 'USD' && base != 'USD') return '1 USD = ؟ $base';
    return '1 $cur = ؟ $base';
  }
}
