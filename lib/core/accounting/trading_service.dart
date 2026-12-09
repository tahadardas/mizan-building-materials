import '../database/app_database.dart';
import '../fixed.dart';
import '../permissions/permissions.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';

class ItemInput {
  ItemInput({
    required this.productId,
    required this.unitId,
    required this.qty,
    required this.unitPrice,
    this.originalItemId,
  });
  final int productId, unitId;
  final int qty; // scaled 1e4, in the transaction unit
  final int unitPrice; // scaled 1e4
  final int? originalItemId;
}

class InvoiceInput {
  InvoiceInput({
    required this.docType,
    required this.date,
    required this.currency,
    this.rate = 10000000000,
    this.contactId,
    this.supplierRef,
    this.discount = 0,
    this.transportMode = 'none',
    this.transportAmount = 0,
    this.paid = 0,
    this.cashboxId,
    this.notes,
    required this.items,
    this.freightMode = 'none',
    this.freightAmount = 0,
    this.freightCarrierId,
    this.freightPaid = 0,
    this.freightEquipmentId,
    this.allocMethod = 'value',
    this.originalInvoiceId,
    this.requestKey,
  });
  final String docType, date, currency;
  final int rate;
  final int? contactId,
      cashboxId,
      freightCarrierId,
      freightEquipmentId,
      originalInvoiceId;
  final String? supplierRef, notes, requestKey;
  final int discount, transportAmount, paid, freightAmount, freightPaid;
  final String transportMode, freightMode, allocMethod;
  final List<ItemInput> items;
}

class TradingService {
  TradingService(this.db, this.acc, this.inv, this.session);
  final AppDatabase db;
  final AccountingService acc;
  final InventoryService inv;
  final Session? Function() session;

  String _mod(String t) => t.startsWith('sale') ? 'sales' : 'purchases';
  void _req(String perm) => session()?.require(perm);

  Future<int> _decimals(String cur) async {
    final r = await db.q1('SELECT decimals FROM currencies WHERE code=?', [
      cur,
    ]);
    if (r == null) throw AppException('عملة غير معرّفة: $cur');
    return r['decimals'] as int;
  }

  /// Validates and stores a document as a draft. Returns invoice id.
  Future<int> saveDraft(InvoiceInput i) async {
    _req('${_mod(i.docType)}:add');
    return db.transaction(() => _insert(i));
  }

  /// Saves and posts in one atomic transaction (duplicate-click safe via requestKey).
  Future<int> saveAndPost(InvoiceInput i) async {
    _req('${_mod(i.docType)}:add');
    if (i.requestKey != null) {
      final ex = await db.q1('SELECT id FROM invoices WHERE request_key=?', [
        i.requestKey,
      ]);
      if (ex != null)
        return ex['id'] as int; // already saved: ignore repeated click
    }
    return db.transaction(() async {
      final id = await _insert(i);
      await _post(id);
      return id;
    });
  }

  Future<void> postDraft(int id) async {
    final r = await db.q1('SELECT doc_type FROM invoices WHERE id=?', [id]);
    if (r == null) throw AppException('الفاتورة غير موجودة');
    _req('${_mod(r['doc_type'] as String)}:add');
    await db.transaction(() => _post(id));
  }

