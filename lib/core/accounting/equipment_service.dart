import 'dart:convert';
import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'goods_receipt_service.dart';
import 'inventory_service.dart';

class EquipmentService {
  EquipmentService(this.db, this.acc, this.inv, this.goods, this.session);
  final GoodsReceiptService goods;
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;
  final Session? Function() session;

  Future<int> logHours(
    int equipmentId,
    String date,
    int hours, {
    String? notes,
  }) async {
    session().need('equipment.hours');
    if (hours <= 0) throw AppException('عدد الساعات يجب أن يكون موجباً');
    final id = await db.ins(
      'INSERT INTO equipment_hours(equipment_id,date,hours,notes,created_by) VALUES(?,?,?,?,?)',
      [equipmentId, date, hours, notes, acc.userId],
    );
    await acc.audit('create', 'equipment_hours', id);
    return id;
  }

  /// Hours post nothing to the books, so a wrong line is corrected or removed
  /// in place; the log keeps what it was.
  Future<void> updateHours(
    int id,
    int equipmentId,
    String date,
    int hours, {
    String? notes,
  }) async {
    session().need('equipment.hours');
    if (hours <= 0) throw AppException('عدد الساعات يجب أن يكون موجباً');
    await db.transaction(() async {
      final old = await _hoursRow(id);
      await db.upd(
        'UPDATE equipment_hours SET equipment_id=?,date=?,hours=?,notes=? WHERE id=?',
        [equipmentId, date, hours, notes, id],
      );
      await acc.audit(
        'update',
        'equipment_hours',
        id,
        oldData: {'date': old['date'], 'hours': old['hours']},
        newData: {'date': date, 'hours': hours},
      );
    });
  }

  Future<void> deleteHours(int id) async {
    session().need('equipment.hours');
    await db.transaction(() async {
      final old = await _hoursRow(id);
      await db.upd('DELETE FROM equipment_hours WHERE id=?', [id]);
      await acc.audit(
        'delete',
        'equipment_hours',
        id,
        oldData: {'date': old['date'], 'hours': old['hours']},
      );
    });
  }

  Future<DRow> _hoursRow(int id) async =>
      await db.q1('SELECT * FROM equipment_hours WHERE id=?', [id]) ??
      (throw AppException('السجل غير موجود'));

  /// An inbound trip with a product and quantity that is NOT linked to a
  /// purchase invoice receives the quantity into stock immediately at a
  /// provisional cost against GRNI (account 2150). When a purchase invoice later takes the trip, the invoice
  /// supplies the real stock and the provisional receipt is reversed, so
  /// nothing is counted twice. Trips linked to an invoice never touch stock.
  Future<int> addTrip({
    required int equipmentId,
    required String date,
    required String kind,
    String? quarry,
    int? productId,
    int trips = 1,
    int qtyActual = 0,
    int tripCost = 0,
    String? currency,
    String? driver,
    int? purchaseInvoiceId,
    int? saleInvoiceId,
    String? notes,
    int? estUnitCost,
    String? requestKey,
  }) async {
    session().need('equipment.trips');
    final hash = jsonEncode([
      equipmentId,
      date,
      kind,
      quarry,
      productId,
      trips,
      qtyActual,
      tripCost,
      currency,
      driver,
      purchaseInvoiceId,
      saleInvoiceId,
      notes,
      estUnitCost,
    ]);
    if (estUnitCost != null) session().need('stock.negative');
    if (purchaseInvoiceId != null) {
      final p = await db.q1("SELECT doc_type,status FROM invoices WHERE id=?", [
        purchaseInvoiceId,
      ]);
      if (p == null ||
          p['doc_type'] != 'purchase' ||
          p['status'] == 'cancelled')
        throw AppException('فاتورة الشراء المرتبطة غير صالحة');
    }
    if (saleInvoiceId != null) {
      final p = await db.q1("SELECT doc_type,status FROM invoices WHERE id=?", [
        saleInvoiceId,
      ]);
      if (p == null || p['doc_type'] != 'sale' || p['status'] == 'cancelled')
        throw AppException('فاتورة البيع المرتبطة غير صالحة');
    }
    if (tripCost > 0 && currency == null) {
      throw AppException('حدد عملة تكلفة النقلة');
    }
    if (trips < 1) throw AppException('عدد النقلات يجب أن يكون 1 أو أكثر');
    if (qtyActual < 0 || tripCost < 0) {
      throw AppException('لا يُسمح بقيم سالبة');
    }
    final receive =
        kind == 'inbound' &&
        purchaseInvoiceId == null &&
        productId != null &&
        qtyActual > 0;
    if (receive) {
      final p = await db.q1('SELECT active,name FROM products WHERE id=?', [
        productId,
      ]);
      if (p == null || p['active'] != 1)
        throw AppException('المادة غير موجودة أو موقوفة');
    }
    return db.transaction(() async {
      final dup = await _sameRequest('equipment_trips', requestKey, hash);
      if (dup != null) return dup;
      final id = await db.ins(
        'INSERT INTO equipment_trips(equipment_id,date,kind,quarry,product_id,trips_count,qty_actual,trip_cost,currency_code,driver,purchase_invoice_id,sale_invoice_id,notes,created_by) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
        [
          equipmentId,
          date,
          kind,
          quarry,
          productId,
          trips,
          qtyActual,
          tripCost,
          currency,
          driver,
          purchaseInvoiceId,
          saleInvoiceId,
          notes,
          acc.userId,
        ],
      );
      if (receive) {
        await acc.checkPeriodOpen(date);
        await goods.receiveTrip(
          tripId: id,
          productId: productId,
          date: date,
          qtyBase: qtyActual,
          estUnitCost: estUnitCost,
        );
        await db.upd(
          "UPDATE equipment_trips SET stock_state='received' WHERE id=?",
          [id],
        );
      }
      await _stampRequest('equipment_trips', id, requestKey, hash);
      await acc.audit('create', 'equipment_trip', id);
      return id;
    });
  }

