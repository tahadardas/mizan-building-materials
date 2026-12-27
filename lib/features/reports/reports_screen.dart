import 'package:flutter/services.dart' show LogicalKeyboardKey;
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
import 'account_picker.dart';
import 'report_defs.dart';
import 'report_tools.dart';
import 'weekly.dart';
import 'tax_dialog.dart';

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});
  @override
  ConsumerState<ReportsScreen> createState() => _S();
}

/// What one report was last asked for. Each report keeps its own, so a
/// search or a week chosen in one never empties another.
class _Filters {
  _Filters(this.kept, this.def) {
    final now = today(), year = now.substring(0, 4);
    final week = def.id == 'weekly' ? workWeek(DateTime.now()) : null;
    defaultFrom = week?.from ?? '$year-01-01';
    defaultTo = week?.to ?? now;
    from = kept.text('from', defaultFrom);
    to = kept.text('to', defaultTo);
    q = kept.text('q');
  }
  final Kept kept;
  final RDef def;
  late final String defaultFrom, defaultTo;
  late final TextEditingController from, to, q;

  String get currency => kept.get('cur', '');
  set currency(String v) => kept.set('cur', v);
  int get productId => kept.get('product', 0);
  set productId(int v) => kept.set('product', v);
  String get account => kept.get('account', '');
  set account(String v) => kept.set('account', v);

  /// The fiscal year of a year-end report: the closed one until July.
  int get year => kept.get(
    'year',
    DateTime.now().month < 7 ? DateTime.now().year - 1 : DateTime.now().year,
  );
  set year(int v) => kept.set('year', v);

  /// The filters that are narrowing the result, in words.
  List<String> get active => [
    if (def.filters.contains('q') && q.text.trim().isNotEmpty)
      'البحث «${q.text.trim()}»',
    if (def.filters.contains('cur') && currency.isNotEmpty) 'العملة $currency',
    if (def.filters.contains('product') && productId != 0) 'مادة محددة',
    if (def.filters.contains('account') && account.isNotEmpty) 'حساب محدد',
  ];

  void clear() {
    q.clear();
    currency = '';
    productId = 0;
    account = '';
  }

  void dispose() {
    from.dispose();
    to.dispose();
    q.dispose();
  }
}

class _S extends ConsumerState<ReportsScreen> {
  late final kept = Kept(ref, 'reports');
  RDef? cur;
  final _filters = <String, _Filters>{};
  _Filters _of(RDef d) => _filters.putIfAbsent(
    d.id,
    () => _Filters(Kept(ref, 'reports.${d.id}'), d),
  );

  /// Why the last request gave nothing to show.
  String? failure;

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

  @override
  void dispose() {
    for (final f in _filters.values) {
      f.dispose();
    }
    super.dispose();
  }

  final _grid = GridController();
  ReportPrefs prefs = ReportPrefs();
  bool listHidden = false;

  /// The column a plain report is gathered by, and the report as computed.
  int? groupBy;
  RData? _computed;
  DateTime? _at;

  List<RDef> get defs => [...reportDefs, ...reportDefs2];

  @override
  void initState() {
    super.initState();
    ReportPrefs.load().then((p) {
      if (mounted) setState(() => prefs = p);
    });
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
    final def = cur!;
    if (!s.can(def.needs)) {
      setState(() => failure = 'ليس لديك صلاحية هذا التقرير');
      return;
    }
    final f = _of(def);
    final yearly = def.filters.contains('year');
    final productId = f.productId, year = f.year;
    final params = RParams(
      from: yearly ? '$year-01-01' : f.from.text,
      to: yearly ? '$year-12-31' : f.to.text,
      cur: def.filters.contains('cur') ? f.currency : '',
      q: def.filters.contains('q') ? f.q.text : '',
      productId: def.filters.contains('product') ? productId : 0,
      account: def.filters.contains('account') ? f.account : '',
      undone: undoneShown(ref),
    );
    kept.set('report', def.id);
    final product = def.filters.contains('product') && productId != 0
        ? ' - المادة: ${products.where((o) => o.id == productId).firstOrNull?.label ?? ''}'
        : '';
    final mine = ++_ask;
    _shown = null; // nothing to export until the new result is here
    setState(() {
      busy = true;
      failure = null;
    });
    try {
      final r = await def.build(sv, params);
      // a slower, older answer never replaces a newer one
      if (mine != _ask) return;
      _computed = r;
      _at = DateTime.now();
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
      _present(def);
    } catch (e) {
      if (mine != _ask) return;
      data = null;
      failure = '$e';
    }
    if (mounted && mine == _ask) setState(() => busy = false);
  }

