// Wholesale and retail prices of every material, unit and currency in one
// table, beside what each costs now. The data is the same product_prices the
// product card and the invoice use; no past invoice changes.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/actions.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/product_service.dart';
import '../../core/fixed.dart';
import '../../core/accounting/accounting_service.dart' show AppException;
import '../../core/widgets/busy.dart';
import '../../core/widgets/commands.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/unsaved.dart';
import '../../core/widgets/windows.dart';

Future<bool?> showPriceManager(BuildContext c) => Windows.i.open<bool>(
  c,
  title: 'إدارة أسعار المواد',
  size: const Size(1200, 760),
  builder: (_) => const PriceManager(),
);

const _kinds = [('wholesale', 'سعر الجملة'), ('retail', 'سعر المفرق')];

class _Row {
  _Row(this.product, this.unit, this.cur);
  final int product, unit;
  final String cur;
  String code = '', name = '', unitName = '', category = '';

  /// What one of this unit cost in this currency; null when it is not known.
  int? cost;

  /// The conversion factor still waits for the manager's approval.
  bool unconfirmed = false;
  final price = [TextEditingController(), TextEditingController()];
  final saved = ['', ''];
  String get key => '$product|$unit|$cur';
  bool get changed => price[0].text != saved[0] || price[1].text != saved[1];
  int? value(int i) {
    final t = price[i].text.trim();
    return t.isEmpty ? null : Fx.tryParse(t, Fx.mScale);
  }

  int? profit(int i) {
    final p = value(i), c = cost;
    return p == null || c == null ? null : p - c;
  }

  bool get missingWholesale => value(0) == null;
  bool get missingRetail => value(1) == null;
  bool get belowCost => [0, 1].any((i) => (profit(i) ?? 0) < 0);
  void dispose() {
    price[0].dispose();
    price[1].dispose();
  }
}

/// The states a row can be in, several at once.
List<(String, Color)> priceStatus(
  bool missingWholesale,
  bool missingRetail,
  bool belowCost,
  bool noCost,
  bool unconfirmed,
  bool changed,
) => [
  if (missingWholesale && missingRetail)
    ('بلا سعر', C.danger)
  else if (missingWholesale)
    ('الجملة مفقود', _orange)
  else if (missingRetail)
    ('المفرق مفقود', _orange)
  else
    ('السعران محددان', C.success),
  if (belowCost) ('تحت التكلفة', C.danger),
  if (noCost) ('التكلفة غير متوفرة', C.muted),
  if (unconfirmed) ('معامل غير معتمد', C.muted),
  if (changed) ('غير محفوظ', C.accent),
];

const _orange = Color(0xFFC2410C);

const _filters = {
  '': 'كل الحالات',
  'unpriced': 'غير مسعرة',
  'noWholesale': 'سعر الجملة مفقود',
  'noRetail': 'سعر المفرق مفقود',
  'below': 'تباع تحت التكلفة',
  'noCost': 'التكلفة غير متوفرة',
  'changed': 'تعديلات غير محفوظة',
};

/// Title, width; the order is the order on screen.
const _columns = <(String, double)>[
  ('الرمز', 55),
  ('المادة', 150),
  ('التصنيف', 100),
  ('الوحدة', 80),
  ('العملة', 50),
  ('التكلفة الحالية', 100),
  ('سعر الجملة', 105),
  ('سعر المفرق', 105),
  ('ربح الجملة', 85),
  ('ربح المفرق', 85),
  ('هامش الجملة', 70),
  ('هامش المفرق', 70),
  ('الحالة', 170),
];
String _text(int v) =>
    Fx.fmt(v, Fx.mScale, trim: true).replaceAll(',', '');

/// Profit over [whole], as a percentage with one decimal; a dash when there
/// is nothing to divide by.
String percentOf(int profit, int whole) {
  if (whole <= 0) return '—';
  final tenths = Fx.mulDiv(profit, 1000, whole);
  return '${tenths < 0 ? '-' : ''}${tenths.abs() ~/ 10}.${tenths.abs() % 10}%';
}

class PriceManager extends ConsumerStatefulWidget {
  const PriceManager({super.key});
  @override
  ConsumerState<PriceManager> createState() => _State();
}

