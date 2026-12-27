import '../../app/actions.dart';
import '../reports/delete_doc.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/inventory_service.dart';
import '../../core/accounting/stock_outlook.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/paged.dart';
import 'package:flutter/material.dart';
import '../../core/widgets/screen_keys.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/view_memory.dart';
import '../../app/theme.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/master_screen.dart';
import '../../core/widgets/tabs_page.dart';
import 'price_manager.dart';
import 'product_card.dart';

class ProductsScreen extends ConsumerWidget {
  const ProductsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => TabsPage(
    section: Sec.products,
    tabs: [
      ('المواد', const _ProductsList()),
      ('المجموعات', MasterScreen(_cats)),
      ('الوحدات', MasterScreen(_units)),
      ('أرصدة المواد (F5)', const StockBalances()),
      ('الجرد', const _CountScreen()),
    ],
  );
}

const _cats = MasterConfig(
  title: 'مجموعة',
  table: 'product_categories',
  module: 'products',
  cols: [
    Col('المجموعة', 'name', flex: 3),
    Col('فعالة', 'active', type: CT.bool_),
  ],
  fields: [FieldSpec('name', 'اسم المجموعة', required: true)],
);
const _units = MasterConfig(
  title: 'وحدة قياس',
  table: 'units',
  module: 'products',
  cols: [
    Col('الوحدة', 'name', flex: 3),
    Col('الرمز', 'symbol'),
    Col('فعالة', 'active', type: CT.bool_),
  ],
  fields: [
    FieldSpec('name', 'اسم الوحدة', required: true),
    FieldSpec('symbol', 'الرمز'),
  ],
);

class _ProductsList extends ConsumerStatefulWidget {
  const _ProductsList();
  @override
  ConsumerState<_ProductsList> createState() => _PL();
}

class _PL extends ConsumerState<_ProductsList> {
  final searchFocus = FocusNode();

  @override
  void dispose() {
    searchFocus.dispose();
    super.dispose();
  }

  late final kept = Kept(ref, 'products');
  late final q = kept.text('q');
  final deb = Debouncer();
  int stamp = 0;
  late bool inactive = kept.get('inactive', false);

  void reload() => setState(() => stamp++);

