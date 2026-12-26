// What left the yard against a sale, and who signed for it. A note moves no
// stock and no money: the invoice did that. It is tied to the invoice's number,
// so it stays with the invoice when the invoice is edited.
import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import '../printing/export_service.dart';
import 'accounting_service.dart';
import 'policies.dart';

class DeliveryLine {
  DeliveryLine(this.productId, this.name, this.unit, this.factor);
  final int productId;
  final String name, unit;

  /// Base quantity in one of [unit].
  final int factor;
  int sold = 0, returned = 0, delivered = 0;

  int get left => sold - returned - delivered;

  /// A base quantity counted in [unit].
  int inUnit(int base) => Fx.mulDiv(base, Fx.qScale, factor);
  int toBase(int qty) => Fx.mulDiv(qty, factor, Fx.qScale);
}

class DeliveryService {
  DeliveryService(this.db, this.acc);
  final AppDatabase db;
  final AccountingService acc;

  Future<DRow> _sale(int invoiceId) async {
    final h = await db.q1(
      "SELECT i.*, c.name party, c.phone phone FROM invoices i LEFT JOIN contacts c ON c.id=i.contact_id WHERE i.id=? AND i.doc_type='sale' AND i.status='posted'",
      [invoiceId],
    );
    if (h == null) throw AppException('إذن التسليم لفاتورة مبيعات مرحّلة فقط');
    return h;
  }

  Future<List<DeliveryLine>> lines(int invoiceId) async {
    final h = await _sale(invoiceId);
    final rows = await db.q(
      'SELECT ii.product_id p, p.name, u.name unit, ii.unit_id, ii.qty q, ii.qty_base qb, bu.name base '
      'FROM invoice_items ii JOIN products p ON p.id=ii.product_id '
      'JOIN units u ON u.id=ii.unit_id JOIN units bu ON bu.id=p.base_unit_id '
      'WHERE ii.invoice_id=? ORDER BY ii.id',
      [invoiceId],
    );
    final units = <int, Set<int>>{};
    for (final r in rows) {
      units.putIfAbsent(r['p'] as int, () => {}).add(r['unit_id'] as int);
    }
    final out = <int, DeliveryLine>{};
    for (final r in rows) {
      final p = r['p'] as int;
      // one product sold in two units is counted in its base unit
      final one = units[p]!.length == 1;
      final line = out.putIfAbsent(
        p,
        () => DeliveryLine(
          p,
          '${r['name']}',
          '${one ? r['unit'] : r['base']}',
          one ? Fx.mulDiv(r['qb'] as int, Fx.qScale, r['q'] as int) : Fx.qScale,
        ),
      );
      line.sold += r['qb'] as int;
    }
    for (final r in await db.q(
      "SELECT ii.product_id p, SUM(ii.qty_base) q FROM invoice_items ii JOIN invoices i ON i.id=ii.invoice_id WHERE i.doc_type='sale_return' AND i.status='posted' AND i.original_invoice_id=? GROUP BY ii.product_id",
      [invoiceId],
    )) {
      out[r['p']]?.returned = r['q'] as int;
    }
    for (final r in await db.q(
      "SELECT l.product_id p, SUM(l.qty_base) q FROM delivery_lines l JOIN delivery_notes n ON n.id=l.note_id WHERE n.status='posted' AND n.invoice_year=? AND n.invoice_number=? GROUP BY l.product_id",
      [h['fiscal_year'], h['number']],
    )) {
      out[r['p']]?.delivered = r['q'] as int;
    }
    return out.values.toList();
  }

  Future<List<DRow>> notes(int invoiceId) async {
    final h = await _sale(invoiceId);
    return db.q(
      "SELECT * FROM delivery_notes WHERE status='posted' AND invoice_year=? AND invoice_number=? ORDER BY id",
      [h['fiscal_year'], h['number']],
    );
  }

