// The cheque book. A cheque received sits in its own box until it is collected
// or comes back; one we wrote touches the books only when it is paid.
import '../database/app_database.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'treasury_service.dart';

class ChequeService {
  ChequeService(this.db, this.acc, this.treasury);
  final AppDatabase db;
  final AccountingService acc;
  final TreasuryService treasury;

  static String holdingBox(String currency) => 'شيكات برسم التحصيل $currency';

  Future<int> _holding(String currency) async {
    final name = holdingBox(currency);
    await db.upd(
      'INSERT OR IGNORE INTO cashboxes(name,currency_code) VALUES(?,?)',
      [name, currency],
    );
    return db.scalarInt('SELECT id FROM cashboxes WHERE name=?', [name]);
  }

  /// Cheques with their party; one whose receipt was cancelled from the
  /// treasury reads as cancelled.
  Future<List<DRow>> list() => db.q(
    "SELECT q.*, c.name party, CASE WHEN q.status='pending' AND v.status='cancelled' THEN 'cancelled' ELSE q.status END state "
    'FROM cheques q JOIN contacts c ON c.id=q.contact_id LEFT JOIN vouchers v ON v.id=q.voucher_id ORDER BY q.due, q.id',
  );

  Future<int> add({
    required bool incoming,
    required int contactId,
    required String currency,
    required int amount,
    required String date,
    required String due,
    String number = '',
    String bank = '',
    int rate = 10000000000,
  }) async {
    acc.session().need(incoming ? 'treasury.receipt' : 'treasury.payment');
    if (amount <= 0) throw AppException('المبلغ يجب أن يكون أكبر من صفر');
    if (DateTime.tryParse(due) == null) {
      throw AppException('تاريخ استحقاق غير صالح');
    }
    return db.transaction(() async {
      int? voucher;
      if (incoming) {
        voucher = await treasury.create(
          VoucherInput(
            type: 'receipt',
            date: date,
            cashboxId: await _holding(currency),
            contactId: contactId,
            amount: amount,
            rate: rate,
            description: 'شيك $number $bank استحقاق $due',
          ),
        );
      }
      final id = await db.ins(
        "INSERT INTO cheques(incoming,number,bank,date,due,currency_code,amount,rate,contact_id,status,voucher_id) VALUES(?,?,?,?,?,?,?,?,?,'pending',?)",
        [
          incoming ? 1 : 0,
          number.trim(),
          bank.trim(),
          date,
          due,
          currency,
          amount,
          rate,
          contactId,
          voucher,
        ],
      );
      await acc.audit('create', 'cheque', id);
      return id;
    });
  }

  Future<DRow> _pending(int id) async {
    final q = (await list()).where((r) => r['id'] == id).firstOrNull;
    if (q == null || q['state'] != 'pending') {
      throw AppException('الشيك ليس قيد الانتظار');
    }
    return q;
  }

  void _notBefore(DRow q, String date) {
    if (date.compareTo(q['date'] as String) < 0) {
      throw AppException('التاريخ يسبق تاريخ تسجيل الشيك ${q['date']}');
    }
  }

  Future<void> _set(int id, String status, [int? settle]) async {
    await db.upd(
      'UPDATE cheques SET status=?, settle_voucher_id=? WHERE id=?',
      [status, settle, id],
    );
    await acc.audit('update', 'cheque', id, newData: {'status': status});
  }

  /// Collected into, or paid from, [boxId].
  Future<void> clear(int id, int boxId, String date) =>
      db.transaction(() async {
        final q = await _pending(id);
        _notBefore(q, date);
        final cur = q['currency_code'] as String;
        final box = await db.q1(
          'SELECT currency_code c FROM cashboxes WHERE id=?',
          [boxId],
        );
        if (box?['c'] != cur) {
          throw AppException('اختر صندوقاً أو حساباً مصرفياً بعملة الشيك');
        }
        final incoming = q['incoming'] == 1;
        final amount = q['amount'] as int, rate = q['rate'] as int;
        final what = 'شيك ${q['number']} ${q['bank']}';
        final v = await treasury.create(
          incoming
              ? VoucherInput(
                  type: 'transfer',
                  date: date,
                  cashboxId: await _holding(cur),
                  toCashboxId: boxId,
                  amount: amount,
                  toAmount: amount,
                  rate: rate,
                  toRate: rate,
                  description: 'تحصيل $what',
                )
              : VoucherInput(
                  type: 'payment',
                  date: date,
                  cashboxId: boxId,
                  contactId: q['contact_id'] as int,
                  amount: amount,
                  rate: rate,
                  description: 'صرف $what',
                ),
        );
        await _set(id, 'cleared', v);
      });

  /// Returned unpaid, or torn up: a received one gives the debt back.
  Future<void> bounce(int id, String date) => db.transaction(() async {
    final q = await _pending(id);
    _notBefore(q, date);
    final v = q['voucher_id'] as int?;
    if (v != null) {
      await treasury.cancel(
        v,
        'شيك مرتجع',
        reverseDate: date,
        viaCheque: true,
      );
    }
    await _set(id, 'bounced');
  });
}