  Future<int> _insert(InvoiceInput i) async {
    if (i.items.isEmpty) throw AppException('أضف مادة واحدة على الأقل');
    final dec = await _decimals(i.currency);
    if (i.rate <= 0) throw AppException('سعر الصرف يجب أن يكون موجباً');
    final base = await acc.baseCurrency();
    if (i.currency == base && i.rate != Fx.rScale)
      throw AppException('سعر صرف العملة المحاسبية يساوي 1');
    final isSale = i.docType.startsWith('sale');
    var sub = 0;
    final lines = <(ItemInput, int, int, int)>[];
    for (final it in i.items) {
      if (it.qty <= 0) throw AppException('الكمية يجب أن تكون أكبر من صفر');
      if (it.unitPrice < 0) throw AppException('السعر لا يمكن أن يكون سالباً');
      final p = await db.q1('SELECT active,name FROM products WHERE id=?', [
        it.productId,
      ]);
      if (p == null) throw AppException('مادة غير موجودة');
      if (p['active'] != 1) throw AppException('المادة ${p['name']} موقوفة');
      final u = await inv.unitInfo(it.productId, it.unitId);
      if (i.docType == 'purchase' && !u.canBuy)
        throw AppException('الوحدة غير متاحة للشراء للمادة ${p['name']}');
      if (i.docType == 'sale' && !u.canSell)
        throw AppException('الوحدة غير متاحة للبيع للمادة ${p['name']}');
      final lt = Fx.roundMoney(Fx.lineTotal(it.qty, it.unitPrice), dec);
      sub += lt;
      lines.add((it, u.factor, InventoryService.convert(it.qty, u.factor), lt));
    }
    if (i.discount > sub) throw AppException('الخصم أكبر من الإجمالي');
    var total = sub - i.discount;
    if (isSale && i.docType == 'sale' && i.transportMode == 'separate')
      total += i.transportAmount;
    var remaining = total - i.paid;
    if (i.docType == 'sale_return' || i.docType == 'purchase_return') {
      if (i.originalInvoiceId == null)
        throw AppException('المرتجع يجب أن يرتبط بالفاتورة الأصلية');
    }
    if (i.paid > total)
      throw AppException('المبلغ المدفوع أكبر من إجمالي الفاتورة');
    if (remaining > 0 &&
        i.contactId == null &&
        (i.docType == 'sale' || i.docType == 'purchase')) {
      throw AppException(
        isSale
            ? 'حدد الزبون في المبيعات الآجلة أو الجزئية'
            : 'حدد المورد في المشتريات الآجلة أو الجزئية',
      );
    }
    if ((i.paid > 0 || i.freightPaid > 0) && i.cashboxId == null)
      throw AppException('حدد الصندوق');
    if (i.cashboxId != null) {
      final cb = await db.q1('SELECT currency_code FROM cashboxes WHERE id=?', [
        i.cashboxId,
      ]);
      if (cb == null) throw AppException('صندوق غير موجود');
      if (cb['currency_code'] != i.currency)
        throw AppException('عملة الصندوق يجب أن تطابق عملة الفاتورة');
    }
    if (i.freightMode == 'external' &&
        i.freightAmount > i.freightPaid &&
        i.freightCarrierId == null)
      throw AppException('حدد الناقل لأجرة النقل الآجلة');
    if (i.freightPaid > i.freightAmount)
      throw AppException('المدفوع للناقل أكبر من أجرة النقل');
    final year = acc.fiscalYear(i.date);
    final no = await acc.nextNumber(i.docType, year);
    final id = await db.ins(
      'INSERT INTO invoices(doc_type,number,fiscal_year,date,status,contact_id,currency_code,rate,supplier_ref,subtotal,discount,transport_mode,transport_amount,total,paid,remaining,cashbox_id,original_invoice_id,freight_mode,freight_amount,freight_carrier_id,freight_paid,freight_equipment_id,alloc_method,notes,request_key,created_by,created_at) '
      "VALUES(?,?,?,?,'draft',?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
      [
        i.docType,
        no,
        year,
        i.date,
        i.contactId,
        i.currency,
        i.rate,
        i.supplierRef,
        sub,
        i.discount,
        i.transportMode,
        i.transportAmount,
        total,
        i.paid,
        remaining,
        i.cashboxId,
        i.originalInvoiceId,
        i.freightMode,
        i.freightAmount,
        i.freightCarrierId,
        i.freightPaid,
        i.freightEquipmentId,
        i.allocMethod,
        i.notes,
        i.requestKey,
        acc.userId,
        DateTime.now().toIso8601String(),
      ],
    );
    for (final l in lines) {
      await db.ins(
        'INSERT INTO invoice_items(invoice_id,product_id,unit_id,qty,factor,qty_base,unit_price,line_total,original_item_id) VALUES(?,?,?,?,?,?,?,?,?)',
        [
          id,
          l.$1.productId,
          l.$1.unitId,
          l.$1.qty,
          l.$2,
          l.$3,
          l.$1.unitPrice,
          l.$4,
          l.$1.originalItemId,
        ],
      );
    }
    await acc.audit(
      'create',
      'invoice',
      id,
      newData: {'type': i.docType, 'no': '$year-$no', 'total': total},
    );
    return id;
  }

