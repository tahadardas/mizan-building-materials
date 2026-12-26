import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/view_memory.dart';
import '../../app/theme.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import 'doc_opener.dart';
import 'official_form.dart';
import 'report_defs.dart';
import 'weekly.dart';
import 'tax_dialog.dart';

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});
  @override
  ConsumerState<ReportsScreen> createState() => _S();
}

class _S extends ConsumerState<ReportsScreen> {
  late final kept = Kept(ref, 'reports');
  RDef? cur;
  late final from = kept.text('from', monthStart()),
      to = kept.text('to', today()),
      q = kept.text('q');
  late String currency = kept.get('cur', '');

  /// A statement covers the fiscal year unless told otherwise, whatever period
  /// the day-to-day reports are on.
  late final fiscalFrom = kept.text(
        'fiscalFrom',
        '${today().substring(0, 4)}-01-01',
      ),
      fiscalTo = kept.text('fiscalTo', today());
  TextEditingController _from(RDef d) =>
      d.filters.contains('fiscal') ? fiscalFrom : from;
  TextEditingController _to(RDef d) =>
      d.filters.contains('fiscal') ? fiscalTo : to;

  /// The fiscal year of a year-end report: the closed one until July.
  late int year = kept.get(
    'year',
    DateTime.now().month < 7 ? DateTime.now().year - 1 : DateTime.now().year,
  );
  late int productId = kept.get('product', 0);

  /// The shown result with the filters that produced it: print, PDF, Excel
  /// and copy use this, never the fields as they are edited now.
  TableDoc? _shown;

