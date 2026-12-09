import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';

class PUnit {
  PUnit(this.unitId, this.factor, this.canBuy, this.canSell);
  int unitId, factor;
  bool canBuy, canSell;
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
    session()?.require('products:${id == null ? 'add' : 'edit'}');
    if (name.trim().isEmpty) throw AppException('اسم المادة مطلوب');
    final base = units.where((u) => u.unitId == baseUnitId).firstOrNull;
    if (base == null)
      throw AppException('أضف وحدة المخزون الأساسية ضمن الوحدات');
    for (final u in units) {
      if (u.factor <= 0) throw AppException('معامل التحويل يجب أن يكون موجباً');
    }
    if (base.factor != Fx.fScale)
      throw AppException('معامل الوحدة الأساسية يساوي 1');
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
      for (final u in units) {
        await db.ins(
          'INSERT INTO product_units(product_id,unit_id,factor,can_buy,can_sell) VALUES(?,?,?,?,?) ON CONFLICT(product_id,unit_id) DO UPDATE SET factor=excluded.factor,can_buy=excluded.can_buy,can_sell=excluded.can_sell',
          [pid, u.unitId, u.factor, u.canBuy ? 1 : 0, u.canSell ? 1 : 0],
        );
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
