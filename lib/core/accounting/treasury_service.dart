import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

class VoucherInput {
  VoucherInput({
    required this.type,
    required this.date,
    required this.cashboxId,
    required this.amount,
    this.rate = 10000000000,
    this.contactId,
    this.employeeId,
    this.expenseTypeId,
    this.equipmentId,
    this.toCashboxId,
    this.toAmount = 0,
    this.toRate = 10000000000,
    this.debtCurrency,
    this.debtAmount = 0,
    this.direction = 1,
    this.description,
    this.requestKey,
  });
  final String type, date;
  final int cashboxId, amount, rate;
  final int? contactId, employeeId, expenseTypeId, equipmentId, toCashboxId;
  final int toAmount, toRate, debtAmount, direction;
  final String? debtCurrency, description, requestKey;
}

class TreasuryService {
  TreasuryService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  Future<DRow> _box(int id) async {
    final r = await db.q1('SELECT * FROM cashboxes WHERE id=?', [id]);
    if (r == null) throw AppException('صندوق غير موجود');
    if (r['active'] != 1) throw AppException('الصندوق موقوف');
    return r;
  }

  /// Carrying base value of settling [amt] (orig) of a party's balance in [cur].
  Future<int> _carry(
    String account,
    int contactId,
    String cur,
    int amt,
    int fallbackRate, {
    int? employeeId,
  }) async {
    final col = employeeId != null ? 'employee_id' : 'contact_id';
    final r = await db.q1(
      'SELECT COALESCE(SUM(debit_orig-credit_orig),0) o, COALESCE(SUM(debit_base-credit_base),0) b FROM journal_lines WHERE account_id=? AND $col=? AND currency_code=?',
      [await acc.accountId(account), employeeId ?? contactId, cur],
    );
    final o = (r!['o'] as int).abs(), b = (r['b'] as int).abs();
    if (o == 0) return Fx.toBase(amt, fallbackRate);
    if (amt > o)
      throw AppException('المبلغ يتجاوز الرصيد المستحق (${Fx.money(o)} $cur)');
    return amt == o ? b : Fx.mulDiv(amt, b, o);
  }