  /// Center, period and currency of the shown result, above the table.
  String _heading = '';
  int _ask = 0;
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
    final last = kept.get<String?>('report', null);
    final s = ref.read(sessionProvider)!;
    cur = defs.where((d) => d.id == last && s.can(d.needs)).firstOrNull;
    if (cur != null)
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    if (cur == null) return;
    final sv = ref.read(servicesProvider);
    final s = ref.read(sessionProvider)!;
    if (!s.can(cur!.needs)) {
      toast(context, 'ليس لديك صلاحية هذا التقرير', error: true);
      return;
    }
    final def = cur!;
    final yearly = def.filters.contains('year');
    final params = RParams(
      from: yearly ? '$year-01-01' : _from(def).text,
      to: yearly ? '$year-12-31' : _to(def).text,
      cur: currency,
      q: q.text,
      productId: productId,
    );
    kept
      ..set('report', def.id)
      ..set('cur', currency)
      ..set('year', year)
      ..set('product', productId);
    final product = def.filters.contains('product') && productId != 0
        ? ' - المادة: ${products.where((o) => o.id == productId).firstOrNull?.label ?? ''}'
        : '';
    final mine = ++_ask;
    _shown = null; // nothing to export until the new result is here
    setState(() => busy = true);
    await guard(context, () async {
      final r = await def.build(sv, params);
      // a slower, older answer never replaces a newer one
      if (mine != _ask) return;
      data = r;
      final range = def.filters.contains('range')
          ? 'الفترة: من ${params.from} إلى ${params.to}'
          : def.filters.contains('asof')
          ? 'كما في ${params.to}'
          : yearly
          ? 'السنة المالية $year'
          : 'حتى تاريخه';
      _heading = [
        ref.read(centerNameProvider) ?? '',
        '$range${params.cur.isEmpty ? '' : ' - العملة: ${params.cur}'}$product',
      ].where((x) => x.isNotEmpty).join(' • ');
      final all = [...r.lead, ...r.rows, ...r.subtotals];
      _shown = TableDoc(
        title: def.title,
        subtitle: _heading,
        info: [
          'العملة المحاسبية: $base',
          if (r.note.isNotEmpty && !r.noteInRows) r.note,
        ],
        headers: r.headers,
        rows: all,
        footer: r.footer,
        strong: {
          for (var i = 0; i < r.lead.length; i++) i,
          for (final i in r.strong) r.lead.length + i,
          for (var i = all.length - r.subtotals.length; i < all.length; i++) i,
        },
        totals: r.rows.isEmpty ? null : r.totals,
        numeric: r.numeric,
        landscape: r.headers.length > 6,
        module: 'reports',
        needs: {def.needs},
      );
    });
    if (mounted && mine == _ask) setState(() => busy = false);
  }

  TableDoc? _doc() => _shown;

  Future<void> _ministryForm() async {
    final doc = _shown;
    if (doc == null || busy) return;
    setState(() => busy = true);
    try {
      final blank = await rootBundle.load(officialFormAsset);
      final bytes = await fillOfficialForm(
        ref.read(servicesProvider),
        year,
        blank.buffer.asUint8List(),
      );
      final path = await ExportService.saveFilled(
        doc,
        bytes,
        'البيان الضريبي $year - نموذج 2أ',
      );
      if (mounted && path != null) toast(context, 'حُفظ النموذج: $path');
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// [at] is the row's place in the report, for opening its document.
  Map<String, Object?> _row(
    List<String> cells, {
    int? at,
    bool strong = false,
  }) => {
    '_i': at,
    if (strong) '_strong': true,
    for (var i = 0; i < cells.length; i++) '$i': cells[i],
  };

  void _stale() {
    _shown = null;
    deb(_run);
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
          width: 210,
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
                        // the partners' sheet opens on the working week
                        if (r.id == 'weekly') {
                          final week = workWeek(DateTime.now());
                          from.text = week.from;
                          to.text = week.to;
                        }
                        data = null;
                        _shown = null;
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
                    if (_heading.isNotEmpty && d != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          bidi(_heading),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (cur!.filters.contains('range')) ...[
                          SizedBox(
                            width: 180,
                            child: DateF(_from(cur!), 'من', onChanged: _stale),
                          ),
                          gap(),
                          SizedBox(
                            width: 180,
                            child: DateF(_to(cur!), 'إلى', onChanged: _stale),
                          ),
                          gap(),
                        ],
                        if (cur!.filters.contains('asof')) ...[
                          SizedBox(
                            width: 180,
                            child: DateF(to, 'كما في', onChanged: _stale),
                          ),
                          gap(),
                        ],
                        if (cur!.filters.contains('year')) ...[
                          SizedBox(
                            width: 160,
                            child: DD(
                              label: 'السنة المالية',
                              options: [
                                for (var i = 0; i < 6; i++)
                                  Opt(
                                    DateTime.now().year - i,
                                    '${DateTime.now().year - i}',
                                  ),
                              ],
                              value: year,
                              onChanged: (v) {
                                year = v as int;
                                _run();
                              },
                            ),
                          ),
                          // saving these figures belongs to the main window
                          if (!(ref.read(sessionProvider)?.readOnly ??
                              false)) ...[
                            gap(),
                            FilledButton.icon(
                              icon: const Icon(Icons.edit_note, size: 20),
                              label: const Text('بيانات البيان'),
                              onPressed: () async {
                                if (await showTaxDialog(context, ref, year)) {
                                  _run();
                                }
                              },
                            ),
                          ],
                          gap(),
                          OutlinedButton.icon(
                            icon: const Icon(
                              Icons.assignment_outlined,
                              size: 20,
                            ),
                            label: const Text('نموذج المالية 2/أ (Excel)'),
                            onPressed: busy ? null : _ministryForm,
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
                              onChanged: (_) => _stale(),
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
                    if (d != null && d.note.isNotEmpty && !d.noteInRows)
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
                              ruled: true,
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
                                    // the description gets the room that
                                    // one-word columns do not need
                                    flex: switch (d.headers[i]) {
                                      'البيان' => 5,
                                      'العملة' || 'الوحدة' || 'النوع' => 2,
                                      '#' => 1,
                                      _ => d.numeric.contains(i) ? 2 : 3,
                                    },
                                    type: d.numeric.contains(i)
                                        ? CT.int_
                                        : CT.text,
                                    fmt: (r) => '${r['$i'] ?? ''}',
                                  ),
                              ],
                              rows: [
                                for (final x in d.lead) _row(x, strong: true),
                                for (var ri = 0; ri < d.rows.length; ri++)
                                  _row(
                                    d.rows[ri],
                                    at: ri,
                                    strong: d.strong.contains(ri),
                                  ),
                                for (final x in d.subtotals)
                                  _row(x, strong: true),
                              ],
                              footer: d.totals == null || d.rows.isEmpty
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