  /// Freight of a trip not yet charged. Policy: a trip's freight follows the
  /// billed quantity (pro rata); the last billing takes the exact remainder, so
  /// the freight is never charged twice nor lost to rounding.
  static int freightFor(
    int tripTotal,
    int qtyReceived,
    int qtyInvoiced,
    int billQty,
  ) {
    if (qtyReceived <= 0) return qtyInvoiced > 0 ? 0 : tripTotal;
    final done = Fx.mulDiv(tripTotal, qtyInvoiced, qtyReceived);
    if (qtyInvoiced + billQty >= qtyReceived) return tripTotal - done;
    return Fx.mulDiv(tripTotal, qtyInvoiced + billQty, qtyReceived) - done;
  }

  /// Total freight still uncharged of the inbound trips of an equipment.
  Future<int> unallocatedTripCost(
    int equipmentId,
    String currency,
    String uptoDate,
  ) async {
    var sum = 0;
    for (final t in await selectableTrips(equipmentId, currency, uptoDate)) {
      sum += t['freight_rem'] as int;
    }
    return sum;
  }

  /// Inbound trips that can still be attached to a purchase invoice: status
  /// unbilled or partially invoiced (never fully invoiced / cancelled / held
  /// by another live draft). [forInvoiceId] keeps a draft's own trips visible.
  Future<List<DRow>> selectableTrips(
    int equipmentId,
    String currency,
    String uptoDate, {
    int? forInvoiceId,
  }) async {
    final rows = await db.q(
      """SELECT t.id,t.date,t.trips_count,t.trip_cost,t.qty_actual,t.quarry,p.name pname,t.product_id,t.purchase_invoice_id,
         g.qty_received,g.qty_invoiced,g.remaining_unbilled_cost,g.status gstatus,
         hi.status held_status, hi.id held_id
         FROM equipment_trips t LEFT JOIN products p ON p.id=t.product_id
         LEFT JOIN goods_receipts g ON g.trip_id=t.id
         LEFT JOIN invoices hi ON hi.id=t.purchase_invoice_id
         WHERE t.stock_state<>'cancelled' AND t.equipment_id=? AND t.kind='inbound'
           AND (t.currency_code=? OR t.currency_code IS NULL) AND t.date<=?
           AND COALESCE(g.status,'unbilled') IN ('unbilled','partial')
         ORDER BY t.date,t.id""",
      [equipmentId, currency, uptoDate],
    );
    final out = <DRow>[];
    for (final t in rows) {
      final held = t['held_id'] as int?;
      final st = t['held_status'] as String?;
      // held by another live draft/posted-unfinished invoice?
      if (held != null && held != forInvoiceId && st == 'draft') continue;
      if (held != null &&
          held != forInvoiceId &&
          t['gstatus'] == null &&
          st != 'cancelled') {
        continue; // legacy link to a posted invoice
      }
      final total = (t['trips_count'] as int) * (t['trip_cost'] as int);
      final rec = (t['qty_received'] as int?) ?? (t['qty_actual'] as int);
      final inv = (t['qty_invoiced'] as int?) ?? 0;
      out.add({
        ...t,
        'qty_received': rec,
        'qty_invoiced': inv,
        'qty_remaining': rec - inv,
        'trip_total': total,
        'freight_rem': freightFor(total, rec, inv, rec - inv),
      });
    }
    return out;
  }

