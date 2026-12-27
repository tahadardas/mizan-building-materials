// A debt closed with no money moving: set-off, forgiveness, write-off. It is
// kept as a voucher «على حساب» without a cashbox, so it is numbered, listed,
// printed, edited and cancelled like any other.
import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

/// Stored in the voucher's `direction`, which only means in/out with a cashbox.
enum Settle {
  offset(11, 'مقاصة: دينه لنا مقابل دينه علينا'),
  allowance(12, 'مسامحة الزبون بجزء من دينه'),
  badDebt(13, 'شطب دين معدوم على زبون'),
  supplierDiscount(14, 'خصم من المورد على دينه');

  const Settle(this.code, this.label);
  final int code;
  final String label;

  static Settle of(int code) => values.firstWhere((k) => k.code == code);

  bool get customer => this != supplierDiscount;
}

const _newAccounts = {
  '4400': ('خصم مكتسب', 'revenue'),
  '5750': ('خصم مسموح به للزبائن', 'expense'),
  '5760': ('ديون معدومة', 'expense'),
};

class SettlementService {
  SettlementService(this.db, this.acc);
  final AppDatabase db;
  final AccountingService acc;

  /// What the party still owes us (1200) or we owe them (2100).
  Future<int> owed(String account, int contactId, String currency) async {
    final b = await acc.partyBalance(account, contactId, currency);
    final v = account == '1200' ? b : -b;
    return v > 0 ? v : 0;
  }

  Future<int> create({
    required Settle kind,
    required String date,
    required int contactId,
    required String currency,
    required int amount,
    String? description,
  }) async {
    acc.session().need('treasury.adjustment');
    if (amount <= 0) throw AppException('المبلغ يجب أن يكون أكبر من صفر');
    return db.transaction(() async {
      await acc.checkPeriodOpen(date);
      Future<void> within(String account, String what) async {
        final due = await owed(account, contactId, currency);
        if (amount > due) {
          throw AppException(
            'المبلغ أكبر من $what (${Fx.money(due)} $currency)',
          );
        }
      }

      if (kind.customer) await within('1200', 'دين الزبون');
      if (kind == Settle.offset || kind == Settle.supplierDiscount) {
        await within('2100', 'ما له علينا');
      }
      Future<int> carried(String account) => acc.carry(
        account: account,
        contactId: contactId,
        cur: currency,
        amt: amount,
        debitNormal: account == '1200',
        what: 'دين',
        asOf: date,
      );
      // each side leaves the books at the value it was carried at
      final theirs = kind.customer ? await carried('1200') : null;
      final ours = theirs == null || kind == Settle.offset
          ? await carried('2100')
          : null;
      final value = theirs ?? ours!;
      final rate = value == 0 ? Fx.rScale : Fx.mulDiv(value, Fx.rScale, amount);
      final year = acc.fiscalYear(date);
      final text = (description ?? '').trim();
      final id = await db.ins(
        'INSERT INTO vouchers(voucher_type,number,fiscal_year,date,status,cashbox_id,currency_code,amount,rate,contact_id,debt_currency,debt_amount,direction,description,created_by,created_at) '
        "VALUES('adjustment',?,?,?,'posted',NULL,?,?,?,?,?,?,?,?,?,?)",
        [
          await acc.nextNumber('adjustment', year),
          year,
          date,
          currency,
          amount,
          rate,
          contactId,
          currency,
          amount,
          kind.code,
          text.isEmpty ? kind.label : text,
          acc.userId,
          DateTime.now().toIso8601String(),
        ],
      );
      final other = switch (kind) {
        Settle.offset => null,
        Settle.allowance => '5750',
        Settle.badDebt => '5760',
        Settle.supplierDiscount => '4400',
      };
      if (other != null) {
        final (name, type) = _newAccounts[other]!;
        await db.upd(
          'INSERT OR IGNORE INTO accounts(code,name,type,is_system) VALUES(?,?,?,1)',
          [other, name, type],
        );
      }
      JLine party(String account, {required bool debit, required int base}) =>
          (debit ? JLine.dr : JLine.cr)(
            account,
            amount,
            currency: currency,
            rate: rate,
            baseOverride: base,
            contactId: contactId,
          );
      final base = await acc.baseCurrency();
      final diff = theirs != null && ours != null ? ours - theirs : 0;
      await acc.post(
        date: date,
        sourceType: 'voucher',
        sourceId: id,
        description: kind.label,
        lines: [
          if (ours != null) party('2100', debit: true, base: ours),
          if (theirs != null) party('1200', debit: false, base: theirs),
          if (other != null)
            (kind == Settle.supplierDiscount ? JLine.cr : JLine.dr)(
              other,
              amount,
              currency: currency,
              rate: rate,
              baseOverride: value,
            ),
          // the two debts were booked at different rates
          if (diff > 0) JLine.cr('5500', 0, currency: base, baseOverride: diff),
          if (diff < 0)
            JLine.dr('5500', 0, currency: base, baseOverride: -diff),
        ],
      );
      await acc.audit('post', 'voucher', id, newData: {'kind': kind.name});
      return id;
    });
  }

  /// The same voucher number with new content.
  Future<int> replace(
    int oldId,
    Future<void> Function() cancelOld,
    Future<int> Function() createNew, {
    required String reason,
  }) => db.transaction(
    () => acc.editInPlace(
      table: 'vouchers',
      source: 'voucher',
      docType: 'adjustment',
      id: oldId,
      reason: reason,
      cancelOld: cancelOld,
      create: createNew,
    ),
  );
}
