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
      if (id == null) {
        pid = await db.ins(
          'INSERT INTO products(code,name,category_id,base_unit_id,min_stock,barcode,notes,active) VALUES(?,?,?,?,?,?,?,?)',
          [
            c,
            name.trim(),
            categoryId,
            baseUnitId,
            minStock,
            barcode,
            notes,
            active ? 1 : 0,
          ],
        );
      } else {
        pid = id;
        old = await db.q1('SELECT * FROM products WHERE id=?', [id]);
        if (old!['base_unit_id'] != baseUnitId &&
            await db.scalarInt(
                  'SELECT COUNT(*) FROM inventory_movements WHERE product_id=?',
                  [id],
                ) >
                0) {
          throw AppException(
            'لا يمكن تغيير وحدة المخزون الأساسية بعد وجود حركات',
          );
        }
        await db.upd(
          'UPDATE products SET code=?,name=?,category_id=?,base_unit_id=?,min_stock=?,barcode=?,notes=?,active=? WHERE id=?',
          [
            c,
            name.trim(),
            categoryId,
            baseUnitId,
            minStock,
            barcode,
            notes,
            active ? 1 : 0,
            id,
          ],
        );
      }
      final existing = {
        for (final r in await db.q(
          'SELECT * FROM product_units WHERE product_id=?',
          [pid],
        ))
          r['unit_id'] as int: r,
      };
      for (final u in units) {
        final ex = existing[u.unitId];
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
      // Units removed from the card: delete when never used, otherwise just deactivate
      // (old documents keep their own factor snapshot).
      final keep = units.map((u) => u.unitId).toSet();
      for (final uid in existing.keys.where((k) => !keep.contains(k))) {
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
