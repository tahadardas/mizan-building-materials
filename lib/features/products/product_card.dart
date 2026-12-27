import '../../app/actions.dart';
import '../../core/widgets/grid_model.dart' show sqlWords;
import '../../core/widgets/commands.dart';
import '../../core/widgets/unsaved.dart';
import '../../core/widgets/paged.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart' show AppException;
import '../../core/accounting/product_service.dart';
import '../../core/permissions/permissions.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';

Future<bool?> showProductCard(BuildContext c, [int? id]) =>
    showDialog<bool>(context: c, builder: (_) => ProductCard(id));

class _UnitRow {
  _UnitRow(
    this.unitId, {
    this.perBase = true,
    String val = '1',
    this.canBuy = true,
    this.canSell = true,
    this.confirmed = false,
  }) : val = TextEditingController(text: val);
  int? unitId;
  bool
  perBase; // true: "N of this unit in one base unit"; false: "1 unit = X base"
  final TextEditingController val;
  bool canBuy, canSell, confirmed;
  final prices = <String, TextEditingController>{}; // "CUR|kind"
  /// The unit the row was loaded as, and the prices it was shown with.
  int? loadedUnit;
  final loaded = <String, int?>{};
}

String _priceText(int? v) =>
    v == null ? '' : Fx.fmt(v, Fx.mScale, trim: true).replaceAll(',', '');

class ProductCard extends ConsumerStatefulWidget {
  const ProductCard(this.id, {super.key});
  final int? id;
  @override
  ConsumerState<ProductCard> createState() => _S();
}

