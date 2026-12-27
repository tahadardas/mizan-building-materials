import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';
import 'goods_receipt_service.dart';
import 'negative_stock_service.dart';

/// One expense reported by an employee against his custody.
class CustodyExpense {
  CustodyExpense({
    required this.amount,
    this.expenseTypeId,
    this.equipmentId,
    this.description,
    this.productId,
    this.unitId,
    this.qty = 0,
  });

  /// A purchase of goods for resale: adds stock at this cost instead of an expense.
  CustodyExpense.goods({
    required this.amount,
    required int this.productId,
    required int this.unitId,
    required this.qty,
    this.description,
  }) : expenseTypeId = null,
       equipmentId = null;

  final int amount;
  final int? expenseTypeId, equipmentId, productId, unitId;
  final int qty; // scaled by qScale, in [unitId]
  final String? description;
  bool get isGoods => productId != null;
}

/// "العهدة" (imprest): cash handed to an employee to buy goods/parts/expenses
/// for the center. Balance lives in account 1310 per employee and currency:
/// issue (Dr 1310 / Cr cashbox), expense (Dr expense / Cr 1310),
/// return (Dr cashbox / Cr 1310), reimburse (Dr 1310 / Cr cashbox, when the
/// employee spent more than he received).
class CustodyService {
  CustodyService(
    this.db,
    this.acc,
    this.inv,
    this.neg,
    this.goods,
    this.session,
  );
  final GoodsReceiptService goods;
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;
  final NegativeStockService neg;
  final Session? Function() session;

  static const labels = {
    'issue': 'صرف عهدة',
    'expense': 'مصروف من العهدة',
    'return': 'إرجاع للصندوق',
    'reimburse': 'تعويض الموظف',
  };

  Future<void> _ensureAccount() => db.ins(
    "INSERT OR IGNORE INTO accounts(code,name,type,is_system) VALUES('1310','عهد الموظفين','asset',1)",
  );

  Future<({int o, int b})> _bal(int emp, String cur) async {
    final r = await db.q1(
      'SELECT COALESCE(SUM(debit_orig-credit_orig),0) o, COALESCE(SUM(debit_base-credit_base),0) b FROM journal_lines WHERE account_id=? AND employee_id=? AND currency_code=?',
      [await acc.accountId('1310'), emp, cur],
    );
    return (o: r!['o'] as int, b: r['b'] as int);
  }

  /// Balance of the employee's custody (positive = employee holds our money).
  Future<int> balance(int emp, String cur) async {
    await _ensureAccount();
    return (await _bal(emp, cur)).o;
  }

  Future<DRow> _box(int id) async {
    final r = await db.q1('SELECT * FROM cashboxes WHERE id=?', [id]);
    if (r == null || r['active'] != 1) throw AppException('صندوق غير صالح');
    return r;
  }

  /// Duplicate-click protection: same key + same data returns the original id,
  /// same key + different data is refused. Runs inside the transaction.
  Future<int?> _dup(String? key, String hash) async {
    if (key == null) return null;
    final ex = await db.q1(
      'SELECT id,request_hash FROM custody_txns WHERE request_key=?',
      [key],
    );
    if (ex == null) return null;
    if (ex['request_hash'] != hash) {
      throw AppException('مفتاح الطلب مستخدم سابقاً ببيانات مختلفة');
    }
    return ex['id'] as int;
  }

  Future<int> _stamp(int id, String? key, String hash) async {
    if (key != null) {
      await db.upd(
        'UPDATE custody_txns SET request_key=?, request_hash=? WHERE id=?',
        [key, hash, id],
      );
    }
    return id;
  }