  /// [quantities] are base quantities by product. With none of them, the note
  /// only records that the goods are still waiting to be collected.
  Future<int> create({
    required int invoiceId,
    required String date,
    required Map<int, int> quantities,
    String receiver = '',
    String driver = '',
    String vehicle = '',
  }) async {
    acc.session().need('sales:add');
    return db.transaction(() async {
      final h = await _sale(invoiceId);
      final have = {for (final l in await lines(invoiceId)) l.productId: l};
      final take = {
        for (final e in quantities.entries)
          if (e.value != 0) e.key: e.value,
      };
      for (final e in take.entries) {
        final l = have[e.key];
        if (l == null || e.value < 0 || e.value > l.left) {
          throw AppException(
            'الكمية المسلّمة من ${l?.name ?? 'المادة'} أكبر من المتبقي ${Fx.qty(l?.inUnit(l.left) ?? 0)}',
          );
        }
      }
      if (take.isNotEmpty && receiver.trim().isEmpty) {
        throw AppException('اكتب اسم المستلم');
      }
      final year = acc.fiscalYear(date);
      final id = await db.ins(
        "INSERT INTO delivery_notes(number,fiscal_year,date,invoice_year,invoice_number,receiver,driver,vehicle,status,created_by,created_at) VALUES(?,?,?,?,?,?,?,?,'posted',?,?)",
        [
          await acc.nextNumber('delivery', year),
          year,
          date,
          h['fiscal_year'],
          h['number'],
          receiver.trim(),
          driver.trim(),
          vehicle.trim(),
          acc.userId,
          DateTime.now().toIso8601String(),
        ],
      );
      for (final e in take.entries) {
        await db.ins(
          'INSERT INTO delivery_lines(note_id,product_id,qty_base) VALUES(?,?,?)',
          [id, e.key, e.value],
        );
      }
      await acc.audit('post', 'delivery_note', id);
      return id;
    });
  }

  Future<void> cancel(int noteId) async {
    acc.session().need('sales:cancel');
    await db.upd("UPDATE delivery_notes SET status='cancelled' WHERE id=?", [
      noteId,
    ]);
    await acc.audit('cancel', 'delivery_note', noteId);
  }

  /// The printed note, with what is still waiting after it.
  Future<TableDoc> document(int invoiceId, int noteId) async {
    final h = await _sale(invoiceId);
    final n = (await db.q1('SELECT * FROM delivery_notes WHERE id=?', [
      noteId,
    ]))!;
    final rows = await db.q(
      'SELECT product_id p, qty_base q FROM delivery_lines WHERE note_id=?',
      [noteId],
    );
    final mine = {for (final r in rows) r['p'] as int: r['q'] as int};
    final all = await lines(invoiceId);
    return TableDoc(
      module: 'sales',
      needs: const {'sales:view'},
      title: 'إذن تسليم رقم ${n['fiscal_year']}-${n['number']}',
      fields: {
        'document.number': '${n['fiscal_year']}-${n['number']}',
        'document.date': n['date'] as String,
        'customer.name': (h['party'] as String?) ?? '',
      },
      subtitle: await acc.setting('center_name'),
      signatures: const ['المستلم', 'السائق', 'أمين المستودع'],
      info: [
        'التاريخ: ${n['date']}    فاتورة المبيعات: ${h['fiscal_year']}-${h['number']}',
        'الزبون: ${h['party'] ?? 'نقدي'}',
        'المستلم: ${n['receiver']}    السائق: ${n['driver']}    السيارة: ${n['vehicle']}',
      ],
      headers: const [
        'المادة',
        'الوحدة',
        'المباع',
        'المسلّم بهذا الإذن',
        'المتبقي',
      ],
      numeric: const {2, 3, 4},
      rows: [
        for (final l in all)
          [
            l.name,
            l.unit,
            Fx.qty(l.inUnit(l.sold - l.returned)),
            Fx.qty(l.inUnit(mine[l.productId] ?? 0)),
            Fx.qty(l.inUnit(l.left)),
          ],
      ],
    );
  }

  /// Sales whose goods are not all collected: the followed ones, and every
  /// sale since the rule «كل فاتورة تحتاج إذن تسليم» was turned on.
  Future<TableDoc> pending() async {
    final rows = <List<String>>[];
    final all = await acc.allows(Policy.deliverAll) ? 1 : 0;
    final since = await acc.setting('delivery_from', '0000-00-00');
    for (final h in await db.q(
      "SELECT i.id, i.fiscal_year y, i.number no, i.date, c.name party FROM invoices i LEFT JOIN contacts c ON c.id=i.contact_id WHERE i.doc_type='sale' AND i.status='posted' AND i.number>0 AND ((?=1 AND i.date>=?) OR EXISTS(SELECT 1 FROM delivery_notes n WHERE n.status='posted' AND n.invoice_year=i.fiscal_year AND n.invoice_number=i.number)) ORDER BY i.date",
      [all, since],
    )) {
      for (final l in await lines(h['id'] as int)) {
        if (l.left <= 0) continue;
        rows.add([
          '${h['y']}-${h['no']}',
          '${h['date']}',
          '${h['party'] ?? 'نقدي'}',
          l.name,
          l.unit,
          Fx.qty(l.inUnit(l.left)),
        ]);
      }
    }
    return TableDoc(
      module: 'sales',
      needs: const {'sales:view'},
      title: 'بضاعة مباعة لم تُسلَّم',
      subtitle: await acc.setting('center_name'),
      headers: const [
        'الفاتورة',
        'التاريخ',
        'الزبون',
        'المادة',
        'الوحدة',
        'المتبقي',
      ],
      numeric: const {5},
      rows: rows,
    );
  }
}