class _S extends ConsumerState<ProductCard>
    with SingleTickerProviderStateMixin, Unsaved<ProductCard> {
  late final TabController tc;
  final code = TextEditingController(),
      name = TextEditingController(),
      minStock = TextEditingController(),
      barcode = TextEditingController(),
      notes = TextEditingController();
  int? category, baseUnit;
  bool active = true, loading = true, busy = false;
  List<Opt> cats = [], units = [];
  List<String> curs = [];
  final rows = <_UnitRow>[];
  late DRow? p;

  /// The units as read when the card was opened, and how each was shown.
  final loadedUnits = <PUnit>[];
  final shownUnits = <int, (String, bool)>{};

  /// Every price of the material as last read, "unit|CUR|kind".
  final known = <String, int>{};

  @override
  void initState() {
    super.initState();
    tc = TabController(length: 6, vsync: this);
    _load();
  }

  Future<void> _load() async {
    final sv = ref.read(servicesProvider);
    final db = sv.db;
    cats = (await db.q(
      'SELECT id,name FROM product_categories WHERE active=1 ORDER BY name',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    units = (await db.q(
      'SELECT id,name FROM units WHERE active=1 ORDER BY name',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    curs = (await db.q(
      'SELECT code FROM currencies WHERE active=1 ORDER BY is_base DESC, code',
    )).map((r) => r['code'] as String).toList();
    p = widget.id == null
        ? null
        : await db.q1('SELECT * FROM products WHERE id=?', [widget.id]);
    if (p != null) {
      code.text = p!['code'] as String;
      name.text = p!['name'] as String;
      category = p!['category_id'] as int?;
      baseUnit = p!['base_unit_id'] as int;
      minStock.text = Fx.fmt(
        p!['min_stock'] as int,
        Fx.qScale,
        trim: true,
      ).replaceAll(',', '');
      barcode.text = (p!['barcode'] as String?) ?? '';
      notes.text = (p!['notes'] as String?) ?? '';
      active = p!['active'] == 1;
      final us = await db.q(
        'SELECT * FROM product_units WHERE product_id=? AND active=1 ORDER BY id',
        [widget.id],
      );
      await _readPrices();
      for (final u in us) {
        final f = u['factor'] as int;
        final small = f < Fx.fScale;
        final r = _UnitRow(
          u['unit_id'] as int,
          perBase: small || f == Fx.fScale,
          val: small
              ? Fx.fmt(
                  Fx.mulDiv(Fx.fScale, Fx.mScale, f),
                  Fx.mScale,
                  trim: true,
                ).replaceAll(',', '')
              : Fx.fmt(
                  Fx.mulDiv(f, Fx.mScale, Fx.fScale),
                  Fx.mScale,
                  trim: true,
                ).replaceAll(',', ''),
          canBuy: u['can_buy'] == 1,
          canSell: u['can_sell'] == 1,
          confirmed: u['factor_confirmed'] == 1,
        );
        if (!small && f != Fx.fScale) r.perBase = false;
        _ensurePrices(r);
        r.loadedUnit = r.unitId;
        loadedUnits.add(
          PUnit(
            r.unitId!,
            f,
            r.canBuy,
            r.canSell,
            confirmed: r.confirmed,
          ),
        );
        shownUnits[r.unitId!] = (r.val.text, r.perBase);
        for (final e in r.prices.entries) {
          r.loaded[e.key] = known['${r.unitId}|${e.key}'];
          e.value.text = _priceText(r.loaded[e.key]);
        }
        rows.add(r);
      }
    } else {
      code.text = await sv.products.nextCode();
    }
    if (!mounted) return;
    setState(() => loading = false);
    markClean();
  }

  Future<void> _readPrices() async {
    final rows = await ref
        .read(servicesProvider)
        .db
        .q('SELECT * FROM product_prices WHERE product_id=?', [widget.id]);
    known
      ..clear()
      ..addAll({
        for (final x in rows)
          '${x['unit_id']}|${x['currency_code']}|${x['kind']}':
              x['price'] as int,
      });
  }

  /// Another window saved: prices not being typed here follow it.
  Future<void> _followPrices() async {
    if (widget.id == null || loading || busy) return;
    await _readPrices();
    if (!mounted) return;
    final clean = !isDirty;
    setState(() {
      for (final r in rows) {
        if (r.unitId == null || r.unitId != r.loadedUnit) continue;
        for (final e in r.prices.entries) {
          if (e.value.text != _priceText(r.loaded[e.key])) continue;
          r.loaded[e.key] = known['${r.unitId}|${e.key}'];
          e.value.text = _priceText(r.loaded[e.key]);
        }
      }
    });
    if (clean) markClean();
  }

  void _ensurePrices(_UnitRow r) {
    for (final c in curs) {
      for (final k in ['wholesale', 'retail']) {
        r.prices.putIfAbsent('$c|$k', () => TextEditingController());
      }
    }
  }

  @override
  bool get saving => busy;

  @override
  String snapshot() => [
    code.text,
    name.text,
    minStock.text,
    barcode.text,
    notes.text,
    category,
    baseUnit,
    active,
    for (final r in rows)
      [
        r.unitId,
        r.val.text,
        r.perBase,
        r.canBuy,
        r.canSell,
        r.confirmed,
        for (final e in r.prices.entries)
          if (e.value.text.isNotEmpty) '${e.key}=${e.value.text}',
      ].join(','),
  ].join('|');

  Future<void> _save() async {
    if (busy) return;
    final sv = ref.read(servicesProvider);
    setState(() => busy = true);
    final ok = await guard(context, () async {
      if (baseUnit == null) throw ArgumentError('اختر وحدة المخزون الأساسية');
      final us = <PUnit>[];
      final ps = <PriceChange>[];
      final seen = <int>{};
      for (final r in rows) {
        if (r.unitId == null) continue;
        if (!seen.add(r.unitId!)) throw ArgumentError('وحدة مكررة');
        final v = Fx.tryParse(r.val.text, Fx.mScale) ?? 0;
        if (v <= 0)
          throw ArgumentError('معامل التحويل يجب أن يكون أكبر من صفر');
        // a factor not retyped is sent as stored, not as rounded on screen
        final f = r.unitId == baseUnit
            ? Fx.fScale
            : shownUnits[r.unitId] == (r.val.text, r.perBase)
            ? loadedUnits.firstWhere((u) => u.unitId == r.unitId).factor
            : (r.perBase
                  ? Fx.mulDiv(Fx.fScale, Fx.mScale, v)
                  : Fx.mulDiv(v, Fx.fScale, Fx.mScale));
        us.add(
          PUnit(r.unitId!, f, r.canBuy, r.canSell, confirmed: r.confirmed),
        );
        final same = r.unitId == r.loadedUnit;
        for (final e in r.prices.entries) {
          final t = e.value.text.trim();
          final shown = same ? r.loaded[e.key] : null;
          if (t == _priceText(shown)) continue;
          final price = t.isEmpty ? null : Fx.tryParse(t, Fx.mScale);
          if (t.isNotEmpty && (price == null || price < 0)) {
            throw AppException('سعر غير صالح: $t');
          }
          ps.add((
            product: widget.id ?? 0,
            unit: r.unitId!,
            cur: e.key.split('|')[0],
            kind: e.key.split('|')[1],
            was: same ? shown : known['${r.unitId}|${e.key}'],
            price: price,
          ));
        }
      }
      try {
        await sv.products.save(
        id: widget.id,
        code: code.text,
        name: name.text,
        categoryId: category,
        baseUnitId: baseUnit!,
        minStock: Fx.tryParse(minStock.text, Fx.qScale) ?? 0,
        barcode: barcode.text.trim().isEmpty ? null : barcode.text.trim(),
        notes: notes.text,
        active: active,
        units: us,
        prices: ps,
        was: p,
        wasUnits: loadedUnits,
      );
      } on PriceConflict catch (e) {
        // the user has now been told the current values: saving again is a
        // decision to replace them
        for (final r in rows) {
          for (final k in r.prices.keys) {
            final key = '${widget.id}|${r.unitId}|$k';
            if (!e.now.containsKey(key)) continue;
            r.loaded[k] = e.now[key];
            final now = e.now[key];
            if (now == null) {
              known.remove('${r.unitId}|$k');
            } else {
              known['${r.unitId}|$k'] = now;
            }
          }
        }
        rethrow;
      }
    }, ok: 'تم حفظ المادة');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context, true);
  }

  Widget _basic() => SingleChildScrollView(
    padding: const EdgeInsets.all(14),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(child: TF(code, 'رمز المادة')),
            gap(),
            Expanded(flex: 2, child: TF(name, 'اسم المادة', autofocus: true)),
          ],
        ),
        gap(),
        Row(
          children: [
            Expanded(
              child: DD(
                label: 'مجموعة المادة',
                options: cats,
                value: category,
                allowNone: true,
                onChanged: (v) => setState(() => category = v as int?),
              ),
            ),
            gap(),
            Expanded(
              child: IgnorePointer(
                ignoring: widget.id != null && p != null,
                child: DD(
                  label: 'وحدة المخزون الأساسية',
                  options: units,
                  value: baseUnit,
                  onChanged: (v) {
                    setState(() {
                      baseUnit = v as int?;
                      if (v != null && !rows.any((r) => r.unitId == v)) {
                        final r = _UnitRow(v, val: '1');
                        _ensurePrices(r);
                        rows.insert(0, r);
                      }
                    });
                  },
                ),
              ),
            ),
          ],
        ),
        gap(),
        Row(
          children: [
            Expanded(child: TF(minStock, 'الحد الأدنى للمخزون', num: true)),
            gap(),
            Expanded(child: TF(barcode, 'الباركود (اختياري)')),
          ],
        ),
        gap(),
        TF(notes, 'ملاحظات', lines: 2),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('المادة فعالة'),
          value: active,
          onChanged: (v) => setState(() => active = v),
        ),
        const Text(
          'لا يمكن تعديل الرصيد من هنا؛ الرصيد يتغير فقط بالمستندات (شراء/بيع/جرد/رصيد افتتاحي).',
          style: TextStyle(color: C.muted, fontSize: 12),
        ),
      ],
    ),
  );

  Widget _unitsTab() {
    final baseName =
        units.where((u) => u.id == baseUnit).firstOrNull?.label ?? 'الأساسية';
    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'وحدة المخزون: $baseName. عرّف وحدات الشراء والبيع ومعامل تحويل كل منها (يخص هذه المادة وحدها).',
            style: const TextStyle(color: C.muted),
          ),
          gap(),
          for (var i = 0; i < rows.length; i++) _unitCard(rows[i], baseName, i),
          OutlinedButton.icon(style: Act.add.quiet, 
            onPressed: baseUnit == null
                ? null
                : () => setState(() {
                    final r = _UnitRow(null, val: '1');
                    _ensurePrices(r);
                    rows.add(r);
                  }),
            icon: const Icon(Icons.add),
            label: const Text('إضافة وحدة'),
          ),
        ],
      ),
    );
  }

  Widget _unitCard(_UnitRow r, String baseName, int i) {
    final isBase = r.unitId != null && r.unitId == baseUnit;
    final unitName =
        units.where((u) => u.id == r.unitId).firstOrNull?.label ?? 'الوحدة';
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: IgnorePointer(
                    ignoring: isBase,
                    child: DD(
                      label: 'الوحدة',
                      options: units,
                      value: r.unitId,
                      onChanged: (v) => setState(() => r.unitId = v as int?),
                    ),
                  ),
                ),
                gap(),
                if (!isBase) ...[
                  SizedBox(
                    width: 190,
                    child: DD(
                      label: 'طريقة التحويل',
                      options: const [
                        Opt(true, 'عدد منها في الأساسية'),
                        Opt(false, '1 منها = كم أساسية'),
                      ],
                      value: r.perBase,
                      onChanged: (v) => setState(() => r.perBase = v as bool),
                    ),
                  ),
                  gap(),
                  SizedBox(
                    width: 110,
                    child: TF(r.val, r.perBase ? 'العدد' : 'الكمية', num: true),
                  ),
                ] else
                  const Text(
                    'الأساسية (معامل 1)',
                    style: TextStyle(color: C.muted),
                  ),
                gap(),
                Checkbox(
                  value: r.canBuy,
                  onChanged: (v) => setState(() => r.canBuy = v ?? false),
                ),
                const Text('شراء'),
                Checkbox(
                  value: r.canSell,
                  onChanged: (v) => setState(() => r.canSell = v ?? false),
                ),
                const Text('بيع'),
                if (!isBase) ...[
                  gap(),
                  Checkbox(
                    value: r.confirmed,
                    onChanged: ref.read(sessionProvider).allows('units.approve')
                        ? (v) => setState(() => r.confirmed = v ?? false)
                        : null,
                  ),
                  Text(
                    r.confirmed
                        ? 'معامل معتمد'
                        : 'معامل غير معتمد (لن تعمل الوحدة)',
                    style: TextStyle(
                      color: r.confirmed ? C.success : C.danger,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
            if (!isBase && r.unitId != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  r.perBase
                      ? 'كل $baseName = ${r.val.text} $unitName'
                      : '1 $unitName = ${r.val.text} $baseName',
                  style: const TextStyle(color: C.accent, fontSize: 12),
                ),
              ),
            gap(),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in curs)
                  for (final k in ['wholesale', 'retail'])
                    SizedBox(
                      width: 150,
                      child: TF(
                        r.prices['$c|$k']!,
                        '${k == 'wholesale' ? 'جملة' : 'مفرق'} $c',
                        num: true,
                      ),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _balanceTab() => AsyncBox<(({int qty, int value}), DRow?)>(
    future: () async {
      final sv = ref.read(servicesProvider);
      final b = await sv.inventory.balance(widget.id!);
      return (
        b,
        await sv.db.q1('SELECT u.name FROM units u WHERE u.id=?', [baseUnit]),
      );
    }(),
    builder: (_, d) {
      final s = ref.read(sessionProvider)!;
      final b = d.$1;
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'الرصيد الحالي: ${Fx.qty(b.qty)} ${d.$2?['name'] ?? ''}',
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: C.primary,
              ),
            ),
            gap(),
            if (s.canSeeCost)
              Text(
                'متوسط التكلفة (عملة محاسبية): ${b.qty > 0 ? Fx.money(Fx.mulDiv(b.value, Fx.qScale, b.qty), decimals: 4) : '0'}    |    قيمة المخزون: ${Fx.money(b.value)}',
              ),
            if ((minStock.text.isNotEmpty) &&
                b.qty <= (Fx.tryParse(minStock.text, Fx.qScale) ?? 0))
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'تنبيه: الرصيد وصل إلى الحد الأدنى',
                  style: TextStyle(
                    color: C.danger,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );

  Widget _moves() => PagedBox(
    upward: true,
    query: ref.read(servicesProvider).db.q,
    // cost columns are not even read without the right to see them
    sql:
        "SELECT date,${sqlWords('type', const {'opening': 'رصيد افتتاحي', 'purchase': 'شراء', 'sale': 'بيع', 'purchase_return': 'مرتجع شراء', 'sale_return': 'مرتجع بيع', 'count_gain': 'زيادة جرد', 'count_loss': 'نقصان جرد', 'waste': 'تلف/هدر', 'reversal': 'عكس'})} type_h,CASE WHEN doc_no LIKE 'ش-%' THEN 'فا-مش '||substr(doc_no,3) WHEN doc_no LIKE 'ب-%' THEN 'فا-مب '||substr(doc_no,3) WHEN doc_no LIKE 'مب-%' THEN 'مر-مب '||substr(doc_no,4) WHEN doc_no LIKE 'مش-%' THEN 'مر-مش '||substr(doc_no,4) ELSE doc_no END doc_h,qty_base,${ref.read(sessionProvider)!.canSeeCost ? 'unit_cost_base,value_base,' : ''}doc_no,notes FROM inventory_movements WHERE product_id=? AND NOT (source_type='invoice' AND source_id IN (SELECT id FROM invoices WHERE number<0)) ORDER BY date DESC,id DESC",
    args: [widget.id],
    builder: (_, rows) {
      final s = ref.read(sessionProvider)!;
      return Padding(
        padding: const EdgeInsets.all(10),
        child: DataGrid(
          copyModule: 'inventory',
          cols: [
            const Col('التاريخ', 'date', flex: 2),
            const Col('النوع', 'type_h', flex: 2),
            const Col('الكمية', 'qty_base', type: CT.qty),
            if (s.canSeeCost)
              const Col('تكلفة الوحدة', 'unit_cost_base', type: CT.money),
            if (s.canSeeCost) const Col('القيمة', 'value_base', type: CT.money),
            const Col('المستند', 'doc_h', flex: 2),
          ],
          rows: rows,
        ),
      );
    },
  );

  Widget _docs() => PagedBox(
    upward: true,
    query: ref.read(servicesProvider).db.q,
    sql:
        "SELECT v.date,${sqlWords('v.doc_type', const {'sale': 'فا-مب', 'purchase': 'فا-مش', 'sale_return': 'مر-مب', 'purchase_return': 'مر-مش'})} type_h,v.doc_type,v.fiscal_year,v.number,v.currency_code cur,v.status,i.qty,i.unit_price,i.line_total,u.name unit,c.name party FROM invoice_items i JOIN invoices v ON v.id=i.invoice_id JOIN units u ON u.id=i.unit_id LEFT JOIN contacts c ON c.id=v.contact_id WHERE i.product_id=? AND ((? AND v.doc_type IN ('sale','sale_return')) OR (? AND v.doc_type IN ('purchase','purchase_return'))) ORDER BY v.date DESC, v.id DESC",
    args: [
      widget.id,
      ref.read(sessionProvider).allows('sales:view') ? 1 : 0,
      ref.read(sessionProvider).allows('purchases:view') &&
              ref.read(sessionProvider).allows('cost.view')
          ? 1
          : 0,
    ],
    builder: (_, rows) => Padding(
      padding: const EdgeInsets.all(10),
      child: DataGrid(
        copyModule: 'products',
        cols: [
          const Col('التاريخ', 'date', flex: 2),
          const Col('النوع', 'type_h', flex: 2),
          Col('الرقم', 'number', fmt: docNo),
          const Col('الطرف', 'party', flex: 2),
          const Col('الكمية', 'qty', type: CT.qty),
          const Col('الوحدة', 'unit'),
          const Col('السعر', 'unit_price', type: CT.money, curKey: 'cur'),
          const Col('الإجمالي', 'line_total', type: CT.money, curKey: 'cur'),
          const Col('الحالة', 'status', type: CT.status),
        ],
        rows: rows,
      ),
    ),
  );

  Widget _profit() {
    final s = ref.read(sessionProvider)!;
    if (!s.canSeeCost || !s.canSeeProfit)
      return const Center(
        child: Text(
          'غير مصرح بالاطلاع على التكلفة والربحية',
          style: TextStyle(color: C.muted),
        ),
      );
    return AsyncBox<DRow?>(
      future: ref
          .read(servicesProvider)
          .profit
          .byProduct(from: '0000-01-01', to: '9999-12-31', productId: widget.id)
          .then(
            (l) => l.isEmpty
                ? {'q': 0, 'rev': 0, 'cost': 0, 'provisional': false}
                : l.first,
          ),
      builder: (_, r) {
        final rev = r!['rev'] as int, cost = r['cost'] as int;
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('الكمية المباعة: ${Fx.qty(r['q'] as int)}'),
              Text('المبيعات (عملة محاسبية): ${Fx.money(rev)}'),
              Text('تكلفة المباع (صافي المرتجعات): ${Fx.money(cost)}'),
              if (r['provisional'] == true)
                Text(
                  'حالة التكلفة — ${r['status']}؛ الربح غير نهائي.',
                  style: const TextStyle(color: C.danger),
                ),
              Text(
                'الربح الإجمالي: ${Fx.money(rev - cost)}',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  color: C.success,
                  fontSize: 18,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(tickProvider, (_, _) => _followPrices());
    final isNew = widget.id == null;
    return guarded(
      KeyScope(
        bindings: {
          once(LogicalKeyboardKey.keyS, control: true): _save,
          once(LogicalKeyboardKey.escape): closeWindow,
        },
        child: Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920, maxHeight: 660),
            child: loading
                ? const SizedBox(
                    height: 200,
                    child: Center(child: CircularProgressIndicator()),
                  )
                : Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Text(
                              isNew
                                  ? 'بطاقة مادة جديدة'
                                  : 'بطاقة مادة: ${name.text}',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: C.primary,
                              ),
                            ),
                            const Spacer(),
                            BusyButton(
                              busy: busy,
                              onPressed: busy ? null : _save,
                              label: 'حفظ (Ctrl+S)',
                            ),
                            gap(),
                            OutlinedButton(style: Act.close.quiet, 
                              onPressed: closeWindow,
                              child: const Text('إغلاق'),
                            ),
                          ],
                        ),
                        TabBar(
                          controller: tc,
                          isScrollable: true,
                          tabAlignment: TabAlignment.start,
                          tabs: [
                            for (final t in [
                              'المعلومات الأساسية',
                              'الوحدات والأسعار',
                              'الرصيد الحالي',
                              'حركة المادة',
                              'المشتريات والمبيعات',
                              'التكلفة والربحية',
                            ])
                              Tab(text: t, height: 38),
                          ],
                        ),
                        Expanded(
                          child: TabBarView(
                            controller: tc,
                            physics: const NeverScrollableScrollPhysics(),
                            children: [
                              _basic(),
                              _unitsTab(),
                              isNew
                                  ? const Center(
                                      child: Text('احفظ المادة أولاً'),
                                    )
                                  : _balanceTab(),
                              isNew
                                  ? const Center(
                                      child: Text('احفظ المادة أولاً'),
                                    )
                                  : _moves(),
                              isNew
                                  ? const Center(
                                      child: Text('احفظ المادة أولاً'),
                                    )
                                  : _docs(),
                              isNew
                                  ? const Center(
                                      child: Text('احفظ المادة أولاً'),
                                    )
                                  : _profit(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
