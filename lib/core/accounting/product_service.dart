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

class PPrice {
  PPrice(this.unitId, this.cur, this.kind, this.price);
  int unitId, price;
  String cur, kind;
}

class ProductService {
  ProductService(this.db, this.acc, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final Session? Function() session;

  /// Writes the changed prices of the price table in one go; a null price
  /// removes the one recorded. Past invoices keep their own prices.
  Future<void> savePrices(
    List<({int product, int unit, String cur, String kind, int? price})> changes,
  ) async {
    session().need('products:edit');
    await db.transaction(() async {
      for (final c in changes) {
        await db.upd(
          'DELETE FROM product_prices WHERE product_id=? AND unit_id=? AND currency_code=? AND kind=?',
          [c.product, c.unit, c.cur, c.kind],
        );
        if (c.price != null) {
          await db.ins(
            'INSERT INTO product_prices(product_id,unit_id,currency_code,kind,price) VALUES(?,?,?,?,?)',
            [c.product, c.unit, c.cur, c.kind, c.price],
          );
        }
        await acc.audit(
          'update',
          'product_price',
          c.product,
          newData: {
            'unit': c.unit,
            'currency': c.cur,
            'kind': c.kind,
            'price': c.price,
          },
        );
      }
    });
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
    required List<PPrice> prices,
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
      await db.upd('DELETE FROM product_prices WHERE product_id=?', [pid]);
      for (final p in prices) {
        if (p.price > 0)
          await db.ins(
            'INSERT INTO product_prices(product_id,unit_id,currency_code,kind,price) VALUES(?,?,?,?,?)',
            [pid, p.unitId, p.cur, p.kind, p.price],
          );
      }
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
