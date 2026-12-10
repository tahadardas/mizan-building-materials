import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import 'doc_opener.dart';
import 'report_defs.dart';

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});
  @override
  ConsumerState<ReportsScreen> createState() => _S();
}

class _S extends ConsumerState<ReportsScreen> {
  RDef? cur;
  final from = TextEditingController(text: monthStart()),
      to = TextEditingController(text: today()),
      q = TextEditingController();
  String currency = '';
  int productId = 0;
  List<Opt> products = [const Opt(0, 'كل المواد')];
  RData? data;
  bool busy = false;
  String base = '';
  final deb = Debouncer();

  List<RDef> get defs => [...reportDefs, ...reportDefs2];

  @override
  void initState() {
    super.initState();
    ref.read(servicesProvider).accounting.baseCurrency().then((v) => base = v);
    ref
        .read(servicesProvider)
        .db
        .q('SELECT id,name FROM products WHERE active=1 ORDER BY name')
        .then((r) {
          if (mounted)
            setState(
              () => products = [
                const Opt(0, 'كل المواد'),
                for (final x in r) Opt(x['id']!, '${x['name']}'),
              ],
            );
        });
  }

  Future<void> _run() async {
    if (cur == null) return;
    final sv = ref.read(servicesProvider);
    final s = ref.read(sessionProvider)!;
    if (!s.can(cur!.needs)) {
      toast(context, 'ليس لديك صلاحية هذا التقرير', error: true);
      return;
    }
    setState(() => busy = true);
    await guard(context, () async {
      data = await cur!.build(
        sv,
        RParams(
          from: from.text,
          to: to.text,
          cur: currency,
          q: q.text,
          productId: productId,
        ),
      );
    });
    if (mounted) setState(() => busy = false);
  }

  TableDoc? _doc() {
    final d = data;
    if (d == null || cur == null) return null;
    return TableDoc(
      title: cur!.title,
      subtitle:
          'الفترة: ${from.text} → ${to.text}${currency.isEmpty ? '' : ' - العملة: $currency'}${cur!.filters.contains('product') && productId != 0 ? ' - المادة: ${products.firstWhere((o) => o.id == productId).label}' : ''}',
      info: ['العملة المحاسبية: $base', if (d.note.isNotEmpty) d.note],
      headers: d.headers,
      rows: d.rows,
      totals: d.totals,
      numeric: d.numeric,
      landscape: d.headers.length > 6,
      module: 'reports',
      needs: {cur!.needs},
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    final groups = <String, List<RDef>>{};
    for (final d in defs) {
      if (s.can(d.needs)) groups.putIfAbsent(d.group, () => []).add(d);
    }
    final d = data;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 250,
          child: Card(
            child: ListView(
              padding: const EdgeInsets.all(6),
              children: [
                for (final g in groups.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
                    child: Text(
                      g.key,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: C.primary,
                      ),
                    ),
                  ),
                  for (final r in g.value)
                    ListTile(
                      dense: true,
                      selected: cur?.id == r.id,
                      selectedTileColor: C.secondary.withValues(alpha: .12),
                      title: Text(
                        r.title,
                        style: const TextStyle(fontSize: 13),
                      ),
                      onTap: () {
                        cur = r;
                        data = null;
                        setState(() {});
                        _run();
                      },
                    ),
                ],
              ],
            ),
          ),
        ),
        gap(12),
        Expanded(
          child: cur == null
              ? const Center(
                  child: Text(
                    'اختر تقريراً من القائمة',
                    style: TextStyle(color: C.muted),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    pageTitle(cur!.title, actions: [ExportBar(doc: _doc)]),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (cur!.filters.contains('range')) ...[
                          SizedBox(
                            width: 180,
                            child: DateF(
                              from,
                              'من',
                              onChanged: () => deb(_run),
                            ),
                          ),
                          gap(),
                          SizedBox(
                            width: 180,
                            child: DateF(to, 'إلى', onChanged: () => deb(_run)),
                          ),
                          gap(),
                        ],
                        if (cur!.filters.contains('cur')) ...[
                          SizedBox(
                            width: 120,
                            child: DD(
                              label: 'العملة',
                              options: const [
                                Opt('', 'الكل'),
                                Opt('USD', 'USD'),
                                Opt('SYP', 'SYP'),
                              ],
                              value: currency,
                              onChanged: (v) {
                                currency = v as String;
                                _run();
                              },
                            ),
                          ),
                          gap(),
                        ],
                        if (cur!.filters.contains('product')) ...[
                          SizedBox(
                            width: 260,
                            child: Picker(
                              label: 'المادة (اتركه فارغاً للكل)',
                              options: products,
                              value: productId == 0 ? null : productId,
                              onChanged: (o) {
                                productId = (o?.id as int?) ?? 0;
                                _run();
                              },
                            ),
                          ),
                          gap(),
                        ],
                        if (cur!.filters.contains('q'))
                          SizedBox(
                            width: 240,
                            child: TextField(
                              controller: q,
                              onChanged: (_) => deb(_run),
                              decoration: const InputDecoration(
                                hintText: 'بحث / تصفية',
                                prefixIcon: Icon(Icons.search, size: 20),
                              ),
                            ),
                          ),
                        gap(),
                        if (busy)
                          const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                      ],
                    ),
                    if (d != null && d.note.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          d.note,
                          style: const TextStyle(color: C.muted, fontSize: 12),
                        ),
                      ),
                    gap(),
                    Expanded(
                      child: d == null
                          ? const SizedBox()
                          : DataGrid(
                              copyModule: 'reports',
                              copyNeeds: {cur!.needs},
                              onOpen: d.refs == null
                                  ? null
                                  : (r) async {
                                      final i = int.tryParse('${r['_i']}');
                                      final dref = i == null
                                          ? null
                                          : d.refs![i];
                                      if (dref == null) return;
                                      if (await openDocument(
                                        context,
                                        ref,
                                        dref,
                                      )) {
                                        _run();
                                      }
                                    },
                              cols: [
                                for (var i = 0; i < d.headers.length; i++)
                                  Col(
                                    d.headers[i],
                                    '$i',
                                    flex: d.numeric.contains(i) ? 1 : 2,
                                    type: d.numeric.contains(i)
                                        ? CT.int_
                                        : CT.text,
                                    fmt: (r) => '${r['$i'] ?? ''}',
                                  ),
                              ],
                              rows: [
                                for (var ri = 0; ri < d.rows.length; ri++)
                                  {
                                    '_i': ri,
                                    for (var i = 0; i < d.rows[ri].length; i++)
                                      '$i': d.rows[ri][i],
                                  },
                              ],
                              footer: d.totals == null
                                  ? null
                                  : {
                                      for (var i = 0; i < d.totals!.length; i++)
                                        '$i': d.totals![i],
                                    },
                              empty: 'لا توجد بيانات في هذه الفترة',
                            ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}