class _State extends ConsumerState<PriceManager> with Unsaved<PriceManager> {
  List<_Row> rows = [];
  final search = TextEditingController();
  final searchFocus = FocusNode();
  final across = ScrollController();
  bool loading = true, busy = false, again = false;
  String? failure;
  String status = '', category = '', currency = '', unit = '';
  int? sortBy;
  bool descending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final r in rows) {
      r.dispose();
    }
    search.dispose();
    searchFocus.dispose();
    across.dispose();
    super.dispose();
  }

  /// Reads the materials again. A price being typed is kept; every other field
  /// follows what is stored now.
  Future<void> _load() async {
    final sv = ref.read(servicesProvider);
    try {
      final rates = {
        for (final c in const ['USD', 'SYP']) c: await sv.currency.latestRate(c),
      };
      final units = await sv.db.q(
        'SELECT p.id pid,p.code,p.name,g.name category,u.id uid,u.name unit,pu.factor,pu.factor_confirmed ok,b.qty,b.value_base value '
        'FROM products p JOIN product_units pu ON pu.product_id=p.id AND pu.can_sell=1 AND pu.active=1 '
        'JOIN units u ON u.id=pu.unit_id LEFT JOIN product_categories g ON g.id=p.category_id '
        'LEFT JOIN stock_balances b ON b.product_id=p.id '
        'WHERE p.active=1 ORDER BY p.name,pu.factor',
      );
      final prices = {
        for (final p in await sv.db.q('SELECT * FROM product_prices'))
          '${p['product_id']}|${p['unit_id']}|${p['currency_code']}|${p['kind']}':
              p['price'] as int,
      };
      if (!mounted) return;
      final old = {for (final r in rows) r.key: r};
      final list = <_Row>[];
      for (final u in units) {
        final ok = u['ok'] == 1;
        final qty = (u['qty'] as int?) ?? 0, value = (u['value'] as int?) ?? 0;
        // an unapproved factor gives no cost
        final base = ok && qty > 0 && value > 0
            ? Fx.mulDiv(value, Fx.toBaseQty(Fx.qScale, u['factor'] as int), qty)
            : null;
        for (final cur in rates.keys) {
          final rate = rates[cur];
          final key = '${u['pid']}|${u['uid']}|$cur';
          final row = old.remove(key) ??
              _Row(u['pid'] as int, u['uid'] as int, cur);
          row
            ..code = '${u['code']}'
            ..name = '${u['name']}'
            ..unitName = '${u['unit']}'
            ..category = '${u['category'] ?? ''}'
            ..unconfirmed = !ok
            ..cost = base == null || rate == null
                ? null
                : Fx.fromBase(base, rate);
          for (var i = 0; i < 2; i++) {
            final stored = prices['$key|${_kinds[i].$1}'];
            final text = stored == null ? '' : _text(stored);
            if (row.price[i].text == row.saved[i]) row.price[i].text = text;
            row.saved[i] = text;
          }
          list.add(row);
        }
      }
      final gone = old.values.toList();
      setState(() {
        rows = list;
        loading = false;
        failure = null;
      });
      // only once no field is bound to them any more
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final r in gone) {
          r.dispose();
        }
      });
      markClean();
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          failure = '$e';
        });
      }
    }
  }

  @override
  bool get saving => busy;

  // the clean state is always "nothing typed": dirtiness comes from the rows
  @override
  String snapshot() => [
    for (final r in rows)
      if (r.changed) r.key,
  ].join(',');

  @override
  bool get isDirty => rows.any((r) => r.changed);

  void _undo() {
    setState(() {
      for (final r in rows) {
        for (var i = 0; i < 2; i++) {
          r.price[i].text = r.saved[i];
        }
      }
    });
  }

  Future<void> _save() async {
    if (busy || !isDirty) return;
    setState(() => busy = true);
    final sv = ref.read(servicesProvider);
    PriceConflict? conflict;
    final ok = await guard(context, () async {
      final changes = <PriceChange>[];
      for (final r in rows) {
        for (var i = 0; i < 2; i++) {
          final t = r.price[i].text.trim();
          if (t == r.saved[i]) continue;
          final v = r.value(i);
          if (t.isNotEmpty && (v == null || v < 0)) {
            throw AppException('سعر غير صالح للمادة «${r.name}»: $t');
          }
          changes.add((
            product: r.product,
            unit: r.unit,
            cur: r.cur,
            kind: _kinds[i].$1,
            was: r.saved[i].isEmpty
                ? null
                : Fx.tryParse(r.saved[i], Fx.mScale),
            price: v,
          ));
        }
      }
      try {
        await sv.products.savePrices(changes);
      } on PriceConflict catch (e) {
        conflict = e;
        rethrow;
      }
    }, ok: 'حُفظت الأسعار');
    if (!mounted) return;
    if (ok) {
      for (final r in rows) {
        for (var i = 0; i < 2; i++) {
          r.saved[i] = r.price[i].text;
        }
      }
      ref.read(tickProvider.notifier).bump();
      await _load();
    } else if (conflict != null) {
      // the typed values stay; they are now compared with the current ones
      for (final r in rows) {
        for (var i = 0; i < 2; i++) {
          final key = '${r.key}|${_kinds[i].$1}';
          if (!conflict!.now.containsKey(key)) continue;
          final now = conflict!.now[key];
          r.saved[i] = now == null ? '' : _text(now);
        }
      }
    }
    if (mounted) setState(() => busy = false);
  }

  String _cell(_Row r, int column) => switch (column) {
    0 => r.code,
    1 => r.name,
    2 => r.category,
    3 => r.unitName,
    4 => r.cur,
    _ => '',
  };

  int? _number(_Row r, int column) => switch (column) {
    5 => r.cost,
    6 => r.value(0),
    7 => r.value(1),
    8 => r.profit(0),
    9 => r.profit(1),
    10 => _tenths(r.profit(0), r.value(0)),
    11 => _tenths(r.profit(1), r.value(1)),
    _ => null,
  };

  int? _tenths(int? profit, int? price) =>
      profit == null || price == null || price <= 0
      ? null
      : Fx.mulDiv(profit, 1000, price);

  List<_Row> get _shown {
    final q = search.text.trim();
    final list = [
      for (final r in rows)
        if ((q.isEmpty || r.name.contains(q) || r.code.contains(q)) &&
            (category.isEmpty || r.category == category) &&
            (currency.isEmpty || r.cur == currency) &&
            (unit.isEmpty || r.unitName == unit) &&
            switch (status) {
              'unpriced' => r.missingWholesale && r.missingRetail,
              'noWholesale' => r.missingWholesale,
              'noRetail' => r.missingRetail,
              'below' => r.belowCost,
              'noCost' => r.cost == null,
              'changed' => r.changed,
              _ => true,
            })
          r,
    ];
    final by = sortBy;
    if (by == null) return list;
    final numeric = by >= 5 && by <= 11;
    list.sort((a, b) {
      if (!numeric) {
        final c = _cell(a, by).compareTo(_cell(b, by));
        return descending ? -c : c;
      }
      final x = _number(a, by), y = _number(b, by);
      // unknown figures stay last whichever way it is sorted
      if (x == null || y == null) {
        return x == y ? 0 : (x == null ? 1 : -1);
      }
      return descending ? y.compareTo(x) : x.compareTo(y);
    });
    return list;
  }

  void _sort(int column) => setState(() {
    if (sortBy != column) {
      sortBy = column;
      descending = false;
    } else if (!descending) {
      descending = true;
    } else {
      sortBy = null;
    }
  });

  Widget _box(int column, Widget child) => SizedBox(
    width: _columns[column].$2,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: child,
    ),
  );

  Widget _say(int column, String text, {Color? color}) => _box(
    column,
    Text(
      bidi(text),
      style: TextStyle(fontSize: 14, color: color),
      overflow: TextOverflow.ellipsis,
    ),
  );

  Widget _head() => Container(
    color: C.primary,
    child: Row(
      children: [
        for (var i = 0; i < _columns.length; i++)
          _box(
            i,
            InkWell(
              onTap: i == 12 ? null : () => _sort(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  '${_columns[i].$1}${sortBy == i ? (descending ? ' ▼' : ' ▲') : ''}',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _row(_Row r) {
    String money(int? v) => v == null ? '—' : fmtMoney(v, r.cur);
    String margin(int i) {
      final p = r.profit(i);
      return p == null ? '—' : percentOf(p, r.value(i)!);
    }

    Color? tone(int i) => (r.profit(i) ?? 0) < 0 ? C.danger : null;
    return Container(
      color: r.changed ? C.secondary.withValues(alpha: .12) : null,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          _say(0, r.code),
          _say(1, r.name),
          _say(2, r.category),
          _say(3, r.unitName),
          _say(4, r.cur),
          _say(5, r.cost == null ? 'غير متوفرة' : fmtMoney(r.cost!, r.cur)),
          for (var i = 0; i < 2; i++)
            _box(
              6 + i,
              TF(
                r.price[i],
                '',
                num: true,
                readOnly: busy,
                onChanged: (_) => setState(() {}),
                onSubmit: () => FocusScope.of(context).nextFocus(),
              ),
            ),
          for (var i = 0; i < 2; i++)
            _say(8 + i, money(r.profit(i)), color: tone(i)),
          for (var i = 0; i < 2; i++) _say(10 + i, margin(i), color: tone(i)),
          _box(
            12,
            Wrap(
              spacing: 6,
              children: [
                for (final (text, color) in priceStatus(
                  r.missingWholesale,
                  r.missingRetail,
                  r.belowCost,
                  r.cost == null,
                  r.unconfirmed,
                  r.changed,
                ))
                  Text(text, style: TextStyle(color: color, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _pick(
    String label,
    String value,
    Iterable<String> options,
    void Function(String) set, [
    Map<String, String> names = const {},
  ]) => SizedBox(
    width: 180,
    child: DD(
      label: label,
      value: value,
      options: [
        if (!names.containsKey('')) Opt('', 'الكل'),
        for (final o in options.where((o) => o.isNotEmpty || names.isNotEmpty))
          Opt(o, names[o] ?? o),
      ],
      onChanged: (v) => setState(() => set('${v ?? ''}')),
    ),
  );

  Widget _body() {
    final shown = _shown;
    final dirty = rows.where((r) => r.changed).length;
    final width = _columns.fold<double>(0, (a, c) => a + c.$2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            SizedBox(
              width: 260,
              child: TextField(
                controller: search,
                focusNode: searchFocus,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: 'بحث بالاسم أو الرمز (Ctrl+F)',
                  prefixIcon: Icon(Icons.search, size: 20),
                ),
              ),
            ),
            _pick(
              'التصنيف',
              category,
              {for (final r in rows) r.category},
              (v) => category = v,
            ),
            _pick('الوحدة', unit, {
              for (final r in rows) r.unitName,
            }, (v) => unit = v),
            _pick('العملة', currency, {
              for (final r in rows) r.cur,
            }, (v) => currency = v),
            _pick('الحالة', status, _filters.keys, (v) => status = v, _filters),
          ],
        ),
        gap(),
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) => Scrollbar(
              controller: across,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: across,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: math.max(width, box.maxWidth),
                  height: box.maxHeight,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _head(),
                      Expanded(
                        child: shown.isEmpty
                            ? Center(
                                child: Text(
                                  rows.isEmpty
                                      ? 'لا توجد مواد لها وحدة بيع'
                                      : 'لا توجد مادة تطابق البحث والفلاتر',
                                ),
                              )
                            : ListView.builder(
                                itemCount: shown.length,
                                itemBuilder: (_, i) => KeyedSubtree(
                                  key: ValueKey(shown[i].key),
                                  child: _row(shown[i]),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        gap(),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${shown.length} من ${rows.length} سطراً'
              '${dirty == 0 ? '' : '، غير محفوظة: $dirty'}',
              style: const TextStyle(color: C.muted),
            ),
            TextButton(
              style: Act.close.quiet,
              onPressed: () {
                search.clear();
                setState(() => status = category = currency = unit = '');
              },
              child: const Text('مسح الفلاتر'),
            ),
            TextButton(
              style: Act.close.quiet,
              onPressed: busy || dirty == 0 ? null : _undo,
              child: const Text('تراجع عن التعديلات'),
            ),
            TextButton(
              style: Act.close.quiet,
              onPressed: busy ? null : closeWindow,
              child: const Text('إغلاق (Esc)'),
            ),
            BusyButton(
              busy: busy,
              onPressed: busy || dirty == 0 ? null : _save,
              icon: Icons.check,
              label: 'حفظ (Ctrl+S)',
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(tickProvider, (_, _) {
      if (!busy) _load();
    });
    return guarded(
      KeyScope(
        bindings: {
          once(LogicalKeyboardKey.keyS, control: true): _save,
          once(LogicalKeyboardKey.keyF, control: true):
              searchFocus.requestFocus,
          once(LogicalKeyboardKey.escape): closeWindow,
        },
        child: Dialog(
          child: SizedBox(
            width: 1500,
            height: 760,
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : failure != null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'تعذّر تحميل الأسعار: $failure',
                          style: const TextStyle(color: C.danger),
                        ),
                        gap(),
                        FilledButton(
                          onPressed: () {
                            setState(() => loading = true);
                            _load();
                          },
                          child: const Text('إعادة المحاولة'),
                        ),
                      ],
                    ),
                  )
                : Padding(padding: const EdgeInsets.all(16), child: _body()),
          ),
        ),
      ),
    );
  }
}
