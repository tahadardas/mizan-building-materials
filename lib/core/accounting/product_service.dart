import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

class PUnit {
  PUnit(
    this.unitId,
    this.factor,
    this.canBuy,
    this.canSell, {
    this.confirmed = false,
  });
  int unitId, factor;
  bool canBuy, canSell;

  /// Manager-approved conversion factor. Unapproved units cannot be used in documents.
  bool confirmed;
}

/// One price the user changed: what it showed ([was]) and what it becomes.
typedef PriceChange = ({
  int product,
  int unit,
  String cur,
  String kind,
  int? was,
  int? price,
});

/// A price was changed elsewhere since it was shown. [now] holds the current
/// values, keyed "product|unit|currency|kind".
class PriceConflict extends AppException {
  PriceConflict(this.now, String message) : super(message);
  final Map<String, int?> now;
}

/// The card was opened before somebody else changed the same thing.
class ProductConflict extends AppException {
  ProductConflict(List<String> what)
    : super(
        'تغيّرت المادة من نافذة أخرى بعد فتح هذه البطاقة: ${what.join('، ')}.\nلم يُحفظ شيء. أغلق البطاقة وافتحها لترى الحالي ثم أعد تعديلك.',
      );
}

class ProductService {
  ProductService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  /// Writes the changed prices of the price table in one go. Past invoices
  /// keep their own prices.
  Future<void> savePrices(List<PriceChange> changes) async {
    session().need('products:edit');
    await db.transaction(() => _writePrices(changes));
  }

  /// The one place a price is written, for the card and the table alike: only
  /// the prices named are touched, and only while they still hold the value the
  /// user was looking at. Null means no price; zero is a price of nothing.
  Future<void> _writePrices(List<PriceChange> changes) async {
    final stale = <String, int?>{};
    final names = <String>[];
    for (final c in changes) {
      if (c.price != null && c.price! < 0) {
        throw AppException('لا يُسمح بسعر سالب');
      }
      final key = [c.product, c.unit, c.cur, c.kind];
      final now =
          (await db.q1(
                'SELECT price FROM product_prices WHERE product_id=? AND unit_id=? AND currency_code=? AND kind=?',
                key,
              ))?['price']
              as int?;
      if (now == c.price) continue;
      if (now != c.was) {
        stale[key.join('|')] = now;
        final p = await db.q1('SELECT name FROM products WHERE id=?', [
          c.product,
        ]);
        names.add(
          '«${p?['name']}» ${c.kind == 'wholesale' ? 'جملة' : 'مفرق'} ${c.cur}: الحالي ${now == null ? 'غير محدد' : Fx.fmt(now, Fx.mScale, trim: true)}',
        );
        continue;
      }
      if (c.price == null) {
        await db.upd(
          'DELETE FROM product_prices WHERE product_id=? AND unit_id=? AND currency_code=? AND kind=?',
          key,
        );
      } else {
        await db.upd(
          'INSERT INTO product_prices(product_id,unit_id,currency_code,kind,price) VALUES(?,?,?,?,?) '
          'ON CONFLICT(product_id,unit_id,currency_code,kind) DO UPDATE SET price=excluded.price',
          [...key, c.price],
        );
      }
      final what = {'unit': c.unit, 'currency': c.cur, 'kind': c.kind};
      await acc.audit(
        c.price == null ? 'delete' : 'update',
        'product_price',
        c.product,
        oldData: {...what, 'price': now},
        newData: {...what, 'price': c.price},
      );
    }
    // thrown after the loop so that every conflict is named; the transaction
    // takes back whatever else was written
    if (stale.isNotEmpty) {
      throw PriceConflict(
        stale,
        'تغيّرت أسعار من نافذة أخرى بعد تحميلها، فلم يُحفظ شيء.\n${names.join('\n')}\nراجع القيمة ثم احفظ مرة أخرى لاعتماد قيمتك.',
      );
    }
  }

