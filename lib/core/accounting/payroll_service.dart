import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

class PayrollCalc {
  PayrollCalc({
    required this.fullDays,
    required this.halfDays,
    required this.absentDays,
    required this.overtime,
    required this.shortHours,
    required this.dayWage,
    required this.hourWage,
    required this.base,
    required this.overtimePay,
    required this.absenceDeduction,
    required this.hoursDeduction,
    required this.advanceBalance,
    this.scheduledDays = 0,
    this.missingDates = const [],
    this.wage = 0,
  });
  final int scheduledDays;

  /// The wage this period is paid at.
  final int wage;

  /// Scheduled working days with no attendance record (must be fixed before posting).
  final List<String> missingDates;
  final int fullDays,
      halfDays,
      absentDays,
      overtime,
      shortHours,
      dayWage,
      hourWage,
      base,
      overtimePay,
      absenceDeduction,
      hoursDeduction,
      advanceBalance;
  int earnedBefore(int bonus, int other) =>
      base + overtimePay - absenceDeduction - hoursDeduction + bonus - other;
}

class PayrollService {
  PayrollService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  static int daysBetween(String a, String b) =>
      DateTime.parse(b).difference(DateTime.parse(a)).inDays + 1;

  Future<bool> _locked(int employeeId, String date) async =>
      (await db.scalarInt(
        "SELECT COUNT(*) FROM payroll_entries WHERE employee_id=? AND status='posted' AND ? BETWEEN start_date AND end_date",
        [employeeId, date],
      )) >
      0;