  Future<int> create(VoucherInput v) async {
    final perm =
        {'receipt': 'treasury:add', 'payment': 'treasury:add'}[v.type] ??
        'treasury:add';
    session()?.require(perm);
    if (v.type == 'capital' || v.type == 'drawing' || v.type == 'adjustment')
      session()?.require('treasury:edit');
    if (v.requestKey != null) {
      final ex = await db.q1('SELECT id FROM vouchers WHERE request_key=?', [
        v.requestKey,
      ]);
      if (ex != null) return ex['id'] as int;
    }
    if (v.amount <= 0) throw AppException('المبلغ يجب أن يكون أكبر من صفر');
    return db.transaction(() async {
      await acc.checkPeriodOpen(v.date);
      final box = await _box(v.cashboxId);
      final cur = box['currency_code'] as String;
      final base = await acc.baseCurrency();
      if (cur == base && v.rate != Fx.rScale)
        throw AppException('سعر صرف العملة المحاسبية = 1');
      final year = acc.fiscalYear(v.date);
      final no = await acc.nextNumber(v.type, year);
      final dcur = v.debtCurrency ?? cur;
      final damt = (v.type == 'receipt' || v.type == 'payment')
          ? (dcur == cur ? v.amount : v.debtAmount)
          : 0;
      final id = await db.ins(
        'INSERT INTO vouchers(voucher_type,number,fiscal_year,date,status,cashbox_id,currency_code,amount,rate,contact_id,employee_id,expense_type_id,equipment_id,to_cashbox_id,to_amount,to_rate,debt_currency,debt_amount,direction,description,request_key,created_by,created_at) '
        "VALUES(?,?,?,?,'posted',?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        [
          v.type,
          no,
          year,
          v.date,
          v.cashboxId,
          cur,
          v.amount,
          v.rate,
          v.contactId,
          v.employeeId,
          v.expenseTypeId,
          v.equipmentId,
          v.toCashboxId,
          v.toAmount,
          v.toRate,
          dcur,
          damt,
          v.direction,
          v.description,
          v.requestKey,
          acc.userId,
          DateTime.now().toIso8601String(),
        ],
      );
      final cashBase = Fx.toBase(v.amount, v.rate);
      final desc = (v.description ?? '').trim();
      final lines = <JLine>[];
      JLine cashDr() => JLine.dr(
        '1010',
        v.amount,
        currency: cur,
        rate: v.rate,
        cashboxId: v.cashboxId,
      );
      JLine cashCr() => JLine.cr(
        '1010',
        v.amount,
        currency: cur,
        rate: v.rate,
        cashboxId: v.cashboxId,
      );
      switch (v.type) {
        case 'receipt':
          if (v.contactId == null) throw AppException('حدد الزبون');
          if (damt <= 0) throw AppException('حدد مبلغ الدين المسدد');
          final carry = await _carry(
            '1200',
            v.contactId!,
            dcur,
            damt,
            v.rate,
            employeeId: null,
          );
          lines.addAll([
            cashDr(),
            JLine.cr(
              '1200',
              damt,
              currency: dcur,
              baseOverride: carry,
              contactId: v.contactId,
              rate: carry == 0
                  ? 10000000000
                  : Fx.mulDiv(carry, Fx.rScale, damt),
            ),
          ]);
          _fx(lines, cashBase - carry, base);
        case 'payment':
          if (v.contactId == null) throw AppException('حدد المورد');
          if (damt <= 0) throw AppException('حدد مبلغ الدين المسدد');
          final carry = await _carry('2100', v.contactId!, dcur, damt, v.rate);
          lines.addAll([
            cashCr(),
            JLine.dr(
              '2100',
              damt,
              currency: dcur,
              baseOverride: carry,
              contactId: v.contactId,
              rate: carry == 0
                  ? 10000000000
                  : Fx.mulDiv(carry, Fx.rScale, damt),
            ),
          ]);
          _fx(lines, carry - cashBase, base);
        case 'expense':
          if (v.expenseTypeId == null) throw AppException('حدد نوع المصروف');
          final et = await db.q1(
            'SELECT category FROM expense_types WHERE id=?',
            [v.expenseTypeId],
          );
          final code =
              {'labor': '5200', 'equipment': '5300'}[et!['category']] ?? '5400';
          lines.addAll([
            JLine.dr(
              code,
              v.amount,
              currency: cur,
              rate: v.rate,
              equipmentId: v.equipmentId,
              memo: desc,
            ),
            cashCr(),
          ]);
        case 'advance':
          if (v.employeeId == null) throw AppException('حدد العامل');
          lines.addAll([
            JLine.dr(
              '1300',
              v.amount,
              currency: cur,
              rate: v.rate,
              employeeId: v.employeeId,
            ),
            cashCr(),
          ]);
        case 'wage':
          if (v.employeeId == null) throw AppException('حدد العامل');
          final due = -(await db.scalarInt(
            'SELECT COALESCE(SUM(debit_orig-credit_orig),0) FROM journal_lines WHERE account_id=? AND employee_id=? AND currency_code=?',
            [await acc.accountId('2200'), v.employeeId, cur],
          ));
          if (v.amount > due)
            throw AppException(
              'المبلغ أكبر من المستحق للعامل (${Fx.money(due)} $cur)',
            );
          lines.addAll([
            JLine.dr(
              '2200',
              v.amount,
              currency: cur,
              rate: v.rate,
              employeeId: v.employeeId,
            ),
            cashCr(),
          ]);
        case 'capital':
          lines.addAll([
            cashDr(),
            JLine.cr('3100', v.amount, currency: cur, rate: v.rate),
          ]);
        case 'drawing':
          lines.addAll([
            JLine.dr('3200', v.amount, currency: cur, rate: v.rate),
            cashCr(),
          ]);
        case 'adjustment':
          if (v.direction >= 0) {
            lines.addAll([
              cashDr(),
              JLine.cr('5700', v.amount, currency: cur, rate: v.rate),
            ]);
          } else {
            lines.addAll([
              JLine.dr('5700', v.amount, currency: cur, rate: v.rate),
              cashCr(),
            ]);
          }
        case 'transfer':
          final to = await _box(v.toCashboxId ?? -1);
          if (to['currency_code'] != cur)
            throw AppException(
              'التحويل بين صندوقين بعملتين مختلفتين يتم عبر الصرافة',
            );
          if (v.toCashboxId == v.cashboxId)
            throw AppException('اختر صندوقاً مختلفاً');
          lines.addAll([
            JLine.dr(
              '1010',
              v.amount,
              currency: cur,
              rate: v.rate,
              cashboxId: v.toCashboxId,
            ),
            cashCr(),
          ]);
        case 'exchange':
          final to = await _box(v.toCashboxId ?? -1);
          final tcur = to['currency_code'] as String;
          if (tcur == cur) throw AppException('الصرافة بين عملتين مختلفتين');
          if (v.toAmount <= 0) throw AppException('حدد المبلغ المستلم');
          final inBase = Fx.toBase(v.toAmount, v.toRate);
          lines.addAll([
            JLine.dr(
              '1010',
              v.toAmount,
              currency: tcur,
              rate: v.toRate,
              cashboxId: v.toCashboxId,
            ),
            cashCr(),
          ]);
          _fx(lines, cashBase - inBase, base);
        default:
          throw AppException('نوع سند غير معروف');
      }
      await acc.post(
        date: v.date,
        sourceType: 'voucher',
        sourceId: id,
        description: '${_label(v.type)} $year-$no $desc'.trim(),
        lines: lines,
      );
      await acc.audit(
        'create',
        'voucher',
        id,
        newData: {'type': v.type, 'no': '$year-$no', 'amount': v.amount},
      );
      return id;
    });
  }

  /// Positive [diff] = base credit surplus is a gain (credit 5500); negative = loss.
  void _fx(List<JLine> lines, int diff, String base) {
    if (diff > 0)
      lines.add(
        JLine.cr(
          '5500',
          0,
          currency: base,
          baseOverride: diff,
          memo: 'فرق صرف',
        ),
      );
    if (diff < 0)
      lines.add(
        JLine.dr(
          '5500',
          0,
          currency: base,
          baseOverride: -diff,
          memo: 'فرق صرف',
        ),
      );
  }

  static String _label(String t) =>
      const {
        'receipt': 'سند قبض',
        'payment': 'سند دفع',
        'expense': 'سند مصروف',
        'advance': 'سلفة عامل',
        'wage': 'تسديد أجور',
        'transfer': 'تحويل بين الصناديق',
        'exchange': 'صرافة',
        'capital': 'إضافة رأس مال',
        'drawing': 'مسحوبات',
        'adjustment': 'تسوية صندوق',
      }[t] ??
      t;

  Future<void> cancel(int id, String reason) async {
    session()?.require('treasury:cancel');
    await db.transaction(() async {
      final v = await db.q1('SELECT * FROM vouchers WHERE id=?', [id]);
      if (v == null) throw AppException('السند غير موجود');
      if (v['status'] == 'cancelled') throw AppException('السند ملغى مسبقاً');
      await acc.reverse(
        'voucher',
        id,
        DateTime.now().toIso8601String().substring(0, 10),
        'إلغاء ${_label(v['voucher_type'] as String)} ${v['fiscal_year']}-${v['number']}',
      );
      await db.upd(
        "UPDATE vouchers SET status='cancelled', cancelled_at=? WHERE id=?",
        [DateTime.now().toIso8601String(), id],
      );
      await acc.audit('cancel', 'voucher', id, newData: {'reason': reason});
    });
  }

  /// Daily cashbox closing: compares book vs actual; posts adjustment for any difference.
  Future<int> closeCashbox(
    String date,
    int cashboxId,
    int actual, {
    String? notes,
  }) async {
    session()?.require('treasury:add');
    return db.transaction(() async {
      final book = await acc.cashboxBalance(cashboxId);
      final diff = actual - book;
      if (diff != 0) {
        final box = await _box(cashboxId);
        final base = await acc.baseCurrency();
        final rate = box['currency_code'] == base
            ? Fx.rScale
            : (await db.q1(
                    'SELECT rate_to_base FROM exchange_rates WHERE currency_code=? ORDER BY date DESC,id DESC LIMIT 1',
                    [box['currency_code']],
                  ))?['rate_to_base']
                  as int?;
        if (rate == null) throw AppException('أدخل سعر الصرف أولاً');
        await create(
          VoucherInput(
            type: 'adjustment',
            date: date,
            cashboxId: cashboxId,
            amount: diff.abs(),
            rate: rate,
            direction: diff > 0 ? 1 : -1,
            description: 'تسوية إغلاق الصندوق',
          ),
        );
      }
      final id = await db.ins(
        'INSERT INTO cash_closings(date,cashbox_id,book_balance,actual_balance,diff,notes,user_id,ts) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(date,cashbox_id) DO UPDATE SET book_balance=excluded.book_balance, actual_balance=excluded.actual_balance, diff=excluded.diff, notes=excluded.notes, ts=excluded.ts',
        [
          date,
          cashboxId,
          book,
          actual,
          diff,
          notes,
          acc.userId,
          DateTime.now().toIso8601String(),
        ],
      );
      return id;
    });
  }

  // ---- opening balances ----
  Future<void> openCashbox(
    int cashboxId,
    int amount,
    int rate,
    String date,
  ) async {
    if (amount <= 0) return;
    await db.transaction(() async {
      final box = await _box(cashboxId);
      await db.upd('UPDATE cashboxes SET opening_balance=? WHERE id=?', [
        amount,
        cashboxId,
      ]);
      await acc.post(
        date: date,
        sourceType: 'opening_cash',
        sourceId: cashboxId,
        description: 'رصيد افتتاحي ${box['name']}',
        checkPeriod: false,
        lines: [
          JLine.dr(
            '1010',
            amount,
            currency: box['currency_code'] as String,
            rate: rate,
            cashboxId: cashboxId,
          ),
          JLine.cr(
            '3900',
            amount,
            currency: box['currency_code'] as String,
            rate: rate,
          ),
        ],
      );
    });
  }

  /// receivable/payable per currency: {cur: (rate, receivable, payable)}
  Future<void> openContact(
    int contactId,
    Map<String, ({int rate, int receivable, int payable})> bal,
    String date,
  ) async {
    await db.transaction(() async {
      final lines = <JLine>[];
      for (final e in bal.entries) {
        await db.ins(
          'INSERT INTO contact_openings(contact_id,currency_code,receivable,payable) VALUES(?,?,?,?) ON CONFLICT DO UPDATE SET receivable=excluded.receivable,payable=excluded.payable',
          [contactId, e.key, e.value.receivable, e.value.payable],
        );
        if (e.value.receivable > 0) {
          lines.addAll([
            JLine.dr(
              '1200',
              e.value.receivable,
              currency: e.key,
              rate: e.value.rate,
              contactId: contactId,
            ),
            JLine.cr(
              '3900',
              e.value.receivable,
              currency: e.key,
              rate: e.value.rate,
            ),
          ]);
        }
        if (e.value.payable > 0) {
          lines.addAll([
            JLine.cr(
              '2100',
              e.value.payable,
              currency: e.key,
              rate: e.value.rate,
              contactId: contactId,
            ),
            JLine.dr(
              '3900',
              e.value.payable,
              currency: e.key,
              rate: e.value.rate,
            ),
          ]);
        }
      }
      if (lines.isNotEmpty)
        await acc.post(
          date: date,
          sourceType: 'opening_contact',
          sourceId: contactId,
          description: 'رصيد افتتاحي حساب',
          checkPeriod: false,
          lines: lines,
        );
    });
  }
}