  /// Splits [total] proportionally to [weights]; last gets the remainder.
  static List<int> shareOut(int total, List<int> weights) {
    final sum = weights.fold<int>(0, (a, b) => a + b);
    final out = <int>[];
    var used = 0;
    for (var k = 0; k < weights.length; k++) {
      if (k == weights.length - 1) {
        out.add(total - used);
      } else {
        final v = sum == 0 ? 0 : Fx.mulDiv(total, weights[k], sum);
        out.add(v);
        used += v;
      }
    }
    return out;
  }

  Future<void> _post(int id) async {
    final h = await db.q1('SELECT * FROM invoices WHERE id=?', [id]);
    if (h == null) throw AppException('الفاتورة غير موجودة');
    if (h['status'] != 'draft')
      throw AppException('المستند مرحّل أو ملغى مسبقاً');
    final items = await db.q(
      'SELECT * FROM invoice_items WHERE invoice_id=? ORDER BY id',
      [id],
    );
    final date = h['date'] as String;
    await acc.checkPeriodOpen(date);
    final type = h['doc_type'] as String;
    final no = '${h['fiscal_year']}-${h['number']}';
    switch (type) {
      case 'purchase':
        await _postPurchase(h, items, no);
      case 'sale':
        await _postSale(h, items, no);
      case 'sale_return':
        await _postSaleReturn(h, items, no);
      case 'purchase_return':
        await _postPurchaseReturn(h, items, no);
    }
    await db.upd(
      "UPDATE invoices SET status='posted', posted_at=? WHERE id=?",
      [DateTime.now().toIso8601String(), id],
    );
    await acc.audit('post', 'invoice', id, newData: {'type': type, 'no': no});
  }