  /// Puts the computed report, grouped or not, on the screen and into the
  /// copy that is printed.
  void _present(RDef def) {
    final computed = _computed!;
    final by = groupBy;
    final r = data =
        by != null && by < computed.headers.length && canGroup(computed)
        ? grouped(computed, by)
        : computed;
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
  }

  TableDoc? _doc() => _shown == null ? null : asShown(_shown!, _grid.view);

  Future<void> _ministryForm() async {
    final doc = _shown;
    if (doc == null || busy) return;
    setState(() => busy = true);
    try {
      final year = _of(cur!).year;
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

  Widget _state(
    IconData icon,
    String title,
    String detail, [
    String? action,
    VoidCallback? onAction,
  ]) => StateView(
    icon: icon,
    title: title,
    detail: detail,
    action: action,
    onAction: onAction,
  );

  /// Says which of the reasons left the report empty, with the way out.
  Widget _empty(RData d) {
    final f = _of(cur!), active = f.active;
    if (active.isNotEmpty) {
      return _state(
        Icons.filter_alt_off_outlined,
        'لا نتائج مع هذه الفلاتر',
        active.join('، '),
        'مسح الفلاتر',
        () {
          f.clear();
          _run();
        },
      );
    }
    // the report itself says what it still needs
    if (d.note.isNotEmpty) return _state(Icons.info_outline, d.note, '');
    final ranged = cur!.filters.contains('range');
    return _state(
      Icons.inbox_outlined,
      'لا توجد بيانات',
      ranged ? 'لا حركات من ${f.from.text} إلى ${f.to.text}' : '',
      ranged && f.from.text != '2000-01-01' ? 'اعرض كل الفترات' : null,
      () {
        f.from.text = '2000-01-01';
        f.to.text = today();
        _run();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    final d = data;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.f5): _run},
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!listHidden)
            SizedBox(
              width: 230,
              child: ReportList(
                defs: [
                  for (final d in defs)
                    if (s.can(d.needs)) d,
                ],
                selected: cur?.id,
                prefs: prefs,
                onOpen: (r) {
                  cur = r;
                  failure = null;
                  data = _computed = null;
                  _shown = null;
                  groupBy = null;
                  setState(() => prefs.opened(r.id));
                  _run();
                },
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
                      pageTitle(
                        cur!.title,
                        actions: [
                          IconButton(
                            tooltip: listHidden
                                ? 'أظهر قائمة التقارير'
                                : 'أخفِ القائمة لتوسيع التقرير',
                            icon: Icon(
                              listHidden
                                  ? Icons.fullscreen_exit
                                  : Icons.fullscreen,
                            ),
                            onPressed: () =>
                                setState(() => listHidden = !listHidden),
                          ),
                          IconButton(
                            tooltip: 'تحديث (F5)',
                            icon: const Icon(Icons.refresh),
                            onPressed: busy ? null : _run,
                          ),
                          ExportBar(doc: _doc),
                        ],
                      ),
                      if (_heading.isNotEmpty && d != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            bidi(
                              '$_heading • ${d.rows.length} سطراً'
                              '${_at == null ? '' : ' • حُدّث ${_at!.toIso8601String().substring(11, 16)}'}',
                            ),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      Wrap(
                        key: ValueKey(cur!.id),
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (cur!.filters.contains('range')) ...[
                            SizedBox(
                              width: 180,
                              child: DateF(
                                _of(cur!).from,
                                'من',
                                onChanged: _stale,
                              ),
                            ),
                            gap(),
                            SizedBox(
                              width: 180,
                              child: DateF(
                                _of(cur!).to,
                                'إلى',
                                onChanged: _stale,
                              ),
                            ),
                            gap(),
                          ],
                          if (cur!.filters.contains('asof')) ...[
                            SizedBox(
                              width: 180,
                              child: DateF(
                                _of(cur!).to,
                                'كما في',
                                onChanged: _stale,
                              ),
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
                                value: _of(cur!).year,
                                onChanged: (v) {
                                  _of(cur!).year = v as int;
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
                                  if (await showTaxDialog(
                                    context,
                                    ref,
                                    _of(cur!).year,
                                  )) {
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
                                value: _of(cur!).currency,
                                onChanged: (v) {
                                  _of(cur!).currency = v as String;
                                  _run();
                                },
                              ),
                            ),
                            gap(),
                          ],
                          if (cur!.filters.contains('undone')) ...[
                            UndoneChip(onChanged: _run),
                            gap(),
                          ],
                          if (cur!.filters.contains('account')) ...[
                            AccountPicker(
                              _of(cur!).account,
                              onChanged: (v) {
                                _of(cur!).account = v;
                                _run();
                              },
                            ),
                            gap(),
                          ],
                          if (cur!.filters.contains('product')) ...[
                            SizedBox(
                              width: 260,
                              child: Picker(
                                label: 'المادة (اتركه فارغاً للكل)',
                                options: products,
                                value: _of(cur!).productId == 0
                                    ? null
                                    : _of(cur!).productId,
                                onChanged: (o) {
                                  _of(cur!).productId = (o?.id as int?) ?? 0;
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
                                controller: _of(cur!).q,
                                onChanged: (_) => _stale(),
                                decoration: const InputDecoration(
                                  hintText: 'بحث / تصفية',
                                  prefixIcon: Icon(Icons.search, size: 20),
                                ),
                              ),
                            ),
                          if (_computed != null && canGroup(_computed!))
                            SizedBox(
                              width: 170,
                              child: DD(
                                key: ValueKey('group-${cur!.id}-$groupBy'),
                                label: 'تجميع حسب',
                                options: [
                                  const Opt(-1, 'بدون'),
                                  for (
                                    var i = 0;
                                    i < _computed!.headers.length;
                                    i++
                                  )
                                    if (!_computed!.numeric.contains(i))
                                      Opt(i, _computed!.headers[i]),
                                ],
                                value: groupBy ?? -1,
                                onChanged: (v) => setState(() {
                                  groupBy = v == -1 ? null : v as int;
                                  _present(cur!);
                                }),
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
                            style: const TextStyle(
                              color: C.muted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      gap(),
                      Expanded(
                        child: failure != null
                            ? _state(
                                Icons.error_outline,
                                'تعذر عرض التقرير',
                                failure!,
                                'أعد المحاولة',
                                _run,
                              )
                            : d == null
                            ? const Center(child: CircularProgressIndicator())
                            : d.rows.isEmpty && d.lead.isEmpty && !busy
                            ? _empty(d)
                            : DataGrid(
                                controller: _grid,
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
                                  for (final x in d.lead)
                                    {..._row(x, strong: true), '_fixed': 'top'},
                                  for (var ri = 0; ri < d.rows.length; ri++)
                                    _row(
                                      d.rows[ri],
                                      at: ri,
                                      strong: d.strong.contains(ri),
                                    ),
                                  for (final x in d.subtotals)
                                    {
                                      ..._row(x, strong: true),
                                      '_fixed': 'bottom',
                                    },
                                ],
                                footer: d.totals == null || d.rows.isEmpty
                                    ? null
                                    : {
                                        for (
                                          var i = 0;
                                          i < d.totals!.length;
                                          i++
                                        )
                                          '$i': d.totals![i],
                                      },
                              ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
