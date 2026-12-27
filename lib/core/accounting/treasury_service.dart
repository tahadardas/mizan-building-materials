import 'policies.dart';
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
    this.prepayment = false,
    this.partnerCode,
    this.accountCode,
  });
  final bool prepayment;

  /// Current account of the partner who adds capital or draws; null for the
  /// shared capital and drawings accounts.
  final String? partnerCode;

  /// For «سند على حساب»: the account of the chart the cash is received from
  /// or paid to; null is the cashbox differences account.
  final String? accountCode;
  final String type, date;
  final int cashboxId, amount, rate;
  final int? contactId, employeeId, expenseTypeId, equipmentId, toCashboxId;
  final int toAmount, toRate, debtAmount, direction;
  final String? debtCurrency, description, requestKey;

  /// Stable digest of every business field (used with requestKey).
  String get hash => [
    type,
    date,
    cashboxId,
    amount,
    rate,
    contactId,
    employeeId,
    expenseTypeId,
    equipmentId,
    toCashboxId,
    toAmount,
    toRate,
    debtCurrency,
    debtAmount,
    direction,
    (description ?? '').trim(),
    prepayment,
    ?partnerCode,
    ?accountCode,
  ].join('|');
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

  /// Multi-line voucher: every line becomes its own ledger voucher, all inside
  /// ONE transaction (all saved or none).
  Future<List<int>> createBatch(List<VoucherInput> lines) async {
    if (lines.isEmpty) throw AppException('أضف سطراً واحداً على الأقل');
    return db.transaction(() async {
      final ids = <int>[];
      for (final v in lines) {
        ids.add(await create(v));
      }
      return ids;
    });
  }

  /// Edit a posted voucher as itself (same number, nothing reversed left to
  /// see), in one transaction: nothing changes if the new data is rejected.
  /// The cash rule is checked on the end state (correcting a receipt that was
  /// already spent stays possible).
  Future<int> replace(
    int oldId,
    VoucherInput v, {
    required String reason,
  }) => db.transaction(() async {
    final why = AccountingService.needReason(reason);
    final old = await db.q1('SELECT * FROM vouchers WHERE id=?', [oldId]);
    if (old == null) throw AppException('السند غير موجود');
    if (await db.q1(
          'SELECT 1 FROM cheques WHERE voucher_id=? OR settle_voucher_id=?',
          [oldId, oldId],
        ) !=
        null) {
      throw AppException(
        'هذا السند تابع لشيك؛ غيّره من دفتر الشيكات (ألغِه ثم سجّل الشيك من جديد)',
      );
    }
    final boxes = await acc.cashLows([
      ?(old['cashbox_id'] as int?),
      ?(old['to_cashbox_id'] as int?),
      v.cashboxId,
      ?v.toCashboxId,
    ]);
    final id = await acc.rewriting(() => acc.editInPlace(
      table: 'vouchers',
      source: 'voucher',
      docType: old['voucher_type'] as String,
      id: oldId,
      reason: why,
      cancelOld: () => cancel(
        oldId,
        'تعديل: $why',
        reverseDate: old['date'] as String,
        checkCash: false,
      ),
      create: () => create(v),
    ));
    if (old['voucher_type'] == 'advance') {
      await _advanceLeft(
        old['employee_id'] as int,
        old['currency_code'] as String,
      );
    }
    await acc.assertCash([
      ?(old['cashbox_id'] as int?),
      ?(old['to_cashbox_id'] as int?),
      v.cashboxId,
      ?v.toCashboxId,
    ], boxes);
    return id;
  });

  /// Removes a voucher as if it was never recorded; it goes to the bin.
  Future<void> delete(int id) => db.transaction(() async {
    final v = await db.q1('SELECT * FROM vouchers WHERE id=?', [id]);
    if (v == null) throw AppException('السند غير موجود');
    session().need('treasury:cancel');
    final boxes = await acc.cashLows([
      ?(v['cashbox_id'] as int?),
      ?(v['to_cashbox_id'] as int?),
    ]);
    await acc.discard(
      table: 'vouchers',
      source: 'voucher',
      id: id,
      // the owner erases a mistaken expense for good; other vouchers are
      // cancelled
      postedToo: v['voucher_type'] == 'expense',
      cancelOld: () =>
          cancel(id, 'حذف', reverseDate: v['date'] as String, checkCash: false),
    );
    await acc.assertCash([
      ?(v['cashbox_id'] as int?),
      ?(v['to_cashbox_id'] as int?),
    ], boxes);
  });

  Future<int> create(VoucherInput v) async {
    session().need('treasury.${v.type}');
    if (v.amount <= 0) throw AppException('المبلغ يجب أن يكون أكبر من صفر');
    return db.transaction(() async {
      if (v.requestKey != null) {
        final ex = await db.q1(
          'SELECT id,request_hash FROM vouchers WHERE request_key=?',
          [v.requestKey],
        );
        if (ex != null) {
          if (ex['request_hash'] != null && ex['request_hash'] != v.hash) {
            throw AppException('مفتاح الطلب مستخدم سابقاً ببيانات مختلفة');
          }
          return ex['id'] as int;
        }
      }
      await acc.checkPeriodOpen(v.date);
      if (v.partnerCode != null &&
          await db.q1(
                "SELECT 1 FROM accounts WHERE code=? AND type='equity' AND code LIKE '33__'",
                [v.partnerCode],
              ) ==
              null) {
        throw AppException('حساب الشريك غير موجود');
      }
      // only accounts added to the chart by hand: the others carry parties,
      // stock or wages that a bare voucher would leave out of step
      if (v.accountCode != null &&
          (v.type != 'adjustment' ||
              await db.q1(
                    "SELECT 1 FROM accounts WHERE code=? AND is_system=0 AND type<>'expense' AND code NOT LIKE '33%'",
                    [v.accountCode],
                  ) ==
                  null)) {
        throw AppException('هذا الحساب لا يقبل سنداً مباشراً');
      }
      final box = await _box(v.cashboxId);
      final cur = box['currency_code'] as String;
      final base = await acc.baseCurrency();
      if (cur == base && v.rate != Fx.rScale)
        throw AppException('سعر صرف العملة المحاسبية = 1');
      final year = acc.fiscalYear(v.date);
      final no = await acc.nextNumber(v.type, year);
      final dcur = v.debtCurrency ?? cur;
      final damt = (v.type == 'receipt' && v.contactId != null ||
              v.type == 'payment')
          ? (dcur == cur ? v.amount : v.debtAmount)
          : 0;
      final id = await db.ins(
        'INSERT INTO vouchers(voucher_type,number,fiscal_year,date,status,cashbox_id,currency_code,amount,rate,contact_id,employee_id,expense_type_id,equipment_id,to_cashbox_id,to_amount,to_rate,debt_currency,debt_amount,direction,description,request_key,request_hash,created_by,created_at) '
        "VALUES(?,?,?,?,'posted',?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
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
          v.requestKey == null ? null : v.hash,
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
        case 'receipt' when v.contactId == null && v.employeeId != null:
          // a worker hands back part of an advance, at what it cost
          final back = await acc.carry(
            account: '1300',
            employeeId: v.employeeId,
            cur: cur,
            amt: v.amount,
            debitNormal: true,
            what: 'سلفة',
            asOf: v.date,
          );
          lines.addAll([
            cashDr(),
            JLine.cr(
              '1300',
              v.amount,
              currency: cur,
              baseOverride: back,
              employeeId: v.employeeId,
              rate: Fx.mulDiv(back, Fx.rScale, v.amount),
            ),
          ]);
          _fx(lines, cashBase - back, base);
        case 'receipt':
          if (v.contactId == null) throw AppException('حدد الزبون');
          if (damt <= 0) throw AppException('حدد مبلغ الدين المسدد');
          final carry = v.prepayment
              ? cashBase
              : await acc.carry(
                  account: '1200',
                  contactId: v.contactId,
                  cur: dcur,
                  amt: damt,
                  debitNormal: true,
                  what: 'دين للزبون',
                  asOf: v.date,
                  excessBase: cashBase,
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
          final carry = v.prepayment
              ? cashBase
              : await acc.carry(
                  account: '2100',
                  contactId: v.contactId,
                  cur: dcur,
                  amt: damt,
                  debitNormal: false,
                  what: 'دين للمورد',
                  asOf: v.date,
                  excessBase: cashBase,
                );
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
          final code = await acc.expenseAccount(
            v.expenseTypeId!,
            et!['category'] as String,
          );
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
          // What is paid beyond everything the worker has earned is earned by
          // this payment: a wage expense, credited and settled at once. Wages
          // dated after the voucher are already booked, so paying them early
          // adds no expense.
          final capped = await acc.allows(Policy.wageCap);
          var excess = 0;
          if (!capped) {
            final owed = await db.scalarInt(
              'SELECT COALESCE(SUM(l.credit_orig-l.debit_orig),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code=? AND l.employee_id=? AND l.currency_code=?',
              ['2200', v.employeeId, cur],
            );
            excess = v.amount - (owed < 0 ? 0 : owed);
            if (excess < 0) excess = 0;
          }
          final excessBase = Fx.mulDiv(cashBase, excess, v.amount);
          var carry = excessBase;
          if (v.amount > excess) {
            try {
              carry += await acc.carry(
                account: '2200',
                employeeId: v.employeeId,
                cur: cur,
                amt: v.amount - excess,
                debitNormal: false,
                what: 'أجر للعامل',
                asOf: v.date,
                excessBase: capped ? null : cashBase - excessBase,
                overpay: !capped,
              );
            } on AppException catch (e) {
              throw AppException(
                '${e.message}\nدفع أكثر من الأجر المستحق ممنوع من «السياسات».',
              );
            }
          }
          lines.addAll([
            if (excess > 0) ...[
              JLine.dr(
                '5200',
                excess,
                currency: cur,
                baseOverride: excessBase,
                employeeId: v.employeeId,
              ),
              JLine.cr(
                '2200',
                excess,
                currency: cur,
                baseOverride: excessBase,
                employeeId: v.employeeId,
              ),
            ],
            JLine.dr(
              '2200',
              v.amount,
              currency: cur,
              baseOverride: carry,
              employeeId: v.employeeId,
            ),
            cashCr(),
          ]);
          _fx(lines, carry - cashBase, base);
        case 'capital':
          lines.addAll([
            cashDr(),
            JLine.cr(
              v.partnerCode ?? '3100',
              v.amount,
              currency: cur,
              rate: v.rate,
            ),
          ]);
        case 'drawing':
          lines.addAll([
            JLine.dr(
              v.partnerCode ?? '3200',
              v.amount,
              currency: cur,
              rate: v.rate,
            ),
            cashCr(),
          ]);
        case 'adjustment':
          if (v.direction >= 0) {
            lines.addAll([
              cashDr(),
              JLine.cr(
                v.accountCode ?? '5700',
                v.amount,
                currency: cur,
                rate: v.rate,
              ),
            ]);
          } else {
            lines.addAll([
              JLine.dr(
                v.accountCode ?? '5700',
                v.amount,
                currency: cur,
                rate: v.rate,
              ),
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
          // same currency: the box's book value moves as is (no gain/loss)
          final moved = await acc.cashBookValue(
            v.cashboxId,
            cur,
            v.amount,
            v.date,
          );
          lines.addAll([
            JLine.dr(
              '1010',
              v.amount,
              currency: cur,
              rate: v.rate,
              baseOverride: moved,
              cashboxId: v.toCashboxId,
            ),
            JLine.cr(
              '1010',
              v.amount,
              currency: cur,
              rate: v.rate,
              baseOverride: moved,
              cashboxId: v.cashboxId,
            ),
          ]);
        case 'exchange':
          final to = await _box(v.toCashboxId ?? -1);
          final tcur = to['currency_code'] as String;
          if (tcur == cur) throw AppException('الصرافة بين عملتين مختلفتين');
          if (v.toAmount <= 0) throw AppException('حدد المبلغ المستلم');
          final inBase = Fx.toBase(v.toAmount, v.toRate);
          final outBook = await acc.carry(
            account: '1010',
            cashboxId: v.cashboxId,
            cur: cur,
            amt: v.amount,
            debitNormal: true,
            what: 'رصيد الصندوق',
            asOf: v.date,
          );
          lines.addAll([
            JLine.dr(
              '1010',
              v.toAmount,
              currency: tcur,
              rate: v.toRate,
              baseOverride: inBase,
              cashboxId: v.toCashboxId,
            ),
            JLine.cr(
              '1010',
              v.amount,
              currency: cur,
              baseOverride: outBook,
              cashboxId: v.cashboxId,
            ),
          ]);
          // Book value of the outgoing foreign cash vs value received.
          _fx(lines, inBase - outBook, base);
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
        'adjustment': 'سند على حساب',
      }[t] ??
      t;

  Future<int> _advanceBalance(int employee, String cur) async => db.scalarInt(
    "SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE a.code='1300' AND l.employee_id=? AND l.currency_code=?",
    [employee, cur],
  );

  Future<void> _advanceLeft(int employee, String cur) async {
    if (await _advanceBalance(employee, cur) < 0) {
      throw AppException(
        'لا يمكن إلغاء السلفة: خُصمت من الأجور أو استُردت. ألغِ ذلك أولاً.',
      );
    }
  }

  Future<void> cancel(
    int id,
    String reason, {
    String? reverseDate,
    bool viaClosing = false,
    bool viaCheque = false,
    bool checkCash = true,
  }) async {
    AccountingService.needReason(reason);
    session().need('treasury:cancel');
    await db.transaction(() async {
      final v = await db.q1('SELECT * FROM vouchers WHERE id=?', [id]);
      if (v == null) throw AppException('السند غير موجود');
      if (v['status'] == 'cancelled') throw AppException('السند ملغى مسبقاً');
      if (!viaClosing &&
          await db.scalarInt(
                "SELECT COUNT(*) FROM cash_closings WHERE adjustment_voucher_id=? AND status='active'",
                [id],
              ) >
              0) {
        throw AppException(
          'هذا السند مرتبط بإغلاق صندوق فعّال؛ ألغِ الإغلاق من شاشة الصندوق',
        );
      }
      final cheque = viaCheque
          ? null
          : await db.q1(
              'SELECT * FROM cheques WHERE voucher_id=? OR settle_voucher_id=?',
              [id, id],
            );
      if (cheque != null) {
        if (cheque['settle_voucher_id'] == id) {
          // taking back the collection or payment: it is waiting again
          await db.upd(
            "UPDATE cheques SET status='pending', settle_voucher_id=NULL WHERE id=?",
            [cheque['id']],
          );
        } else if (cheque['status'] != 'pending') {
          throw AppException(
            'هذا السند لشيك تم تحصيله أو صرفه؛ ألغِ سند التحصيل أولاً',
          );
        }
      }
      await acc.reverse(
        'voucher',
        id,
        reverseDate ?? await acc.reversalDate('voucher', id),
        'إلغاء ${_label(v['voucher_type'] as String)} ${v['fiscal_year']}-${v['number']}',
        checkCash: checkCash,
      );
      // an advance already taken out of wages cannot be taken back
      if (v['voucher_type'] == 'advance' && !acc.isRewriting) {
        await _advanceLeft(v['employee_id'] as int, v['currency_code'] as String);
      }
      await db.upd(
        "UPDATE vouchers SET status='cancelled', cancelled_at=? WHERE id=?",
        [DateTime.now().toIso8601String(), id],
      );
      await acc.audit('cancel', 'voucher', id, newData: {'reason': reason});
    });
  }

  /// Cashbox closing as of [date]: compares the book balance up to the END of
  /// that date with the counted cash; any difference becomes a linked
  /// adjustment voucher (with a mandatory reason). A closed date can only be
  /// re-closed after [cancelClosing].
  Future<int> closeCashbox(
    String date,
    int cashboxId,
    int actual, {
    String? notes,
    String? reason,
  }) async {
    session().need('treasury.close');
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date)) {
      throw AppException('تاريخ غير صالح');
    }
    if (actual < 0) throw AppException('الرصيد الفعلي لا يمكن أن يكون سالباً');
    return db.transaction(() async {
      await acc.checkPeriodOpen(date);
      final box = await _box(cashboxId);
      final old = await db.q1(
        'SELECT * FROM cash_closings WHERE date=? AND cashbox_id=?',
        [date, cashboxId],
      );
      if (old != null && old['status'] == 'active') {
        throw AppException(
          'تم إغلاق هذا الصندوق بتاريخ $date مسبقاً. ألغِ الإغلاق السابق أولاً ثم أعد الإغلاق.',
        );
      }
      final book = await acc.cashboxBalance(cashboxId, asOf: date);
      final diff = actual - book;
      if (diff != 0 && (reason == null || reason.trim().isEmpty)) {
        throw AppException('اكتب سبب الفرق بين الرصيد الدفتري والفعلي');
      }
      int? vid;
      if (diff != 0) {
        final base = await acc.baseCurrency();
        final cur = box['currency_code'] as String;
        final rate = cur == base
            ? Fx.rScale
            : (await db.q1(
                    'SELECT rate_to_base FROM exchange_rates WHERE currency_code=? AND date<=? ORDER BY date DESC,id DESC LIMIT 1',
                    [cur, date],
                  ))?['rate_to_base']
                  as int?;
        if (rate == null)
          throw AppException('أدخل سعر صرف $cur بتاريخ $date أولاً');
        acc.closingWork = true;
        vid = await create(
          VoucherInput(
            type: 'adjustment',
            date: date,
            cashboxId: cashboxId,
            amount: diff.abs(),
            rate: rate,
            direction: diff > 0 ? 1 : -1,
            description: 'تسوية إغلاق الصندوق: ${reason!.trim()}',
          ),
        ).whenComplete(() => acc.closingWork = false);
      }
      final now = DateTime.now().toIso8601String();
      int id;
      if (old != null) {
        id = old['id'] as int;
        await db.upd(
          "UPDATE cash_closings SET book_balance=?,actual_balance=?,diff=?,notes=?,reason=?,adjustment_voucher_id=?,status='active',user_id=?,ts=? WHERE id=?",
          [book, actual, diff, notes, reason, vid, acc.userId, now, id],
        );
      } else {
        id = await db.ins(
          'INSERT INTO cash_closings(date,cashbox_id,book_balance,actual_balance,diff,notes,reason,adjustment_voucher_id,user_id,ts) VALUES(?,?,?,?,?,?,?,?,?,?)',
          [
            date,
            cashboxId,
            book,
            actual,
            diff,
            notes,
            reason,
            vid,
            acc.userId,
            now,
          ],
        );
      }
      await acc.audit(
        'close',
        'cash_closing',
        id,
        newData: {'date': date, 'diff': diff},
      );
      return id;
    });
  }

  /// Cancels a closing and its adjustment voucher so the date can be closed again.
  Future<void> cancelClosing(int closingId, String reason) async {
    session().need('treasury.close');
    if (reason.trim().isEmpty) throw AppException('اكتب سبب إلغاء الإغلاق');
    await db.transaction(() async {
      final c = await db.q1('SELECT * FROM cash_closings WHERE id=?', [
        closingId,
      ]);
      if (c == null || c['status'] != 'active')
        throw AppException('الإغلاق غير فعال');
      final vid = c['adjustment_voucher_id'] as int?;
      final cdate = c['date'] as String;
      // The reversal is dated at the closing date so a re-closing of that date
      // does not count the adjustment twice; a closed period is never edited.
      try {
        await acc.checkPeriodOpen(cdate);
      } on AppException {
        throw AppException(
          'فترة الإغلاق $cdate مغلقة محاسبياً؛ لا يمكن إلغاء الإغلاق. أنشئ مستند تصحيح بتاريخ في فترة مفتوحة.',
        );
      }
      if (vid != null) {
        acc.closingWork = true;
        await cancel(
          vid,
          'إلغاء إغلاق صندوق: $reason',
          reverseDate: cdate,
          viaClosing: true,
        ).whenComplete(() => acc.closingWork = false);
      }
      await db.upd("UPDATE cash_closings SET status='cancelled' WHERE id=?", [
        closingId,
      ]);
      await acc.audit(
        'cancel',
        'cash_closing',
        closingId,
        newData: {'reason': reason},
      );
    });
  }

  // ---- opening balances ----
  /// Takes back the opening balance of a cash box ('opening_cash') or a party
  /// ('opening_contact'), so it can be entered again. The entry stays in the
  /// journal beside one that undoes it.
  Future<void> removeOpening(
    String source,
    int id, {
    required String reason,
  }) async {
    session().need(
      source == 'opening_cash' ? 'treasury:cancel' : 'contacts:edit',
    );
    await db.transaction(() async {
      final cash = source == 'opening_cash';
      final boxes = cash ? await acc.cashLows([id]) : null;
      await _takeBackOpening(source, id, reason);
      if (cash) await acc.assertCash([id], boxes!);
    });
  }

  Future<void> _takeBackOpening(String source, int id, String reason) async {
    final why = AccountingService.needReason(reason);
    final was = await acc.entriesOf(source, id);
    if (was.isEmpty) throw AppException('لا رصيد افتتاحي مسجل');
    for (final e in was) {
      await acc.checkPeriodOpen(e['date'] as String);
    }
    await acc.supersede(source, id, why: why);
    if (source == 'opening_cash') {
      await db.upd('UPDATE cashboxes SET opening_balance=0 WHERE id=?', [id]);
    } else {
      await db.upd('DELETE FROM contact_openings WHERE contact_id=?', [id]);
    }
    await acc.audit(
      'delete',
      source,
      id,
      oldData: {'entries': was},
      newData: {'reason': why},
    );
  }

  /// Sets a cash box's opening balance, replacing the one it has; 0 removes it.
  /// Replacing one needs a [reason].
  Future<void> setCashOpening(
    int cashboxId,
    int amount,
    int rate,
    String date, {
    String reason = '',
  }) async {
    session().need('treasury:cancel');
    await db.transaction(() async {
      final boxes = await acc.cashLows([cashboxId]);
      final has = await db.scalarInt(
        "SELECT COUNT(*) FROM journal_entries WHERE source_type='opening_cash' AND source_id=?",
        [cashboxId],
      );
      if (has > 0) {
        await _takeBackOpening('opening_cash', cashboxId, reason);
      }
      await openCashbox(cashboxId, amount, rate, date);
      // money already spent from the box must still be covered
      await acc.assertCash([cashboxId], boxes);
    });
  }

  Future<void> openCashbox(
    int cashboxId,
    int amount,
    int rate,
    String date,
  ) async {
    if (amount <= 0) return;
    await db.transaction(() async {
      await acc.checkPeriodOpen(date);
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
      await acc.checkPeriodOpen(date);
      if (await db.q1(
            "SELECT 1 FROM journal_entries WHERE source_type='opening_contact' AND source_id=?",
            [contactId],
          ) !=
          null) {
        throw AppException('للطرف رصيد افتتاحي مسجل؛ احذفه أولاً ثم أدخله');
      }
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