  Future<void> _postPurchase(DRow h, List<DRow> items, String no) async {
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final contact = h['contact_id'] as int?, cashbox = h['cashbox_id'] as int?;
    final disc = h['discount'] as int;
    final f = h['freight_amount'] as int;
    final mode = h['freight_mode'] as String;
    final fPaid = mode == 'external' ? h['freight_paid'] as int : 0;
    final net = shareOut(
      h['subtotal'] as int,
      items.map((e) => e['line_total'] as int).toList(),
    );
    final discs = shareOut(
      disc,
      items.map((e) => e['line_total'] as int).toList(),
    );
    final nets = [
      for (var k = 0; k < items.length; k++)
        (items[k]['line_total'] as int) - discs[k],
    ];
    final byQty = h['alloc_method'] == 'qty';
    final fAlloc = f == 0
        ? List.filled(items.length, 0)
        : shareOut(
            f,
            items
                .map(
                  (e) => byQty
                      ? e['qty_base'] as int
                      : (e['line_total'] as int) - 0,
                )
                .toList(),
          );
    final total = h['total'] as int,
        paid = h['paid'] as int,
        remaining = h['remaining'] as int;
    if (net.isEmpty) return;
    final cashOut = paid + fPaid;
    final apCarrier = mode == 'external' ? f - fPaid : 0;
    final lines = <JLine>[
      if (cashOut > 0)
        JLine.cr(
          '1010',
          cashOut,
          currency: cur,
          rate: rate,
          cashboxId: cashbox,
        ),
      if (remaining > 0)
        JLine.cr(
          '2100',
          remaining,
          currency: cur,
          rate: rate,
          contactId: contact,
        ),
      if (apCarrier > 0)
        JLine.cr(
          '2100',
          apCarrier,
          currency: cur,
          rate: rate,
          contactId: h['freight_carrier_id'] as int?,
          memo: 'أجرة نقل',
        ),
      if (mode == 'own' && f > 0)
        JLine.cr('4900', f, currency: cur, rate: rate, memo: 'تحميل نقل داخلي'),
    ];
    var creditBase = 0;
    for (final l in lines) {
      creditBase += Fx.toBase(l.amount, l.rate);
    }
    lines.insert(
      0,
      JLine.dr(
        '1100',
        total + f,
        currency: cur,
        rate: rate,
        baseOverride: creditBase,
      ),
    );
    final shares = shareOut(creditBase, [
      for (var k = 0; k < items.length; k++) nets[k] + fAlloc[k],
    ]);
    for (var k = 0; k < items.length; k++) {
      final it = items[k];
      final qb = it['qty_base'] as int;
      await inv.move(
        productId: it['product_id'] as int,
        date: date,
        type: 'purchase',
        qtyBase: qb,
        valueBase: shares[k],
        sourceType: 'invoice',
        sourceId: id,
        docNo: 'ش-$no',
      );
      await db.upd(
        'UPDATE invoice_items SET unit_cost_base=?, alloc_freight=? WHERE id=?',
        [Fx.mulDiv(shares[k], Fx.qScale, qb), fAlloc[k], it['id']],
      );
    }
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'فاتورة مشتريات $no',
      lines: lines,
    );
    if (mode == 'own' && f > 0) {
      await db.upd(
        'UPDATE equipment_trips SET purchase_invoice_id=? WHERE purchase_invoice_id IS NULL AND kind=? AND equipment_id=? AND date<=? AND currency_code=?',
        [id, 'inbound', h['freight_equipment_id'], date, cur],
      );
    }
  }

  Future<void> _postSale(DRow h, List<DRow> items, String no) async {
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final contact = h['contact_id'] as int?, cashbox = h['cashbox_id'] as int?;
    final base = await acc.baseCurrency();
    var cogs = 0;
    for (final it in items) {
      final qb = it['qty_base'] as int;
      final cost = await inv.move(
        productId: it['product_id'] as int,
        date: date,
        type: 'sale',
        qtyBase: -qb,
        sourceType: 'invoice',
        sourceId: id,
        docNo: 'ب-$no',
      );
      cogs += cost;
      await db.upd('UPDATE invoice_items SET unit_cost_base=? WHERE id=?', [
        Fx.mulDiv(cost, Fx.qScale, qb),
        it['id'],
      ]);
    }
    final paid = h['paid'] as int, remaining = h['remaining'] as int;
    final transport = h['transport_mode'] == 'separate'
        ? h['transport_amount'] as int
        : 0;
    final dPaid = paid > 0 ? Fx.toBase(paid, rate) : 0;
    final dRem = remaining > 0 ? Fx.toBase(remaining, rate) : 0;
    final tBase = transport > 0 ? Fx.toBase(transport, rate) : 0;
    final revenue = (h['subtotal'] as int) - (h['discount'] as int);
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'فاتورة مبيعات $no',
      lines: [
        if (paid > 0)
          JLine.dr('1010', paid, currency: cur, rate: rate, cashboxId: cashbox),
        if (remaining > 0)
          JLine.dr(
            '1200',
            remaining,
            currency: cur,
            rate: rate,
            contactId: contact,
          ),
        JLine.cr(
          '4100',
          revenue,
          currency: cur,
          rate: rate,
          baseOverride: dPaid + dRem - tBase,
        ),
        if (transport > 0)
          JLine.cr('4200', transport, currency: cur, rate: rate),
        if (cogs > 0) JLine.dr('5100', cogs, currency: base),
        if (cogs > 0) JLine.cr('1100', cogs, currency: base),
      ],
    );
  }

  Future<DRow> _original(DRow h, String expectType) async {
    final o = await db.q1('SELECT * FROM invoices WHERE id=?', [
      h['original_invoice_id'],
    ]);
    if (o == null || o['doc_type'] != expectType || o['status'] != 'posted')
      throw AppException('الفاتورة الأصلية غير صالحة للإرجاع');
    if (o['currency_code'] != h['currency_code'] || o['rate'] != h['rate'])
      throw AppException('عملة وسعر صرف المرتجع يجب أن تطابق الفاتورة الأصلية');
    return o;
  }

  Future<DRow> _origItem(DRow it, int origInvoice) async {
    final oi = await db.q1(
      'SELECT * FROM invoice_items WHERE id=? AND invoice_id=?',
      [it['original_item_id'], origInvoice],
    );
    if (oi == null)
      throw AppException('بند المرتجع غير مرتبط بالفاتورة الأصلية');
    final returned = await db.scalarInt(
      "SELECT COALESCE(SUM(ii.qty_base),0) FROM invoice_items ii JOIN invoices v ON v.id=ii.invoice_id WHERE ii.original_item_id=? AND v.status='posted' AND ii.invoice_id<>?",
      [oi['id'], it['invoice_id']],
    );
    if ((it['qty_base'] as int) + returned > (oi['qty_base'] as int))
      throw AppException('كمية المرتجع تتجاوز الكمية المتبقية القابلة للإرجاع');
    return oi;
  }

  Future<void> _postSaleReturn(DRow h, List<DRow> items, String no) async {
    final o = await _original(h, 'sale');
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final base = await acc.baseCurrency();
    var cost = 0;
    for (final it in items) {
      final oi = await _origItem(it, o['id'] as int);
      final qb = it['qty_base'] as int;
      final c = Fx.mulDiv(oi['unit_cost_base'] as int, qb, Fx.qScale);
      await inv.move(
        productId: it['product_id'] as int,
        date: date,
        type: 'sale_return',
        qtyBase: qb,
        valueBase: c,
        sourceType: 'invoice',
        sourceId: id,
        docNo: 'مب-$no',
      );
      await db.upd('UPDATE invoice_items SET unit_cost_base=? WHERE id=?', [
        oi['unit_cost_base'],
        it['id'],
      ]);
      cost += c;
    }
    final total = h['total'] as int,
        paid = h['paid'] as int,
        remaining = h['remaining'] as int;
    if (remaining > 0 && o['contact_id'] == null)
      throw AppException('زبون نقدي: يجب أن يكون المرتجع نقدياً بالكامل');
    final cr =
        (paid > 0 ? Fx.toBase(paid, rate) : 0) +
        (remaining > 0 ? Fx.toBase(remaining, rate) : 0);
    await db.upd('UPDATE invoices SET contact_id=? WHERE id=?', [
      o['contact_id'],
      id,
    ]);
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'مرتجع مبيعات $no',
      lines: [
        JLine.dr('4100', total, currency: cur, rate: rate, baseOverride: cr),
        if (paid > 0)
          JLine.cr(
            '1010',
            paid,
            currency: cur,
            rate: rate,
            cashboxId: h['cashbox_id'] as int?,
          ),
        if (remaining > 0)
          JLine.cr(
            '1200',
            remaining,
            currency: cur,
            rate: rate,
            contactId: o['contact_id'] as int?,
          ),
        if (cost > 0) JLine.dr('1100', cost, currency: base),
        if (cost > 0) JLine.cr('5100', cost, currency: base),
      ],
    );
  }

  Future<void> _postPurchaseReturn(DRow h, List<DRow> items, String no) async {
    final o = await _original(h, 'purchase');
    final id = h['id'] as int,
        cur = h['currency_code'] as String,
        rate = h['rate'] as int,
        date = h['date'] as String;
    final base = await acc.baseCurrency();
    var cost = 0;
    for (final it in items) {
      final oi = await _origItem(it, o['id'] as int);
      final qb = it['qty_base'] as int;
      final c = Fx.mulDiv(oi['unit_cost_base'] as int, qb, Fx.qScale);
      final used = await inv.move(
        productId: it['product_id'] as int,
        date: date,
        type: 'purchase_return',
        qtyBase: -qb,
        costOverrideValue: c,
        sourceType: 'invoice',
        sourceId: id,
        docNo: 'مش-$no',
      );
      await db.upd('UPDATE invoice_items SET unit_cost_base=? WHERE id=?', [
        oi['unit_cost_base'],
        it['id'],
      ]);
      cost += used;
    }
    final paid = h['paid'] as int, remaining = h['remaining'] as int;
    if (remaining > 0 && o['contact_id'] == null)
      throw AppException('مورد غير محدد: يجب أن يكون الاسترداد نقدياً بالكامل');
    final dr =
        (paid > 0 ? Fx.toBase(paid, rate) : 0) +
        (remaining > 0 ? Fx.toBase(remaining, rate) : 0);
    await db.upd('UPDATE invoices SET contact_id=? WHERE id=?', [
      o['contact_id'],
      id,
    ]);
    await acc.post(
      date: date,
      sourceType: 'invoice',
      sourceId: id,
      description: 'مرتجع مشتريات $no',
      lines: [
        if (paid > 0)
          JLine.dr(
            '1010',
            paid,
            currency: cur,
            rate: rate,
            cashboxId: h['cashbox_id'] as int?,
          ),
        if (remaining > 0)
          JLine.dr(
            '2100',
            remaining,
            currency: cur,
            rate: rate,
            contactId: o['contact_id'] as int?,
          ),
        JLine.cr('1100', cost, currency: base),
        if (dr > cost)
          JLine.cr('5600', 0, currency: base, baseOverride: dr - cost),
        if (cost > dr)
          JLine.dr('5600', 0, currency: base, baseOverride: cost - dr),
      ],
    );
  }

  /// Cancel a posted (or draft) document. Posted: reverses journal and stock.
  Future<void> cancel(int id, String reason) async {
    final h = await db.q1('SELECT * FROM invoices WHERE id=?', [id]);
    if (h == null) throw AppException('الفاتورة غير موجودة');
    _req('${_mod(h['doc_type'] as String)}:cancel');
    await db.transaction(() async {
      final st = h['status'];
      if (st == 'cancelled') throw AppException('المستند ملغى مسبقاً');
      if (st == 'posted') {
        final rets = await db.scalarInt(
          "SELECT COUNT(*) FROM invoices WHERE original_invoice_id=? AND status='posted'",
          [id],
        );
        if (rets > 0)
          throw AppException(
            'لا يمكن إلغاء فاتورة لها مرتجعات مرحلة. ألغِ المرتجعات أولاً',
          );
        final today = DateTime.now().toIso8601String().substring(0, 10);
        await inv.reverseSource('invoice', id, today);
        await acc.reverse(
          'invoice',
          id,
          today,
          'إلغاء فاتورة ${h['fiscal_year']}-${h['number']}',
        );
        await db.upd(
          'UPDATE equipment_trips SET purchase_invoice_id=NULL WHERE purchase_invoice_id=? AND ?=\'own\'',
          [id, h['freight_mode']],
        );
      }
      await db.upd(
        "UPDATE invoices SET status='cancelled', cancelled_at=?, notes=COALESCE(notes,'')||? WHERE id=?",
        [DateTime.now().toIso8601String(), ' [إلغاء: $reason]', id],
      );
      await acc.audit(
        'cancel',
        'invoice',
        id,
        oldData: {'status': st},
        newData: {'reason': reason},
      );
    });
  }
}
