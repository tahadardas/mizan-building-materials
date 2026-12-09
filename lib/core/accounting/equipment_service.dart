import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

class EquipmentService {
  EquipmentService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  Future<int> logHours(
    int equipmentId,
    String date,
    int hours, {
    String? notes,
  }) async {
    session()?.require('equipment:add');
    if (hours <= 0) throw AppException('عدد الساعات يجب أن يكون موجباً');
    final id = await db.ins(
      'INSERT INTO equipment_hours(equipment_id,date,hours,notes,created_by) VALUES(?,?,?,?,?)',
      [equipmentId, date, hours, notes, acc.userId],
    );
    await acc.audit('create', 'equipment_hours', id);
    return id;
  }

  /// A trip never touches stock. Inbound trips linked to a purchase invoice
  /// only carry cost information; stock enters solely via the invoice.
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
  }) async {
    session()?.require('equipment:add');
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
    if (tripCost > 0 && currency == null)
      throw AppException('حدد عملة تكلفة النقلة');
    return db.transaction(() async {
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
      await acc.audit('create', 'equipment_trip', id);
      return id;
    });
  }

  /// Total cost (trips x cost) of unallocated inbound trips of an equipment in [currency].
  Future<int> unallocatedTripCost(
    int equipmentId,
    String currency,
    String uptoDate,
  ) async => db.scalarInt(
    "SELECT COALESCE(SUM(trips_count*trip_cost),0) FROM equipment_trips WHERE equipment_id=? AND kind='inbound' AND purchase_invoice_id IS NULL AND currency_code=? AND date<=?",
    [equipmentId, currency, uptoDate],
  );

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
  }) async {
    session()?.require('equipment:add');
    if (amount <= 0) throw AppException('المبلغ يجب أن يكون موجباً');
    return db.transaction(() async {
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
        "INSERT INTO equipment_expenses(number,fiscal_year,equipment_id,date,kind,liters,amount,currency_code,rate,payment,cashbox_id,contact_id,notes,created_by) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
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
      await acc.audit(
        'create',
        'equipment_expense',
        id,
        newData: {'amount': amount},
      );
      return id;
    });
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
  }) async {
    session()?.require('equipment:add');
    if (hours <= 0) throw AppException('عدد الساعات يجب أن يكون موجباً');
    return db.transaction(() async {
      await acc.checkPeriodOpen(date);
      final dec =
          (await db.q1('SELECT decimals FROM currencies WHERE code=?', [
                currency,
              ]))!['decimals']
              as int;
      final total = Fx.roundMoney(Fx.lineTotal(hours, hourRate), dec);
      if (paid > total) throw AppException('المدفوع أكبر من إجمالي الفاتورة');
      final rem = total - paid;
      if (rem > 0 && contactId == null)
        throw AppException('حدد الزبون للمبلغ الآجل');
      if (paid > 0) {
        final cb = await db.q1(
          'SELECT currency_code FROM cashboxes WHERE id=?',
          [cashboxId],
        );
        if (cb == null || cb['currency_code'] != currency)
          throw AppException('حدد صندوقاً بنفس عملة الفاتورة');
      }
      final year = acc.fiscalYear(date);
      final no = await acc.nextNumber('rental', year);
      final id = await db.ins(
        "INSERT INTO equipment_rentals(number,fiscal_year,date,equipment_id,contact_id,site,hours,hour_rate,currency_code,rate,total,paid,remaining,cashbox_id,notes,created_by) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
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
          acc.userId,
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

  Future<void> cancelRental(int id, String reason) =>
      _cancel('equipment_rentals', 'rental', id, reason);
  Future<void> cancelExpense(int id, String reason) =>
      _cancel('equipment_expenses', 'equip_exp', id, reason);

  Future<void> _cancel(String table, String src, int id, String reason) async {
    session()?.require('equipment:cancel');
    await db.transaction(() async {
      final r = await db.q1('SELECT status FROM $table WHERE id=?', [id]);
      if (r == null || r['status'] == 'cancelled')
        throw AppException('المستند غير قابل للإلغاء');
      await acc.reverse(
        src,
        id,
        DateTime.now().toIso8601String().substring(0, 10),
        'إلغاء',
      );
      await db.upd("UPDATE $table SET status='cancelled' WHERE id=?", [id]);
      await acc.audit('cancel', table, id, newData: {'reason': reason});
    });
  }
}