  Future<void> setAttendance(
    int employeeId,
    String date,
    String status, {
    int overtime = 0,
    int late = 0,
    int short = 0,
    String? notes,
  }) async {
    session().need('attendance.manage');
    if (!['full', 'half', 'absent'].contains(status))
      throw AppException('حالة دوام غير صحيحة');
    if (overtime < 0 || late < 0 || short < 0) {
      throw AppException('ساعات الدوام لا يمكن أن تكون سالبة');
    }
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date)) {
      throw AppException('تاريخ غير صالح');
    }
    await acc.checkPeriodOpen(date);
    if (await _locked(employeeId, date))
      throw AppException('لا يمكن تعديل الدوام: الفترة محتسبة في كشف أجور');
    final e = await db.q1(
      'SELECT active, hire_date FROM employees WHERE id=?',
      [employeeId],
    );
    if (e == null || e['active'] != 1) throw AppException('العامل غير فعال');
    final hire = e['hire_date'] as String?;
    if (hire != null && hire.isNotEmpty && date.compareTo(hire) < 0) {
      throw AppException('التاريخ قبل تاريخ مباشرة العامل');
    }
    if (status == 'absent') {
      overtime = 0;
      late = 0;
      short = 0; // never double-deduct an absent day
    }
    if (status == 'half') {
      late = 0;
      short = 0; // a half day is already deducted
    }
    await db.ins(
      'INSERT INTO attendance(employee_id,date,status,overtime_hours,late_hours,short_hours,notes) VALUES(?,?,?,?,?,?,?) ON CONFLICT(employee_id,date) DO UPDATE SET status=excluded.status,overtime_hours=excluded.overtime_hours,late_hours=excluded.late_hours,short_hours=excluded.short_hours,notes=excluded.notes',
      [employeeId, date, status, overtime, late, short, notes],
    );
    await acc.audit(
      'attendance',
      'attendance',
      employeeId,
      newData: {
        'date': date,
        'status': status,
        'ot': overtime,
        'late': late,
        'short': short,
      },
    );
  }

  Future<PayrollCalc> calculate(
    int employeeId,
    String start,
    String end,
  ) async {
    final e = await db.q1('SELECT * FROM employees WHERE id=?', [employeeId]);
    if (e == null) throw AppException('عامل غير موجود');
    if (end.compareTo(start) < 0)
      throw AppException('نهاية الفترة قبل بدايتها');
    // a period that ended before a raise is paid at the wage of that time
    final before = await db.q1(
      'SELECT wage FROM wage_history WHERE employee_id=? AND until>? ORDER BY until, id LIMIT 1',
      [employeeId, end],
    );
    final wage = (before?['wage'] ?? e['wage']) as int;
    final wd = e['workdays_per_week'] as int;
    final hpd = e['hours_per_day'] as int;
    final mode = (e['pay_mode'] ?? e['pay_system']) as String;
    final weekly = mode == 'weekly';
    final monthly = mode == 'monthly', byTrip = mode == 'trip';
    if (wd < 1 || wd > 7) throw AppException('أيام العمل الأسبوعية غير صحيحة');
    // day wage / hour wage (display + deductions); the weekly base is computed
    // once from the weekly wage so a full week is EXACTLY the weekly wage.
    final day = byTrip
        ? 0
        : monthly
        ? Fx.mulDiv(wage, 1, 30)
        : weekly
        ? Fx.mulDiv(wage, 1, wd)
        : wage;
    final hour = Fx.mulDiv(day, Fx.qScale, hpd);
    final off = <int>{
      for (final x in ((e['off_days'] as String?) ?? '5').split(','))
        if (int.tryParse(x.trim()) != null) int.parse(x.trim()),
    };
    // scheduled working days = calendar days minus weekly off days (1=Mon..7=Sun)
    final sched = <String>[];
    final s0 = DateTime.parse(start), e0 = DateTime.parse(end);
    final hire = (e['hire_date'] as String?) ?? '';
    for (var d = s0; !d.isAfter(e0); d = d.add(const Duration(days: 1))) {
      final iso = d.toIso8601String().substring(0, 10);
      if (off.contains(d.weekday)) continue;
      if (hire.isNotEmpty && iso.compareTo(hire) < 0) continue;
      sched.add(iso);
    }
    final recs = await db.q(
      'SELECT date,status,overtime_hours,late_hours,short_hours FROM attendance WHERE employee_id=? AND date BETWEEN ? AND ?',
      [employeeId, start, end],
    );
    final have = {for (final r in recs) r['date'] as String};
    // a monthly salary or pay by the trip does not depend on attendance
    final missing = [
      if (!monthly && !byTrip)
        for (final d in sched)
          if (!have.contains(d)) d,
    ];
    var f = 0, h = 0, ab = 0, ot = 0, sh = 0;
    final schedSet = sched.toSet();
    for (final r in recs) {
      final st = r['status'];
      if (!schedSet.contains(r['date'])) {
        // weekly holiday (or before hire): never a regular day, never an
        // absence/deduction. Work on a holiday is paid as overtime hours.
        final wdIso = DateTime.parse(r['date'] as String).weekday;
        if (off.contains(wdIso)) {
          if (st == 'full') ot += hpd;
          if (st == 'half') ot += hpd ~/ 2;
          ot += r['overtime_hours'] as int;
        }
        continue;
      }
      if (st == 'full') f++;
      if (st == 'half') h++;
      if (st == 'absent') ab++;
      ot += r['overtime_hours'] as int;
      // short/late hours never apply on absent days or together with a half day
      if (st == 'full')
        sh += (r['late_hours'] as int) + (r['short_hours'] as int);
    }
    final days = daysBetween(start, end);
    int base, absDed;
    if (byTrip) {
      // earned on the purchase invoices, nothing to add here
      base = 0;
      absDed = 0;
    } else if (monthly) {
      // each calendar month's share; a whole month is exactly the salary
      base = 0;
      var d = hire.isNotEmpty && hire.compareTo(start) > 0
          ? DateTime.parse(hire)
          : s0;
      while (!d.isAfter(e0)) {
        final last = DateTime(d.year, d.month + 1, 0).day;
        var to = DateTime(d.year, d.month, last);
        if (to.isAfter(e0)) to = DateTime(e0.year, e0.month, e0.day);
        base += Fx.mulDiv(wage, to.day - d.day + 1, last);
        d = DateTime(d.year, d.month + 1, 1);
      }
      absDed = Fx.mulDiv(wage, ab, 30) + Fx.mulDiv(wage, h, 60);
    } else if (weekly) {
      base = Fx.mulDiv(wage, sched.length, wd);
      absDed = Fx.mulDiv(wage, ab, wd) + Fx.mulDiv(wage, h, 2 * wd);
    } else {
      base = f * day + Fx.mulDiv(h, day, 2);
      absDed = 0;
    }
    // deducted hours can never exceed the scheduled hours
    final maxShort = Fx.mulDiv(sched.length, hpd, 1);
    if (sh > maxShort) sh = maxShort;
    if (days < 1) throw AppException('فترة غير صحيحة');
    // what stood at the end of the period, less what has been taken back since
    final advRow = await db.q1(
      'SELECT COALESCE(SUM(CASE WHEN je.date<=? THEN l.debit_orig-l.credit_orig END),0) then_, COALESCE(SUM(l.debit_orig-l.credit_orig),0) now_ FROM journal_lines l JOIN journal_entries je ON je.id=l.entry_id WHERE l.account_id=? AND l.employee_id=? AND l.currency_code=?',
      [end, await acc.accountId('1300'), employeeId, e['currency_code']],
    );
    final then_ = advRow!['then_'] as int, now_ = advRow['now_'] as int;
    final adv = then_ < now_ ? then_ : now_;
    return PayrollCalc(
      wage: wage,
      fullDays: f,
      halfDays: h,
      absentDays: ab,
      overtime: ot,
      shortHours: sh,
      dayWage: day,
      hourWage: hour,
      base: base,
      overtimePay: Fx.mulDiv(ot, hour, Fx.qScale),
      absenceDeduction: absDed,
      hoursDeduction: Fx.mulDiv(sh, hour, Fx.qScale),
      advanceBalance: adv,
      scheduledDays: sched.length,
      missingDates: missing,
    );
  }

  Future<int> post(
    int employeeId,
    String start,
    String end, {
    int bonus = 0,
    int otherDeduction = 0,
    int advanceDeduct = 0,
    required int rate,
  }) async {
    session().need('payroll.post');
    if (bonus < 0 || otherDeduction < 0 || advanceDeduct < 0) {
      throw AppException('لا يُسمح بمبالغ سالبة');
    }
    if (rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    return db.transaction(() async {
      final dup = await db.scalarInt(
        "SELECT COUNT(*) FROM payroll_entries WHERE employee_id=? AND status='posted' AND start_date<=? AND end_date>=?",
        [employeeId, end, start],
      );
      if (dup > 0)
        throw AppException(
          'تم احتساب أجور هذه الفترة (أو جزء منها) لهذا العامل مسبقاً',
        );
      final e = (await db.q1('SELECT * FROM employees WHERE id=?', [
        employeeId,
      ]))!;
      final cur = e['currency_code'] as String;
      // a worker who has left is still owed his last pay
      if (cur == await acc.baseCurrency() && rate != Fx.rScale) {
        throw AppException('سعر صرف العملة المحاسبية يساوي 1');
      }
      final c = await calculate(employeeId, start, end);
      if (c.missingDates.isNotEmpty) {
        throw AppException(
          'دوام غير مسجّل في ${c.missingDates.length} يوم عمل (أولها ${c.missingDates.first}). سجّل الدوام أولاً.',
        );
      }
      final earned = c.earnedBefore(bonus, otherDeduction);
      if (earned < 0) throw AppException('الخصومات أكبر من المستحقات');
      if (advanceDeduct < 0 ||
          advanceDeduct > earned ||
          advanceDeduct > (c.advanceBalance > 0 ? c.advanceBalance : 0))
        throw AppException('مبلغ السلفة المخصوم غير صحيح');
      final net = earned - advanceDeduct;
      await acc.checkPeriodOpen(end);
      final year = acc.fiscalYear(end);
      final no = await acc.nextNumber('payroll', year);
      final id = await db.ins(
        "INSERT INTO payroll_entries(number,fiscal_year,employee_id,start_date,end_date,currency_code,rate,pay_system,wage_snapshot,day_wage,hour_wage,workdays_per_week,hours_per_day,full_days,half_days,absent_days,overtime_hours,short_hours,base_pay,overtime_pay,absence_deduction,hours_deduction,bonus,other_deduction,earned,advance_deducted,net,created_by,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        [
          no,
          year,
          employeeId,
          start,
          end,
          cur,
          rate,
          e['pay_mode'] ?? e['pay_system'],
          c.wage,
          c.dayWage,
          c.hourWage,
          e['workdays_per_week'],
          e['hours_per_day'],
          c.fullDays,
          c.halfDays,
          c.absentDays,
          c.overtime,
          c.shortHours,
          c.base,
          c.overtimePay,
          c.absenceDeduction,
          c.hoursDeduction,
          bonus,
          otherDeduction,
          earned,
          advanceDeduct,
          net,
          acc.userId,
          DateTime.now().toIso8601String(),
        ],
      );
      // The advance leaves 1300 at its historical carrying value; the wage
      // expense is the sum of what is actually settled (net at today's rate +
      // advance at its original value) so no phantom balance remains.
      final advBase = advanceDeduct > 0
          ? await acc.carry(
              account: '1300',
              employeeId: employeeId,
              cur: cur,
              amt: advanceDeduct,
              debitNormal: true,
              what: 'سلفة',
              asOf: end,
            )
          : 0;
      final netBase = net > 0 ? Fx.toBase(net, rate) : 0;
      // Wage expense is recognised at the document rate (net + advance at that
      // rate); the advance leaves 1300 at its carrying value and the
      // difference is an exchange difference (5500), never wage expense.
      final advAtRate = advanceDeduct > 0 ? Fx.toBase(advanceDeduct, rate) : 0;
      final lines = <JLine>[
        JLine.dr(
          '5200',
          earned,
          currency: cur,
          baseOverride: netBase + advAtRate,
          employeeId: employeeId,
        ),
        if (advanceDeduct > 0)
          JLine.cr(
            '1300',
            advanceDeduct,
            currency: cur,
            baseOverride: advBase,
            employeeId: employeeId,
          ),
        if (net > 0)
          JLine.cr(
            '2200',
            net,
            currency: cur,
            baseOverride: netBase,
            employeeId: employeeId,
          ),
      ];
      final fxDiff =
          advAtRate - advBase; // >0: advance carried below its current value
      if (fxDiff > 0) {
        lines.add(
          JLine.cr(
            '5500',
            0,
            currency: await acc.baseCurrency(),
            baseOverride: fxDiff,
            memo: 'فرق صرف سلفة',
          ),
        );
      } else if (fxDiff < 0) {
        lines.add(
          JLine.dr(
            '5500',
            0,
            currency: await acc.baseCurrency(),
            baseOverride: -fxDiff,
            memo: 'فرق صرف سلفة',
          ),
        );
      }
      await acc.post(
        date: end,
        sourceType: 'payroll',
        sourceId: id,
        description: 'أجور ${e['name']} من $start إلى $end',
        lines: lines,
      );
      await acc.audit(
        'post',
        'payroll',
        id,
        newData: {'employee': employeeId, 'net': net},
      );
      return id;
    });
  }

  /// Removes a pay sheet; it goes to the bin and its days can be run again.
  Future<void> delete(int id) async {
    session().need('payroll.cancel');
    await acc.discard(
      table: 'payroll_entries',
      source: 'payroll',
      id: id,
      cancelOld: () => cancel(id, 'حذف'),
    );
  }

  /// The sheet itself takes the new content, atomically, under its number.
  Future<int> replace(
    int id,
    int employeeId,
    String start,
    String end, {
    int bonus = 0,
    int otherDeduction = 0,
    int advanceDeduct = 0,
    required int rate,
    required String reason,
  }) => acc.editInPlace(
    table: 'payroll_entries',
    source: 'payroll',
    docType: 'payroll',
    id: id,
    reason: reason,
    cancelOld: () => cancel(id, 'تعديل: $reason', editing: true),
    create: () => post(
      employeeId,
      start,
      end,
      bonus: bonus,
      otherDeduction: otherDeduction,
      advanceDeduct: advanceDeduct,
      rate: rate,
    ),
  );

  Future<void> cancel(int id, String reason, {bool editing = false}) async {
    AccountingService.needReason(reason);
    session().need('payroll.cancel');
    await db.transaction(() async {
      final p = await db.q1('SELECT * FROM payroll_entries WHERE id=?', [id]);
      if (p == null || p['status'] != 'posted')
        throw AppException('كشف الأجور غير قابل للإلغاء');
      final paid = await db.scalarInt(
        "SELECT COALESCE(SUM(amount),0) FROM vouchers WHERE voucher_type='wage' AND status='posted' AND employee_id=? AND currency_code=?",
        [p['employee_id'], p['currency_code']],
      );
      final due = await db.scalarInt(
        'SELECT COALESCE(SUM(credit_orig-debit_orig),0) FROM journal_lines WHERE account_id=? AND employee_id=? AND currency_code=?',
        [await acc.accountId('2200'), p['employee_id'], p['currency_code']],
      );
      if (!editing && paid > 0 && due < (p['net'] as int))
        throw AppException(
          'تم تسديد جزء من هذه الأجور؛ ألغِ سندات التسديد أولاً',
        );
      await acc.reverse(
        'payroll',
        id,
        await acc.reversalDate('payroll', id),
        'إلغاء كشف أجور',
      );
      await db.upd("UPDATE payroll_entries SET status='cancelled' WHERE id=?", [
        id,
      ]);
      await acc.audit('cancel', 'payroll', id, newData: {'reason': reason});
    });
  }

  /// Employee statement balances per currency: earned, advances, paid, remaining.
  Future<List<DRow>> balances(int employeeId) => db.q(
    "SELECT currency_code cur, "
    "COALESCE(SUM(CASE WHEN a.code='2200' THEN credit_orig-debit_orig END),0) wages_due, "
    "COALESCE(SUM(CASE WHEN a.code='1300' THEN debit_orig-credit_orig END),0) advances "
    "FROM journal_lines l JOIN accounts a ON a.id=l.account_id WHERE l.employee_id=? GROUP BY currency_code",
    [employeeId],
  );
}