  Future<String> nextCode() async {
    final n = await db.scalarInt(
      "SELECT COALESCE(MAX(CAST(SUBSTR(code,2) AS INTEGER)),0) FROM products WHERE code GLOB 'P[0-9]*'",
    );
    return 'P${(n + 1).toString().padLeft(3, '0')}';
  }

  Future<int> save({
    int? id,
    String? code,
    required String name,
    int? categoryId,
    required int baseUnitId,
    int minStock = 0,
    String? barcode,
    String? notes,
    bool active = true,
    required List<PUnit> units,
    required List<PriceChange> prices,
    // what the card read when it was opened: only what differs from it is
    // written, and a unit goes only if it was there and was taken out
    DRow? was,
    List<PUnit>? wasUnits,
  }) async {
    session().need('products:${id == null ? 'add' : 'edit'}');
    if (name.trim().isEmpty) throw AppException('اسم المادة مطلوب');
    final base = units.where((u) => u.unitId == baseUnitId).firstOrNull;
    if (base == null)
      throw AppException('أضف وحدة المخزون الأساسية ضمن الوحدات');
    for (final u in units) {
      if (u.factor <= 0) throw AppException('معامل التحويل يجب أن يكون موجباً');
    }
    if (base.factor != Fx.fScale)
      throw AppException('معامل الوحدة الأساسية يساوي 1');
    if (active) {
      if (!units.any((u) => u.canBuy)) {
        throw AppException('فعّل وحدة شراء واحدة على الأقل للمادة');
      }
      if (!units.any((u) => u.canSell)) {
        throw AppException('فعّل وحدة بيع واحدة على الأقل للمادة');
      }
    }
    return db.transaction(() async {
      final c = (code == null || code.trim().isEmpty)
          ? await nextCode()
          : code.trim();
      int pid;
      DRow? old;
      final conflicts = <String>[];
      final mine = <String, Object?>{
        'code': c,
        'name': name.trim(),
        'category_id': categoryId,
        'base_unit_id': baseUnitId,
        'min_stock': minStock,
        'barcode': barcode,
        'notes': notes,
        'active': active ? 1 : 0,
      };
      if (id == null) {
        pid = await db.ins(
          'INSERT INTO products(${mine.keys.join(',')}) VALUES(${List.filled(mine.length, '?').join(',')})',
          [...mine.values],
        );
      } else {
        pid = id;
        old = await db.q1('SELECT * FROM products WHERE id=?', [id]);
        if (old == null) throw AppException('المادة غير موجودة');
        Object? plain(Object? v) => v == '' ? null : v;
        const labels = {
          'code': 'الرمز',
          'name': 'الاسم',
          'category_id': 'التصنيف',
          'base_unit_id': 'الوحدة الأساسية',
          'min_stock': 'الحد الأدنى',
          'barcode': 'الباركود',
          'notes': 'الملاحظات',
          'active': 'التفعيل',
        };
        final set = <String, Object?>{};
        for (final e in mine.entries) {
          final now = plain(old[e.key]), next = plain(e.value);
          if (next == now) continue;
          if (was != null) {
            final seen = plain(was[e.key]);
            // untouched here: whatever it became elsewhere stays
            if (next == seen) continue;
            if (now != seen) {
              conflicts.add(labels[e.key]!);
              continue;
            }
          }
          set[e.key] = e.value;
        }
        if (set.containsKey('base_unit_id') &&
            await db.scalarInt(
                  'SELECT COUNT(*) FROM inventory_movements WHERE product_id=?',
                  [id],
                ) >
                0) {
          throw AppException(
            'لا يمكن تغيير وحدة المخزون الأساسية بعد وجود حركات',
          );
        }
        if (set.isNotEmpty) {
          await db.upd(
            'UPDATE products SET ${set.keys.map((k) => '$k=?').join(',')} WHERE id=?',
            [...set.values, id],
          );
        }
      }
      final existing = {
        for (final r in await db.q(
          'SELECT * FROM product_units WHERE product_id=?',
          [pid],
        ))
          r['unit_id'] as int: r,
      };
      final seen = {for (final u in wasUnits ?? <PUnit>[]) u.unitId: u};
      Future<String> unitName(int uid) async =>
          'وحدة ${(await db.q1('SELECT name FROM units WHERE id=?', [uid]))?['name']}';
      bool sameRow(DRow r, PUnit u) =>
          r['active'] == 1 &&
          r['factor'] == u.factor &&
          (r['can_buy'] == 1) == u.canBuy &&
          (r['can_sell'] == 1) == u.canSell &&
          (r['factor_confirmed'] == 1) == u.confirmed;
      for (final u in units) {
        final ex = existing[u.unitId];
        final before = seen[u.unitId];
        if (before != null &&
            before.factor == u.factor &&
            before.canBuy == u.canBuy &&
            before.canSell == u.canSell &&
            before.confirmed == u.confirmed) {
          continue;
        }
        if (before != null && (ex == null || !sameRow(ex, before))) {
          conflicts.add(await unitName(u.unitId));
          continue;
        }
        // added here while somebody else added it differently
        if (wasUnits != null &&
            before == null &&
            ex != null &&
            ex['active'] == 1 &&
            ex['factor'] != u.factor) {
          conflicts.add(await unitName(u.unitId));
          continue;
        }
        final isBase = u.unitId == baseUnitId;
        var confirmed =
            isBase ||
            (ex != null &&
                ex['factor_confirmed'] == 1 &&
                ex['factor'] == u.factor);
        if (u.confirmed && !confirmed) {
          // Only a user holding units.approve may approve a (new or changed) factor.
          session().need('units.approve');
          confirmed = true;
        }
        if (ex == null) {
          await db.ins(
            'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell,factor_confirmed,active) VALUES(?,?,?,?,?,?,1)',
            [
              pid,
              u.unitId,
              u.factor,
              u.canBuy ? 1 : 0,
              u.canSell ? 1 : 0,
              confirmed ? 1 : 0,
            ],
          );
        } else {
          await db.upd(
            'UPDATE product_units SET factor=?,can_buy=?,can_sell=?,factor_confirmed=?,active=1 WHERE product_id=? AND unit_id=?',
            [
              u.factor,
              u.canBuy ? 1 : 0,
              u.canSell ? 1 : 0,
              confirmed ? 1 : 0,
              pid,
              u.unitId,
            ],
          );
        }
      }
      // Units taken out on the card: delete when never used, otherwise just
      // deactivate (old documents keep their own factor snapshot).
      final keep = units.map((u) => u.unitId).toSet();
      for (final uid in seen.keys.where((k) => !keep.contains(k))) {
        final ex = existing[uid];
        if (ex == null || ex['active'] != 1) continue;
        if (!sameRow(ex, seen[uid]!)) {
          conflicts.add(await unitName(uid));
          continue;
        }
        final used = await db.scalarInt(
          'SELECT COUNT(*) FROM invoice_items WHERE product_id=? AND unit_id=?',
          [pid, uid],
        );
        if (used > 0) {
          await db.upd(
            'UPDATE product_units SET active=0 WHERE product_id=? AND unit_id=?',
            [pid, uid],
          );
        } else {
          await db.upd(
            'DELETE FROM product_prices WHERE product_id=? AND unit_id=?',
            [pid, uid],
          );
          await db.upd(
            'DELETE FROM product_units WHERE product_id=? AND unit_id=?',
            [pid, uid],
          );
        }
      }
      // thrown after everything was compared, so that all of it is named; the
      // transaction takes back what was written
      if (conflicts.isNotEmpty) throw ProductConflict(conflicts);
      // a new material has no id until now
      await _writePrices([
        for (final c in prices)
          (
            product: pid,
            unit: c.unit,
            cur: c.cur,
            kind: c.kind,
            was: c.was,
            price: c.price,
          ),
      ]);
      await acc.audit(
        id == null ? 'create' : 'update',
        'products',
        pid,
        oldData: old,
        newData: {'name': name, 'units': units.length},
      );
      return pid;
    });
  }
}