  Future<int> addExpense({
    required int equipmentId,
    required String date,
    required String kind,
    int liters = 0,
    required int amount,
    required String currency,
    required int rate,
    required String payment,
    int? cashboxId,
    int? contactId,
    String? notes,
    int labor = 0,
    int parts = 0,
    String? partsNote,
    String? workshop,
    String? doneBy,
    String? billNo,
    String? requestKey,
  }) async {
    session().need('equipment.expenses');
    if (amount <= 0) throw AppException('المبلغ يجب أن يكون موجباً');
    if (labor < 0 || parts < 0) {
      throw AppException('أجرة اليد وثمن القطع لا يكونان سالبين');
    }
    if (labor + parts != 0 && labor + parts != amount) {
      throw AppException('المبلغ يجب أن يساوي أجرة اليد وثمن القطع');
    }
    final hash = jsonEncode([
      equipmentId,
      date,
      kind,
      liters,
      amount,
      currency,
      rate,
      payment,
      cashboxId,
      contactId,
      notes,
      labor,
      parts,
      partsNote,
      workshop,
      doneBy,
      billNo,
    ]);
    return db.transaction(() async {
      final dup = await _sameRequest('equipment_expenses', requestKey, hash);
      if (dup != null) return dup;
      await acc.checkPeriodOpen(date);
      if (payment == 'cash') {
        final cb = await db.q1(
          'SELECT currency_code FROM cashboxes WHERE id=?',
          [cashboxId],
        );
        if (cb == null) throw AppException('حدد الصندوق');
        if (cb['currency_code'] != currency)
          throw AppException('عملة الصندوق يجب أن تطابق عملة المصروف');
      } else if (contactId == null) {
        throw AppException('حدد المورد للمصروف الآجل');
      }
      final year = acc.fiscalYear(date);
      final no = await acc.nextNumber('equip_exp', year);
      final id = await db.ins(
        "INSERT INTO equipment_expenses(number,fiscal_year,equipment_id,date,kind,liters,amount,currency_code,rate,payment,cashbox_id,contact_id,notes,created_by,labor,parts,parts_note,workshop,done_by,bill_no) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        [
          no,
          year,
          equipmentId,
          date,
          kind,
          liters,
          amount,
          currency,
          rate,
          payment,
          cashboxId,
          contactId,
          notes,
          acc.userId,
          labor,
          parts,
          partsNote,
          workshop,
          doneBy,
          billNo,
        ],
      );
      await acc.post(
        date: date,
        sourceType: 'equip_exp',
        sourceId: id,
        description: 'مصروف آلية $year-$no',
        lines: [
          JLine.dr(
            '5300',
            amount,
            currency: currency,
            rate: rate,
            equipmentId: equipmentId,
          ),
          if (payment == 'cash')
            JLine.cr(
              '1010',
              amount,
              currency: currency,
              rate: rate,
              cashboxId: cashboxId,
            )
          else
            JLine.cr(
              '2100',
              amount,
              currency: currency,
              rate: rate,
              contactId: contactId,
            ),
        ],
      );
      await _stampRequest('equipment_expenses', id, requestKey, hash);
      await acc.audit(
        'create',
        'equipment_expense',
        id,
        newData: {'amount': amount},
      );
      return id;
    });
  }

  /// Same key + same data returns the first document; different data is refused.
  Future<int?> _sameRequest(String table, String? key, String hash) async {
    if (key == null) return null;
    final ex = await db.q1(
      'SELECT id,request_hash FROM $table WHERE request_key=?',
      [key],
    );
    if (ex == null) return null;
    if (ex['request_hash'] != hash) {
      throw AppException('مفتاح الطلب مستخدم سابقاً ببيانات مختلفة');
    }
    return ex['id'] as int;
  }

  Future<void> _stampRequest(
    String table,
    int id,
    String? key,
    String hash,
  ) async {
    if (key == null) return;
    await db.upd('UPDATE $table SET request_key=?, request_hash=? WHERE id=?', [
      key,
      hash,
      id,
    ]);
  }

  Future<int> addRental({
    required int equipmentId,
    required String date,
    int? contactId,
    String? site,
    required int hours,
    required int hourRate,
    required String currency,
    required int rate,
    int paid = 0,
    int? cashboxId,
    String? notes,
    String? requestKey,
    // the amount agreed on when it is not hours times price: a discount or a
    // rounding, either way
    int? agreed,
  }) async {
    session().need('equipment.rentals');
    if (agreed != null && agreed <= 0) {
      throw AppException('المبلغ بعد الحسم يجب أن يكون موجباً');
    }
    if (hours <= 0) throw AppException('عدد الساعات يجب أن يكون موجباً');
    if (hourRate < 0) throw AppException('سعر الساعة لا يمكن أن يكون سالباً');
    if (paid < 0) throw AppException('المبلغ المدفوع لا يمكن أن يكون سالباً');
    if (rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    final hash = jsonEncode([
      equipmentId,
      date,
      contactId,
      site ?? '',
      hours,
      hourRate,
      currency,
      rate,
      paid,
      cashboxId,
      notes ?? '',
      ?agreed,
    ]);
    return db.transaction(() async {
      if (requestKey != null) {
        final ex = await db.q1(
          'SELECT id,request_hash FROM equipment_rentals WHERE request_key=?',
          [requestKey],
        );
        if (ex != null) {
          if (ex['request_hash'] != hash) {
            throw AppException('مفتاح الطلب مستخدم سابقاً ببيانات مختلفة');
          }
          return ex['id'] as int;
        }
      }
      final eq = await db.q1('SELECT active FROM equipment WHERE id=?', [
        equipmentId,
      ]);
      if (eq == null || eq['active'] != 1)
        throw AppException('الآلية غير موجودة أو موقوفة');
      if (contactId != null) {
        final c = await db.q1('SELECT active FROM contacts WHERE id=?', [
          contactId,
        ]);
        if (c == null || c['active'] != 1)
          throw AppException('الزبون غير موجود أو موقوف');
      }
      if (currency == await acc.baseCurrency() && rate != Fx.rScale) {
        throw AppException('سعر صرف العملة المحاسبية يساوي 1');
      }
      await acc.checkPeriodOpen(date);
      final dec =
          (await db.q1('SELECT decimals FROM currencies WHERE code=?', [
                currency,
              ]))!['decimals']
              as int;
      final gross = Fx.roundMoney(Fx.lineTotal(hours, hourRate), dec);
      final total = agreed == null ? gross : Fx.roundMoney(agreed, dec);
      if (paid > total) throw AppException('المدفوع أكبر من إجمالي الفاتورة');
      final rem = total - paid;
      if (rem > 0 && contactId == null)
        throw AppException('حدد الزبون للمبلغ الآجل');
      if (paid > 0) {
        final cb = await db.q1(
          'SELECT currency_code FROM cashboxes WHERE id=?',
          [cashboxId],
        );
        if (cb == null || cb['currency_code'] != currency) {
          throw AppException('حدد صندوقاً بنفس عملة الفاتورة');
        }
        final act = await db.q1('SELECT active FROM cashboxes WHERE id=?', [
          cashboxId,
        ]);
        if (act?['active'] != 1) throw AppException('الصندوق موقوف');
      }
      final year = acc.fiscalYear(date);
      final no = await acc.nextNumber('rental', year);
      final id = await db.ins(
        "INSERT INTO equipment_rentals(number,fiscal_year,date,equipment_id,contact_id,site,hours,hour_rate,currency_code,rate,total,paid,remaining,cashbox_id,notes,request_key,request_hash,created_by,discount) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        [
          no,
          year,
          date,
          equipmentId,
          contactId,
          site,
          hours,
          hourRate,
          currency,
          rate,
          total,
          paid,
          rem,
          cashboxId,
          notes,
          requestKey,
          hash,
          acc.userId,
          gross - total,
        ],
      );
      final dPaid = paid > 0 ? Fx.toBase(paid, rate) : 0,
          dRem = rem > 0 ? Fx.toBase(rem, rate) : 0;
      await acc.post(
        date: date,
        sourceType: 'rental',
        sourceId: id,
        description: 'تأجير آلية $year-$no',
        lines: [
          if (paid > 0)
            JLine.dr(
              '1010',
              paid,
              currency: currency,
              rate: rate,
              cashboxId: cashboxId,
            ),
          if (rem > 0)
            JLine.dr(
              '1200',
              rem,
              currency: currency,
              rate: rate,
              contactId: contactId,
            ),
          JLine.cr(
            '4300',
            total,
            currency: currency,
            rate: rate,
            baseOverride: dPaid + dRem,
            equipmentId: equipmentId,
          ),
        ],
      );
      await acc.audit(
        'create',
        'equipment_rental',
        id,
        newData: {'total': total},
      );
      return id;
    });
  }

  /// Edit = the document itself takes the new content, atomically. A trip has
  /// no number of its own: it is voided and logged again.
  Future<T> replaceDoc<T>(
    String kind,
    int? id,
    Future<T> Function() create, {
    String reason = '',
  }) {
    if (id == null) return create();
    if (kind == 'trip') {
      return db.transaction(() async {
        await cancelTrip(id, 'تعديل: ${AccountingService.needReason(reason)}');
        return create();
      });
    }
    final (table, cancel) = switch (kind) {
      'rental' => ('equipment_rentals', cancelRental),
      'equip_exp' => ('equipment_expenses', cancelExpense),
      _ => throw AppException('نوع غير معروف'),
    };
    return acc.editInPlace(
      table: table,
      source: kind,
      docType: kind,
      id: id,
      reason: reason,
      cancelOld: () => cancel(id, 'تعديل: $reason'),
      create: create,
    );
  }

  /// Removes a trip, rental or equipment expense; it goes to the bin.
  Future<void> deleteDoc(String kind, int id) => db.transaction(() async {
    if (kind == 'trip') {
      final old = await db.q1('SELECT * FROM equipment_trips WHERE id=?', [id]);
      if (old == null) throw AppException('النقلة غير موجودة');
      if (old['stock_state'] != 'cancelled') await cancelTrip(id, 'حذف');
      // a received trip keeps its voided row: its stock history points at it
      await acc.audit('delete', 'trip', id, oldData: old);
      return;
    }
    final (table, cancel) = switch (kind) {
      'rental' => ('equipment_rentals', cancelRental),
      'equip_exp' => ('equipment_expenses', cancelExpense),
      _ => throw AppException('نوع غير معروف'),
    };
    await acc.discard(
      table: table,
      source: kind,
      id: id,
      cancelOld: () => cancel(id, 'حذف'),
    );
  });

  /// Voids a trip. Linked trips (already allocated to an invoice) must be
  /// released by cancelling/correcting that invoice first.
  Future<void> cancelTrip(int id, String reason) async {
    session().need('equipment.trips');
    if (reason.trim().isEmpty) throw AppException('سبب الإلغاء مطلوب');
    await db.transaction(() async {
      final t = await db.q1('SELECT * FROM equipment_trips WHERE id=?', [id]);
      if (t == null || t['stock_state'] == 'cancelled') {
        throw AppException('النقلة غير قابلة للإلغاء');
      }
      if (t['purchase_invoice_id'] != null || t['sale_invoice_id'] != null) {
        throw AppException(
          'النقلة مرتبطة بفاتورة؛ ألغِ أو صحّح الفاتورة أولاً',
        );
      }
      if (t['stock_state'] == 'received') {
        final today = await acc.reversalDate('trip', id);
        final hasReceipt = await db.q1(
          'SELECT 1 FROM goods_receipts WHERE trip_id=?',
          [id],
        );
        if (hasReceipt != null) {
          await goods.cancelReceipt(id, today);
        } else {
          await inv.reverseSource('trip', id, today);
        }
      }
      await db.upd(
        "UPDATE equipment_trips SET stock_state='cancelled' WHERE id=?",
        [id],
      );
      await acc.audit(
        'cancel',
        'equipment_trip',
        id,
        newData: {'reason': reason},
      );
    });
  }

  Future<void> cancelRental(int id, String reason) =>
      _cancel('equipment_rentals', 'rental', id, reason);
  Future<void> cancelExpense(int id, String reason) =>
      _cancel('equipment_expenses', 'equip_exp', id, reason);

  Future<void> _cancel(String table, String src, int id, String reason) async {
    AccountingService.needReason(reason);
    session().need('equipment:cancel');
    await db.transaction(() async {
      final r = await db.q1('SELECT status FROM $table WHERE id=?', [id]);
      if (r == null || r['status'] == 'cancelled')
        throw AppException('المستند غير قابل للإلغاء');
      await acc.reverse(src, id, await acc.reversalDate(src, id), 'إلغاء');
      await db.upd("UPDATE $table SET status='cancelled' WHERE id=?", [id]);
      await acc.audit('cancel', table, id, newData: {'reason': reason});
    });
  }
}
