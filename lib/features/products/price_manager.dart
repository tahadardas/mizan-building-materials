// Wholesale and retail prices of every material, unit and currency in one
// table, beside what each costs now. The data is the same product_prices the
// product card and the invoice use; no past invoice changes.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/actions.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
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
  _Row(this.product, this.unit, this.cur, this.code, this.name, this.unitName);
  final int product, unit;
  final String cur, code, name, unitName;

  /// What one of this unit cost in this currency; null when it is not known.
  int? cost;
  final price = [TextEditingController(), TextEditingController()];
  final saved = ['', ''];
  bool get changed => price[0].text != saved[0] || price[1].text != saved[1];
}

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
  bool loading = true, busy = false;

  @override
  void initState() {
    super.initState();
    _load().catchError((Object e) {
      if (mounted) toast(context, '$e', error: true);
    });
  }

  @override
  void dispose() {
    for (final r in rows) {
      for (final c in r.price) {
        c.dispose();
      }
    }
    search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final sv = ref.read(servicesProvider);
    final rates = {
      for (final c in const ['USD', 'SYP']) c: await sv.currency.latestRate(c),
    };
    final list = <_Row>[];
    final byKey = <String, _Row>{};
    for (final u in await sv.db.q(
      'SELECT p.id pid,p.code,p.name,u.id uid,u.name unit,pu.factor,b.qty,b.value_base value '
      'FROM products p JOIN product_units pu ON pu.product_id=p.id AND pu.can_sell=1 AND pu.active=1 '
      'JOIN units u ON u.id=pu.unit_id LEFT JOIN stock_balances b ON b.product_id=p.id '
      'WHERE p.active=1 ORDER BY p.name,pu.factor',
    )) {
      final qty = (u['qty'] as int?) ?? 0, value = (u['value'] as int?) ?? 0;
      final base = qty > 0 && value > 0
          ? Fx.mulDiv(value, Fx.toBaseQty(Fx.qScale, u['factor'] as int), qty)
          : null;
      for (final cur in rates.keys) {
        final rate = rates[cur];
        final row = _Row(
          u['pid'] as int,
          u['uid'] as int,
          cur,
          '${u['code']}',
          '${u['name']}',
          '${u['unit']}',
        )..cost = base == null || rate == null ? null : Fx.fromBase(base, rate);
        list.add(row);
        byKey['${row.product}:${row.unit}:$cur'] = row;
      }
    }
    for (final p in await sv.db.q('SELECT * FROM product_prices')) {
      final row =
          byKey['${p['product_id']}:${p['unit_id']}:${p['currency_code']}'];
      if (row == null) continue;
      final i = p['kind'] == 'wholesale' ? 0 : 1;
      row.price[i].text = row.saved[i] = _text(p['price'] as int);
    }
    if (!mounted) return;
    setState(() {
      rows = list;
      loading = false;
    });
    markClean();
  }

  @override
  bool get saving => busy;

  @override
  String snapshot() => [
    for (final r in rows)
      if (r.changed) '${r.product}:${r.unit}:${r.cur}',
  ].join('|');

  Future<void> _save() async {
    if (busy) return;
    setState(() => busy = true);
    final sv = ref.read(servicesProvider);
    final ok = await guard(context, () async {
      final changes = <({int product, int unit, String cur, String kind, int? price})>[];
      for (final r in rows) {
        for (var i = 0; i < 2; i++) {
          final t = r.price[i].text.trim();
          if (t == r.saved[i]) continue;
          final v = t.isEmpty ? null : Fx.tryParse(t, Fx.mScale);
          if (t.isNotEmpty && (v == null || v < 0)) {
            throw AppException('سعر غير صالح للمادة «${r.name}»');
          }
          changes.add((
            product: r.product,
            unit: r.unit,
            cur: r.cur,
            kind: _kinds[i].$1,
            price: v,
          ));
        }
      }
      await sv.products.savePrices(changes);
    }, ok: 'حُفظت الأسعار');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      ref.read(tickProvider.notifier).bump();
      await _load();
    }
  }

  Widget _head(String text, int flex) => Expanded(
    flex: flex,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(text, style: const TextStyle(color: Colors.white)),
    ),
  );

  Widget _text_(String text, int flex, {Color? color}) => Expanded(
    flex: flex,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        bidi(text),
        style: TextStyle(fontSize: 14, color: color),
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );

  Widget _row(_Row r) {
    // the margin shown is the retail one; the wholesale one stands under it
    int? value(int i) {
      final t = r.price[i].text.trim();
      return t.isEmpty ? null : Fx.tryParse(t, Fx.mScale);
    }

    String profit(int i) {
      final p = value(i), c = r.cost;
      return p == null || c == null ? '—' : fmtMoney(p - c, r.cur);
    }

    String margin(int i) {
      final p = value(i), c = r.cost;
      return p == null || c == null ? '—' : percentOf(p - c, p);
    }

    final missing = value(0) == null && value(1) == null;
    final loss = [0, 1].any(
      (i) => value(i) != null && r.cost != null && value(i)! < r.cost!,
    );
    return Container(
      color: r.changed ? C.secondary.withValues(alpha: .12) : null,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          _text_(r.code, 2),
          _text_(r.name, 4),
          _text_(r.unitName, 2),
          _text_(r.cur, 2),
          _text_(r.cost == null ? 'غير متوفرة' : fmtMoney(r.cost!, r.cur), 3),
          for (var i = 0; i < 2; i++)
            Expanded(
              flex: 3,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: TF(
                  r.price[i],
                  '',
                  num: true,
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ),
          _text_('${profit(0)}\n${profit(1)}', 3),
          _text_('${margin(0)}\n${margin(1)}', 2),
          _text_(
            r.changed
                ? 'غير محفوظ'
                : missing
                ? 'بلا سعر'
                : loss
                ? 'تحت التكلفة'
                : 'محدد',
            2,
            color: r.changed
                ? C.accent
                : missing
                ? C.muted
                : loss
                ? C.danger
                : C.success,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = search.text.trim();
    final shown = [
      for (final r in rows)
        if (q.isEmpty || r.name.contains(q) || r.code.contains(q)) r,
    ];
    final dirty = rows.where((r) => r.changed).length;
    return guarded(
      KeyScope(
        bindings: {
          once(LogicalKeyboardKey.keyS, control: true): _save,
          once(LogicalKeyboardKey.escape): closeWindow,
        },
        child: Dialog(
          child: SizedBox(
            width: 1150,
            height: 660,
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: search,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            hintText: 'بحث باسم المادة أو رمزها',
                            prefixIcon: Icon(Icons.search, size: 20),
                          ),
                        ),
                        gap(),
                        Container(
                          color: C.primary,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              _head('الرمز', 2),
                              _head('المادة', 4),
                              _head('الوحدة', 2),
                              _head('العملة', 2),
                              _head('التكلفة الحالية', 3),
                              _head(_kinds[0].$2, 3),
                              _head(_kinds[1].$2, 3),
                              _head('ربح الوحدة\nجملة / مفرق', 3),
                              _head('هامش الربح', 2),
                              _head('الحالة', 2),
                            ],
                          ),
                        ),
                        Expanded(
                          child: shown.isEmpty
                              ? Center(
                                  child: Text(
                                    rows.isEmpty
                                        ? 'لا توجد مواد لها وحدة بيع'
                                        : 'لا توجد مادة تطابق البحث',
                                  ),
                                )
                              : ListView.builder(
                                  itemCount: shown.length,
                                  itemBuilder: (_, i) => KeyedSubtree(
                                    key: ObjectKey(shown[i]),
                                    child: _row(shown[i]),
                                  ),
                                ),
                        ),
                        gap(),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                dirty == 0
                                    ? '${shown.length} سطراً'
                                    : 'تعديلات غير محفوظة في $dirty سطراً',
                                style: const TextStyle(color: C.muted),
                              ),
                            ),
                            TextButton(
                              style: Act.close.quiet,
                              onPressed: busy ? null : closeWindow,
                              child: const Text('إغلاق (Esc)'),
                            ),
                            gap(),
                            BusyButton(
                              busy: busy,
                              onPressed: busy || dirty == 0 ? null : _save,
                              icon: Icons.check,
                              label: 'حفظ (Ctrl+S)',
                            ),
                          ],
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
