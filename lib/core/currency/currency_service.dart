import '../accounting/accounting_service.dart';
import '../database/app_database.dart';
import '../fixed.dart';

class CurrencyService {
  CurrencyService(this.db, this.acc);
  final AppDatabase db;
  final AccountingService acc;

  Future<List<Row>> active() => db.q('SELECT * FROM currencies WHERE active=1 ORDER BY is_base DESC, code');

  Future<int> decimals(String cur) async => (await db.q1('SELECT decimals FROM currencies WHERE code=?', [cur]))?['decimals'] as int? ?? 2;

  /// Latest manually entered rate (base units per 1 unit of [cur]); 1 for base.
  Future<int?> latestRate(String cur) async {
    if (cur == await acc.baseCurrency()) return Fx.rScale;
    final r = await db.q1('SELECT rate_to_base FROM exchange_rates WHERE currency_code=? ORDER BY date DESC, id DESC LIMIT 1', [cur]);
    return r?['rate_to_base'] as int?;
  }

  Future<void> setRate(String cur, int rate, String date) async {
    if (rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    if (cur == await acc.baseCurrency()) throw AppException('العملة المحاسبية سعرها 1 دائماً');
    await db.ins('INSERT INTO exchange_rates(currency_code,rate_to_base,date) VALUES(?,?,?)', [cur, rate, date]);
    await acc.audit('rate', 'exchange_rates', cur, newData: {'rate': rate, 'date': date});
  }
}