  Future<int> _insert(
    String kind,
    String date,
    int emp,
    int? box,
    String cur,
    int amount,
    int rate,
    int? et,
    int? equip,
    String? desc,
  ) async {
    final year = acc.fiscalYear(date);
    final no = await acc.nextNumber('custody', year);
    return db.ins(
      'INSERT INTO custody_txns(number,fiscal_year,date,kind,employee_id,cashbox_id,currency_code,amount,rate,expense_type_id,equipment_id,description,created_by,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        no,
        year,
        date,
        kind,
        emp,
        box,
        cur,
        amount,
        rate,
        et,
        equip,
        desc,
        acc.userId,
        DateTime.now().toIso8601String(),
      ],
    );
  }

  Future<int> _post(
    int id,
    String kind,
    String date,
    String label,
    List<JLine> lines,
  ) async {
    await acc.post(
      date: date,
      sourceType: 'custody',
      sourceId: id,
      description: label,
      lines: lines,
    );
    await acc.audit('create', 'custody', id, newData: {'kind': kind});
    return id;
  }

  Future<String> _empName(int emp) async =>
      '${(await db.q1('SELECT name FROM employees WHERE id=?', [emp]))?['name'] ?? ''}';

  /// Hand cash to an employee.
  Future<int> issue({
    required int employeeId,
    required int cashboxId,
    required int amount,
    required String date,
    int rate = 10000000000,
    String? description,
    String? requestKey,
  }) async {
    session().need('custody.issue');
    if (amount <= 0) throw AppException('المبلغ يجب أن يكون أكبر من صفر');
    final h =
        'issue|$employeeId|$cashboxId|$amount|$date|$rate|${description ?? ''}';
    return db.transaction(() async {
      final dup = await _dup(requestKey, h);
      if (dup != null) return dup;
      await _ensureAccount();
      await acc.checkPeriodOpen(date);
      final box = await _box(cashboxId);
      final cur = box['currency_code'] as String;
      if (cur == await acc.baseCurrency() && rate != Fx.rScale)
        rate = Fx.rScale;
      final id = await _insert(
        'issue',
        date,
        employeeId,
        cashboxId,
        cur,
        amount,
        rate,
        null,
        null,
        description,
      );
      await _stamp(id, requestKey, h);
      final base = Fx.toBase(amount, rate);
      return _post(
        id,
        'issue',
        date,
        'صرف عهدة إلى ${await _empName(employeeId)} ${description ?? ''}'
            .trim(),
        [
          JLine.dr(
            '1310',
            amount,
            currency: cur,
            baseOverride: base,
            employeeId: employeeId,
          ),
          // leaves at what the money in the box cost; post() books the
          // difference to the chosen rate
          JLine.cr(
            '1010',
            amount,
            currency: cur,
            rate: rate,
            cashboxId: cashboxId,
          ),
        ],
      );
    });
  }

  /// Base value to move out of the custody account for [amt].
  Future<int> _carry(
    int emp,
    String cur,
    int amt,
    int rate, {
    required bool debitSide,
  }) async {
    final bal = await _bal(emp, cur);
    final held = debitSide ? bal.o : -bal.o;
    final heldBase = debitSide ? bal.b : -bal.b;
    if (held <= 0) return Fx.toBase(amt, rate);
    if (amt <= held)
      return amt == held ? heldBase : Fx.mulDiv(amt, heldBase, held);
    return heldBase + Fx.toBase(amt - held, rate);
  }

  /// Employee reports he spent [e.amount] of the center's money.
  Future<int> _expense(
    int emp,
    String cur,
    String date,
    CustodyExpense e,
    int rate,
  ) async {
    if (e.amount <= 0)
      throw AppException('مبلغ المصروف يجب أن يكون أكبر من صفر');
    final base = await _carry(emp, cur, e.amount, rate, debitSide: true);
    if (e.isGoods) {
      if (e.qty <= 0) throw AppException('أدخل كمية البضاعة المشتراة');
      final p = await db.q1('SELECT name FROM products WHERE id=?', [
        e.productId,
      ]);
      if (p == null) throw AppException('المادة غير موجودة');
      final u = await db.q1('SELECT name FROM units WHERE id=?', [e.unitId]);
      final info = await inv.unitInfo(e.productId!, e.unitId!);
      if (!info.canBuy || !info.active)
        throw AppException('الوحدة غير مسموحة للشراء');
      if (!info.confirmed)
        throw AppException('معامل تحويل هذه الوحدة غير معتمد بعد');
      final qtyBase = Fx.toBaseQty(e.qty, info.factor);
      final memo =
          'بضاعة: ${p['name']} × ${Fx.qty(e.qty)} ${u?['name'] ?? ''} ${e.description ?? ''}'
              .trim();
      final id = await _insert(
        'expense',
        date,
        emp,
        null,
        cur,
        e.amount,
        rate,
        null,
        null,
        memo,
      );
      await goods.receive(
        productId: e.productId!,
        date: date,
        type: 'purchase',
        qtyBase: qtyBase,
        valueBase: base,
        sourceType: 'custody',
        sourceId: id,
        docNo: 'عهدة',
        notes: memo,
      );
      return _post(
        id,
        'expense',
        date,
        'مشتريات بضاعة من عهدة ${await _empName(emp)}: $memo',
        [
          JLine.dr(
            '1100',
            e.amount,
            currency: cur,
            baseOverride: base,
            memo: memo,
          ),
          JLine.cr(
            '1310',
            e.amount,
            currency: cur,
            baseOverride: base,
            employeeId: emp,
            memo: memo,
          ),
        ],
      );
    }
    final et = await db.q1(
      'SELECT category,name FROM expense_types WHERE id=?',
      [e.expenseTypeId],
    );
    if (et == null) throw AppException('نوع المصروف غير صحيح');
    final code = await acc.expenseAccount(
      e.expenseTypeId!,
      et['category'] as String,
    );
    final id = await _insert(
      'expense',
      date,
      emp,
      null,
      cur,
      e.amount,
      rate,
      e.expenseTypeId,
      e.equipmentId,
      e.description,
    );
    final memo = '${et['name']} ${e.description ?? ''}'.trim();
    return _post(
      id,
      'expense',
      date,
      'مصروف من عهدة ${await _empName(emp)}: $memo',
      [
        JLine.dr(
          code,
          e.amount,
          currency: cur,
          baseOverride: base,
          equipmentId: e.equipmentId,
          memo: memo,
        ),
        JLine.cr(
          '1310',
          e.amount,
          currency: cur,
          baseOverride: base,
          employeeId: emp,
          memo: memo,
        ),
      ],
    );
  }

  Future<int> _return(
    int emp,
    int cashboxId,
    int amount,
    String date,
    String? desc,
  ) async {
    final box = await _box(cashboxId);
    final cur = box['currency_code'] as String;
    final held = (await _bal(emp, cur)).o;
    if (amount <= 0) throw AppException('المبلغ يجب أن يكون أكبر من صفر');
    if (amount > held)
      throw AppException(
        'المبلغ أكبر من عهدة الموظف الحالية (${Fx.money(held < 0 ? 0 : held)} $cur)',
      );
    final base = await _carry(emp, cur, amount, Fx.rScale, debitSide: true);
    final id = await _insert(
      'return',
      date,
      emp,
      cashboxId,
      cur,
      amount,
      Fx.rScale,
      null,
      null,
      desc,
    );
    return _post(
      id,
      'return',
      date,
      'إرجاع عهدة من ${await _empName(emp)} ${desc ?? ''}'.trim(),
      [
        JLine.dr(
          '1010',
          amount,
          currency: cur,
          baseOverride: base,
          cashboxId: cashboxId,
        ),
        JLine.cr(
          '1310',
          amount,
          currency: cur,
          baseOverride: base,
          employeeId: emp,
        ),
      ],
    );
  }

  Future<int> returnCash({
    required int employeeId,
    required int cashboxId,
    required int amount,
    required String date,
    String? description,
    String? requestKey,
  }) {
    session().need('custody.settle');
    final h =
        'return|$employeeId|$cashboxId|$amount|$date|${description ?? ''}';
    return db.transaction(() async {
      final dup = await _dup(requestKey, h);
      if (dup != null) return dup;
      await _ensureAccount();
      await acc.checkPeriodOpen(date);
      final rid = await _return(
        employeeId,
        cashboxId,
        amount,
        date,
        description,
      );
      return _stamp(rid, requestKey, h);
    });
  }

  /// Pay the employee back when he spent more than his custody (balance < 0).
  Future<int> reimburse({
    required int employeeId,
    required int cashboxId,
    required int amount,
    required String date,
    String? description,
    String? requestKey,
  }) {
    session().need('custody.settle');
    final h =
        'reimburse|$employeeId|$cashboxId|$amount|$date|${description ?? ''}';
    return db.transaction(() async {
      final dup = await _dup(requestKey, h);
      if (dup != null) return dup;
      await _ensureAccount();
      await acc.checkPeriodOpen(date);
      final box = await _box(cashboxId);
      final cur = box['currency_code'] as String;
      final owed = -(await _bal(employeeId, cur)).o;
      if (amount <= 0) throw AppException('المبلغ يجب أن يكون أكبر من صفر');
      if (amount > owed)
        throw AppException(
          'المبلغ أكبر من المستحق للموظف (${Fx.money(owed < 0 ? 0 : owed)} $cur)',
        );
      final base = await _carry(
        employeeId,
        cur,
        amount,
        Fx.rScale,
        debitSide: false,
      );
      final paid =
          await acc.cashBookValue(cashboxId, cur, amount, date) ?? base;
      final home = await acc.baseCurrency();
      final id = await _insert(
        'reimburse',
        date,
        employeeId,
        cashboxId,
        cur,
        amount,
        Fx.rScale,
        null,
        null,
        description,
      );
      await _stamp(id, requestKey, h);
      return _post(
        id,
        'reimburse',
        date,
        'تعويض ${await _empName(employeeId)} ${description ?? ''}'.trim(),
        [
          JLine.dr(
            '1310',
            amount,
            currency: cur,
            baseOverride: base,
            employeeId: employeeId,
          ),
          JLine.cr(
            '1010',
            amount,
            currency: cur,
            baseOverride: paid,
            cashboxId: cashboxId,
          ),
          if (paid > base)
            JLine.dr('5500', 0, currency: home, baseOverride: paid - base),
          if (paid < base)
            JLine.cr('5500', 0, currency: home, baseOverride: base - paid),
        ],
      );
    });
  }

  /// Settle: the employee comes back with a list of expenses and optionally
  /// returns the remaining cash. Everything posts atomically.
  Future<void> settle({
    required int employeeId,
    required String currency,
    required String date,
    required List<CustodyExpense> expenses,
    int returnAmount = 0,
    int? returnCashboxId,
    int rate = 10000000000,
  }) async {
    session().need('custody.settle');
    if (expenses.isEmpty && returnAmount <= 0) {
      throw AppException('أدخل مصروفاً أو مبلغاً مرتجعاً');
    }
    await db.transaction(() async {
      await _ensureAccount();
      await acc.checkPeriodOpen(date);
      if (currency == await acc.baseCurrency()) rate = Fx.rScale;
      for (final e in expenses) {
        await _expense(employeeId, currency, date, e, rate);
      }
      if (returnAmount > 0) {
        if (returnCashboxId == null)
          throw AppException('اختر الصندوق المرتجع إليه');
        final box = await _box(returnCashboxId);
        if (box['currency_code'] != currency)
          throw AppException('عملة الصندوق تختلف عن عملة العهدة');
        await _return(
          employeeId,
          returnCashboxId,
          returnAmount,
          date,
          'تصفية عهدة',
        );
      }
    });
  }

  /// Edits a movement in place: same kind, same number, new content. Goods
  /// bought from a custody are not edited, their quantity lives in the stock.
  Future<void> replace(
    int id, {
    required String reason,
    required int employeeId,
    int? cashboxId,
    required int amount,
    required String date,
    int? expenseTypeId,
    String? description,
  }) async {
    session().need('treasury:cancel');
    final old = await db.q1('SELECT * FROM custody_txns WHERE id=?', [id]);
    if (old == null || old['status'] != 'posted') {
      throw AppException('الحركة غير قابلة للتعديل');
    }
    final kind = old['kind'] as String;
    if (kind == 'expense' && old['expense_type_id'] == null) {
      throw AppException('شراء المواد لا يُعدَّل: احذفه وسجّله من جديد');
    }
    await acc.editInPlace<void>(
      table: 'custody_txns',
      source: 'custody',
      docType: 'custody',
      id: id,
      reason: reason,
      cancelOld: () => cancel(id, 'تعديل: $reason'),
      create: () async {
        switch (kind) {
          case 'issue':
            await issue(
              employeeId: employeeId,
              cashboxId: cashboxId!,
              amount: amount,
              date: date,
              rate: old['rate'] as int,
              description: description,
            );
          case 'return':
            await returnCash(
              employeeId: employeeId,
              cashboxId: cashboxId!,
              amount: amount,
              date: date,
              description: description,
            );
          case 'reimburse':
            await reimburse(
              employeeId: employeeId,
              cashboxId: cashboxId!,
              amount: amount,
              date: date,
              description: description,
            );
          default:
            await settle(
              employeeId: employeeId,
              currency: old['currency_code'] as String,
              date: date,
              rate: old['rate'] as int,
              expenses: [
                CustodyExpense(
                  amount: amount,
                  expenseTypeId:
                      expenseTypeId ?? old['expense_type_id'] as int?,
                  equipmentId: old['equipment_id'] as int?,
                  description: description,
                ),
              ],
            );
        }
      },
    );
  }

  /// Removes a custody movement; it goes to the bin.
  Future<void> delete(int id) async {
    session().need('treasury:cancel');
    await acc.discard(
      table: 'custody_txns',
      source: 'custody',
      id: id,
      cancelOld: () => cancel(id, 'حذف'),
    );
  }

  Future<void> cancel(int id, String reason) async {
    AccountingService.needReason(reason);
    session().need('treasury:cancel');
    await db.transaction(() async {
      final t = await db.q1('SELECT * FROM custody_txns WHERE id=?', [id]);
      if (t == null) throw AppException('الحركة غير موجودة');
      if (t['status'] == 'cancelled') throw AppException('الحركة ملغاة مسبقاً');
      // money the worker already accounted for cannot be taken back
      if (t['kind'] == 'issue' &&
          (await _bal(t['employee_id'] as int, t['currency_code'] as String)).o <
              (t['amount'] as int)) {
        throw AppException(
          'لا يمكن إلغاء العهدة: صُرف منها أو أُعيد. ألغِ تلك الحركات أولاً.',
        );
      }
      final day = await acc.reversalDate('custody', id);
      final hasStock = await db.scalarInt(
        "SELECT COUNT(*) FROM inventory_movements WHERE source_type='custody' AND source_id=?",
        [id],
      );
      if (hasStock > 0) {
        await neg.guardReceiptCancel('custody', id);
        await inv.reverseSource('custody', id, day);
      }
      await acc.reverse(
        'custody',
        id,
        day,
        'إلغاء ${labels[t['kind']]} ${t['fiscal_year']}-${t['number']}',
      );
      await db.upd(
        "UPDATE custody_txns SET status='cancelled', cancelled_at=? WHERE id=?",
        [DateTime.now().toIso8601String(), id],
      );
      await acc.audit('cancel', 'custody', id, newData: {'reason': reason});
    });
  }
}