  Future<void> _open([int? id]) async {
    if (await showProductCard(context, id) == true) reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    final sv = ref.watch(servicesProvider);
    return ScreenKeys(
      search: searchFocus,
      onNew: s.can('products:add') ? () => _open() : null,
      child: Column(
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 280,
                child: TextField(
                  focusNode: searchFocus,
                  controller: q,
                  onChanged: (_) => deb(reload),
                  decoration: const InputDecoration(
                    hintText: 'بحث بالاسم/الرمز/الباركود',
                    prefixIcon: Icon(Icons.search, size: 20),
                  ),
                ),
              ),
              FilterChip(
                label: const Text('إظهار الموقوف'),
                selected: inactive,
                onSelected: (v) {
                  inactive = v;
                  kept.set('inactive', v);
                  reload();
                },
              ),
              if (s.can('products:edit'))
                OutlinedButton.icon(
                  style: Act.edit.quiet,
                  onPressed: () async {
                    await showPriceManager(context);
                    reload();
                  },
                  icon: const Icon(Icons.sell_outlined),
                  label: const Text('إدارة أسعار المواد'),
                ),
              if (s.can('products:add'))
                FilledButton.icon(style: Act.add.filled, 
                  onPressed: () => _open(),
                  icon: const Icon(Icons.add),
                  label: const Text('مادة جديدة (Ctrl+N)'),
                ),
            ],
          ),
          gap(),
          Expanded(
            child: PagedBox(
              query: ref.read(servicesProvider).db.q,
              sql:
                  "SELECT p.id,p.code,p.name,p.active,p.barcode,c.name cat,u.name unit,COALESCE(b.qty,0) qty FROM products p LEFT JOIN product_categories c ON c.id=p.category_id JOIN units u ON u.id=p.base_unit_id LEFT JOIN stock_balances b ON b.product_id=p.id WHERE (has(p.name,?) OR has(p.code,?) OR has(p.barcode,?))${inactive ? '' : ' AND p.active=1'} ORDER BY p.code",
              args: [
                '%${q.text.trim()}%',
                '%${q.text.trim()}%',
                '%${q.text.trim()}%',
              ],
              stamp: stamp,
              builder: (_, rows) => DataGrid(
                copyModule: 'products',
                cols: const [
                  Col('الرمز', 'code'),
                  Col('المادة', 'name', flex: 3),
                  Col('المجموعة', 'cat', flex: 2),
                  Col('وحدة المخزون', 'unit'),
                  Col('الرصيد', 'qty', type: CT.qty),
                  Col('فعّالة', 'active', type: CT.bool_),
                ],
                rows: rows,
                onOpen: (r) => _open(r['id'] as int),
                menu: [
                  MenuAct(
                    'فتح البطاقة',
                    (r) => _open(r['id'] as int),
                    icon: Icons.open_in_new,
                  ),
                  if (s.can('products:edit'))
                    MenuAct('إيقاف / تفعيل', (r) async {
                      await guard(
                        context,
                        () => sv.master.setActive(
                          'products',
                          'products',
                          r['id']!,
                          r['active'] != 1,
                        ),
                        ok: 'تم',
                      );
                      reload();
                    }),
                  if (s.can('products:edit'))
                    MenuAct('حذف', (r) async {
                      if (!await confirm(
                        context,
                        'حذف المادة «${r['name']}» نهائياً؟',
                        yes: 'حذف',
                      )) {
                        return;
                      }
                      if (!context.mounted) return;
                      if (await guard(
                        context,
                        () =>
                            sv.master.delete('products', 'products', r['id']!),
                        ok: 'تم الحذف',
                      )) {
                        reload();
                      }
                    }, icon: Icons.delete_outline),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class StockBalances extends ConsumerStatefulWidget {
  const StockBalances({super.key});
  @override
  ConsumerState<StockBalances> createState() => _SB();
}

class _SB extends ConsumerState<StockBalances> {
  late Future<List<DRow>> f;
  bool lowOnly = false;

  @override
  void initState() {
    super.initState();
    f = _load();
  }

  Future<List<DRow>> _load() async {
    final db = ref.read(servicesProvider).db;
    final rows = await db.q(
      "SELECT p.id,p.name,p.code,p.min_stock,u.name unit,COALESCE(b.qty,0) qty,COALESCE(b.value_base,0) value FROM products p JOIN units u ON u.id=p.base_unit_id LEFT JOIN stock_balances b ON b.product_id=p.id WHERE p.active=1 ${lowOnly ? 'AND COALESCE(b.qty,0)<=p.min_stock' : ''} ORDER BY p.code",
    );
    return withSaleOutlook(db, withAverage(rows));
  }

  void reload() => setState(() {
    f = _load();
  });

  Future<void> _opening() async {
    final sv = ref.read(servicesProvider);
    final prods = (await sv.db.q(
      'SELECT id,name FROM products WHERE active=1 ORDER BY name',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    if (!mounted) return;
    int? pid;
    final qty = TextEditingController(),
        cost = TextEditingController(),
        date = TextEditingController(text: today());
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('رصيد افتتاحي لمادة'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Picker(
                label: 'المادة',
                options: prods,
                onChanged: (o) => pid = o?.id as int?,
                autofocus: true,
              ),
              gap(),
              TF(qty, 'الكمية (بوحدة المخزون الأساسية)', num: true),
              gap(),
              TF(cost, 'إجمالي التكلفة بالعملة المحاسبية', num: true),
              gap(),
              DateF(date, 'التاريخ'),
            ],
          ),
        ),
        actions: [
          TextButton(style: Act.close.quiet, 
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ترحيل'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final done = await guard(context, () async {
      if (pid == null) throw ArgumentError('اختر المادة');
      final qv = qtyOf(qty);
      if (qv <= 0) throw ArgumentError('أدخل كمية صحيحة');
      await sv.inventory.postOpening(pid!, qv, moneyOf(cost), date.text);
    }, ok: 'تم تسجيل الرصيد الافتتاحي');
    if (done) {
      ref.read(tickProvider.notifier).bump();
      reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    return Column(
      children: [
        Row(
          children: [
            FilterChip(
              label: const Text('النواقص فقط'),
              selected: lowOnly,
              onSelected: (v) {
                lowOnly = v;
                reload();
              },
            ),
            const Spacer(),
            if (s.can('inventory:add'))
              OutlinedButton.icon(style: Act.add.quiet, 
                onPressed: _opening,
                icon: const Icon(Icons.playlist_add),
                label: const Text('رصيد افتتاحي'),
              ),
          ],
        ),
        gap(),
        Expanded(
          child: AsyncBox<List<DRow>>(
            future: f,
            builder: (_, rows) {
              int sum(String k) =>
                  rows.fold<int>(0, (a, r) => a + ((r[k] as int?) ?? 0));
              final total = sum('value');
              return DataGrid(
                copyModule: 'inventory',
                cols: [
                  const Col('الرمز', 'code'),
                  const Col('المادة', 'name', flex: 3),
                  const Col('وحدة المخزون', 'unit'),
                  const Col('الرصيد', 'qty', type: CT.qty),
                  const Col('الحد الأدنى', 'min_stock', type: CT.qty),
                  Col('الحالة', 'stock_state', fmt: _stockState),
                  if (s.canSeeCost)
                    const Col('الكلفة مع النقل', 'avg', type: CT.money),
                  if (s.canSeeCost)
                    const Col('قيمة المخزون', 'value', type: CT.money),
                  const Col('البيع الوسطي', 'sale_avg', type: CT.money),
                  const Col('قيمته بالبيع', 'sale_value', type: CT.money),
                  if (s.canSeeCost)
                    const Col('ربح الموجود', 'profit', type: CT.money),
                ],
                rows: rows,
                footer: s.canSeeCost
                    ? {
                        'name': 'الإجمالي',
                        'value': total,
                        'sale_value': sum('sale_value'),
                        'profit': sum('profit'),
                      }
                    : null,
                menu: [
                  if (s.can('inventory:add'))
                    MenuAct('حذف الرصيد الافتتاحي', (r) async {
                      final reason = await askReason(
                        context,
                        title: 'حذف الرصيد الافتتاحي',
                        message:
                            'حذف الرصيد الافتتاحي للمادة «${r['name']}»؟ تستطيع إدخاله من جديد بعدها.',
                      );
                      if (reason == null || !context.mounted) return;
                      if (await guard(
                        context,
                        () => ref
                            .read(servicesProvider)
                            .inventory
                            .deleteOpening(r['id'] as int, reason: reason),
                        ok: 'تم الحذف',
                      )) {
                        ref.read(tickProvider.notifier).bump();
                        reload();
                      }
                    }, icon: Icons.delete_outline),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CountScreen extends ConsumerStatefulWidget {
  const _CountScreen();
  @override
  ConsumerState<_CountScreen> createState() => _CS();
}

class _CS extends ConsumerState<_CountScreen> {
  late Future<List<DRow>> f;
  final date = TextEditingController(text: today());
  final actual = <int, TextEditingController>{};
  final reasons = <int, String>{};
  bool busy = false;
  static const reasonList = [
    'خطأ عد',
    'تلف أو هدر',
    'فاقد طبيعي',
    'تسوية أخرى',
  ];

  @override
  void initState() {
    super.initState();
    f = _load();
  }

  Future<List<DRow>> _load() async {
    actual.clear();
    return withAverage(
      await ref
          .read(servicesProvider)
          .db
          .q(
            "SELECT p.id,p.name,u.name unit,COALESCE(b.qty,0) qty,COALESCE(b.value_base,0) value FROM products p JOIN units u ON u.id=p.base_unit_id LEFT JOIN stock_balances b ON b.product_id=p.id WHERE p.active=1 ORDER BY p.code",
          ),
    );
  }

  Future<void> _post(List<DRow> rows) async {
    if (busy) return;
    final items = <int, ({int actual, String reason})>{};
    for (final r in rows) {
      final c = actual[r['id']];
      if (c == null || c.text.trim().isEmpty) continue;
      final a = Fx.tryParse(c.text, Fx.qScale);
      if (a == null || a < 0) {
        toast(context, 'كمية غير صحيحة للمادة ${r['name']}', error: true);
        return;
      }
      if (a != r['qty'])
        items[r['id'] as int] = (
          actual: a,
          reason: reasons[r['id']] ?? reasonList[0],
        );
    }
    if (items.isEmpty) {
      toast(context, 'لا توجد فروقات لترحيلها', error: true);
      return;
    }
    if (!await confirm(
      context,
      'ترحيل جرد بـ ${items.length} فروقات؟ سيتم تعديل الأرصدة وإنشاء قيود التسوية.',
    ))
      return;
    setState(() => busy = true);
    final ok = await guard(context, () async {
      // a surplus of a material that never had a cost is asked for, not zero
      final costs = <int, int>{};
      while (true) {
        try {
          await ref
              .read(servicesProvider)
              .inventory
              .postCount(date.text, items, costs: costs);
          return;
        } on NeedEstimatedCost catch (e) {
          final v = await _askCost(e.productName);
          if (v == null) throw AppException('لم تُحدَّد كلفة الزيادة');
          costs[e.productId] = v;
        }
      }
    }, ok: 'تم ترحيل الجرد');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      ref.read(tickProvider.notifier).bump();
      setState(() => f = _load());
    }
  }

  Future<int?> _askCost(String product) {
    final c = TextEditingController();
    return showDialog<int>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text('كلفة الزيادة: $product'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'لا توجد كلفة سابقة لهذه المادة. أدخل كلفة الوحدة الأساسية بالعملة المحاسبية.',
            ),
            gap(),
            TF(c, 'كلفة الوحدة', num: true, autofocus: true),
          ],
        ),
        actions: [
          TextButton(style: Act.close.quiet, 
            onPressed: () => Navigator.pop(dc),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final v = moneyOf(c);
              if (v > 0) Navigator.pop(dc, v);
            },
            child: const Text('اعتماد'),
          ),
        ],
      ),
    );
  }

  /// Posted counts, each removable.
  Future<void> _history() async {
    Future<List<DRow>> load() => ref
        .read(servicesProvider)
        .db
        .q(
          "SELECT c.id,c.date,c.fiscal_year||'-'||c.number no,COUNT(i.id) n FROM stock_counts c LEFT JOIN stock_count_items i ON i.count_id=c.id WHERE c.number>0 GROUP BY c.id ORDER BY c.date,c.id",
        );
    var rows = await load();
    final deletable = await ref.read(deletePostedProvider.future);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, setD) => AlertDialog(
          title: const Text('الجردات السابقة'),
          content: SizedBox(
            width: 460,
            height: 360,
            child: rows.isEmpty
                ? const Center(child: Text('لا جرد بعد'))
                : ListView(
                    children: [
                      for (final r in rows)
                        ListTile(
                          title: Text('جرد ${r['no']}'),
                          subtitle: Text('${r['date']} • ${r['n']} مادة'),
                          trailing: !deletable ? null : IconButton(color: Act.delete.ink, 
                            tooltip: 'حذف',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              if (await deleteDocument(
                                dc,
                                ref,
                                'stock_count',
                                r['id'] as int,
                                '${r['no']}',
                              )) {
                                final next = await load();
                                if (dc.mounted) setD(() => rows = next);
                              }
                            },
                          ),
                        ),
                    ],
                  ),
          ),
          actions: [
            TextButton(style: Act.close.quiet, 
              onPressed: () => Navigator.pop(dc),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      ),
    );
    if (mounted) {
      setState(() {
        f = _load();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    return AsyncBox<List<DRow>>(
      future: f,
      builder: (_, rows) => Column(
        children: [
          Row(
            children: [
              SizedBox(width: 180, child: DateF(date, 'تاريخ الجرد')),
              gap(),
              const Expanded(
                child: Text(
                  'أدخل الرصيد الفعلي للمواد المعدودة فقط؛ الخانات الفارغة تُتجاهل.',
                  style: TextStyle(color: C.muted),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (s.can('inventory:add')) ...[
                OutlinedButton(
                  onPressed: _history,
                  child: const Text('الجردات السابقة'),
                ),
                gap(),
              ],
              if (s.can('inventory:add'))
                BusyButton(
                  busy: busy,
                  onPressed: busy ? null : () => _post(rows),
                  icon: Icons.fact_check,
                  label: 'ترحيل الجرد',
                ),
            ],
          ),
          gap(),
          Container(
            color: C.primary,
            height: 36,
            child: const Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      'المادة',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    'الرصيد الدفتري',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    'الرصيد الفعلي',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    'الفرق',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    'قيمة الفرق',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    'سبب التسوية',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final r = rows[i];
                final id = r['id'] as int;
                final c = actual.putIfAbsent(id, () => TextEditingController());
                return StatefulBuilder(
                  builder: (ctx, set) {
                    final a = Fx.tryParse(c.text, Fx.qScale);
                    final diff = (c.text.trim().isEmpty || a == null)
                        ? null
                        : a - (r['qty'] as int);
                    return Container(
                      color: i.isOdd ? C.stripe : C.surface,
                      height: 46,
                      child: Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: Text('${r['name']} (${r['unit']})'),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              Fx.qty(r['qty'] as int),
                              textDirection: TextDirection.ltr,
                              textAlign: TextAlign.end,
                            ),
                          ),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: TextField(
                                controller: c,
                                onChanged: (_) => set(() {}),
                                textDirection: TextDirection.ltr,
                                decoration: const InputDecoration(
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 6,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              diff == null ? '' : Fx.qty(diff),
                              textDirection: TextDirection.ltr,
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                color: (diff ?? 0) < 0 ? C.danger : C.success,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              diff == null || !s.canSeeCost
                                  ? ''
                                  : Fx.money(
                                      Fx.mulDiv(
                                        r['avg'] as int,
                                        diff,
                                        Fx.qScale,
                                      ),
                                    ),
                              textDirection: TextDirection.ltr,
                              textAlign: TextAlign.end,
                            ),
                          ),
                          Expanded(
                            flex: 2,
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: DD(
                                label: '',
                                options: [
                                  for (final x in reasonList) Opt(x, x),
                                ],
                                value: reasons[id] ?? reasonList[0],
                                onChanged: (v) => reasons[id] = v as String,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

String _stockState(DRow r) => r['qty'] == null
    ? ''
    : ((r['qty'] as int) <= (r['min_stock'] as int) ? 'نقص' : 'جيد');
