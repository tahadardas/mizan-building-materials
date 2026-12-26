import '../../app/actions.dart';
import '../../core/widgets/attachments_dialog.dart';
import '../sales/delivery_dialog.dart';
import '../../core/widgets/doc_preview.dart';
import '../reports/delete_doc.dart';
import '../../app/theme.dart';
import '../../core/widgets/commands.dart';
import 'package:flutter/material.dart';
import '../../core/widgets/screen_keys.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/view_memory.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../reports/doc_opener.dart';
import '../sales/invoice_dialog.dart';
import '../accounting/entry_dialog.dart';

/// Invoice list for one type (sale or purchase) incl. its returns.
class InvoicesScreen extends ConsumerStatefulWidget {
  const InvoicesScreen({super.key, required this.docType});
  final String docType;
  @override
  ConsumerState<InvoicesScreen> createState() => _S();
}

class _S extends ConsumerState<InvoicesScreen> {
  final searchFocus = FocusNode();

  late final kept = Kept(ref, 'invoices:${widget.docType}');
  late final q = kept.text('q');
  late final from = kept.text('from', monthStart()),
      to = kept.text('to', today());
  final deb = Debouncer();
  late Future<List<DRow>> f;
  late String kind = kept.get('kind', 'main'); // main | returns

  String get type =>
      kind == 'main' ? widget.docType : '${widget.docType}_return';
  String get module => widget.docType == 'sale' ? 'sales' : 'purchases';

  @override
  void initState() {
    super.initState();
    f = _load();
  }

  static const _ps = 100;
  int page = 0;
  bool more = false;

  Future<List<DRow>> _load() async {
    final rows = await _query();
    more = rows.length > _ps;
    // pages go from the newest back; a page reads from oldest to newest
    final cut = more ? rows.sublist(0, _ps) : rows;
    // newest page first, oldest line first; a chosen order is kept as chosen
    final shown = model.sorts.isEmpty ? cut.reversed.toList() : cut;
    return _withLines(shown);
  }

  /// Each invoice followed by its materials, as a statement lists them.
  Future<List<DRow>> _withLines(List<DRow> invoices) async {
    if (invoices.isEmpty) return invoices;
    final items = await ref.read(servicesProvider).db.q(
      'SELECT i.id,i.invoice_id,i.qty,i.unit_price,i.line_total,p.name pname,u.name uname FROM invoice_items i JOIN products p ON p.id=i.product_id JOIN units u ON u.id=i.unit_id WHERE i.invoice_id IN (${List.filled(invoices.length, '?').join(',')}) ORDER BY i.id',
      [for (final v in invoices) v['id']],
    );
    return [
      for (final v in invoices) ...[
        {...v, '_strong': true},
        for (final i in items)
          if (i['invoice_id'] == v['id'])
            {
              ...v,
              '_line': i['id'],
              '_cells': _lineCells(i, v['cur'] as String),
              '_text': _lineCells(i, v['cur'] as String).join('\t'),
            },
      ],
    ];
  }

  static List<String> _lineCells(DRow i, String cur) => [
    '${i['pname']}',
    '${Fx.qty(i['qty'] as int)} ${i['uname']}',
    'السعر ${fmtMoney(i['unit_price'] as int, cur)}',
    fmtMoney(i['line_total'] as int, cur),
  ];

  Widget _line(DRow r) {
    final cells = r['_cells'] as List<String>;
    return Padding(
      // set in from the invoice number
      padding: const EdgeInsetsDirectional.only(start: 64),
      child: Row(
        children: [
          for (var i = 0; i < cells.length; i++)
            Expanded(
              flex: i == 0 ? 3 : 2,
              child: Text(
                bidi(cells[i]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, color: C.muted),
              ),
            ),
          const Spacer(flex: 4),
        ],
      ),
    );
  }

  late final GridModel model = GridStore.session.putIfAbsent(
    'invoices:${widget.docType}',
    GridModel.new,
  );
  Map<String, GridColumn> columns = const {};

  /// The one source of the rows, their totals and the export: the documents of
  /// [types] in the period that the search box matches, with what the list shows.
  (String, List<Object?>) _base(List<String> types) => (
    "SELECT v.id,v.fiscal_year,v.number,v.date,v.status,v.currency_code cur,v.total,v.discount,v.paid,v.remaining,v.doc_type,COALESCE(c.name,'نقدي') party FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id WHERE v.number>0 AND v.doc_type IN (${List.filled(types.length, '?').join(',')}) AND v.date BETWEEN ? AND ? AND (has(COALESCE(c.name,'نقدي'),?) OR has(v.fiscal_year||'-'||v.number,?))",
    [...types, from.text, to.text, '%${q.text.trim()}%', '%${q.text.trim()}%'],
  );

  /// The documents the screen's filters and the table's own ones ask for.
  (String, List<Object?>) _asked() {
    final (base, a) = _base([type]);
    final (sql, args) = model.wrap(base, a, columns, tie: 'id');
    return (
      model.sorts.isEmpty
          ? 'SELECT * FROM ($sql) ORDER BY date DESC, id DESC'
          : sql,
      args,
    );
  }

  Future<List<DRow>> _query() {
    final (sql, args) = _asked();
    return ref
        .read(servicesProvider)
        .db
        .q('$sql LIMIT ${_ps + 1} OFFSET ${page * _ps}', args);
  }

  /// A column filter that a return cannot be matched by (an amount, a number,
  /// a state): the totals are then of the listed documents alone.
  bool get _narrowed =>
      model.search.trim().isNotEmpty ||
      model.filters.keys.any(
        (k) => !const {'party', 'date', 'cur'}.contains(k),
      );

  /// Every document matching the filters (not only this page), per currency.
  /// Drafts and cancelled documents are not sales; returns are netted.
  Future<List<DRow>> _totals() {
    final narrowed = _narrowed;
    final main = narrowed ? type : widget.docType;
    final (base, a) = _base(
      narrowed ? [type] : [widget.docType, '${widget.docType}_return'],
    );
    final (sql, args) = model.wrap(base, a, columns);
    return ref.read(servicesProvider).db.q(
      "SELECT cur, SUM(doc_type=? AND status='posted') n, SUM(status='draft') drafts, "
      "COALESCE(SUM(CASE WHEN doc_type=? AND status='posted' THEN total END),0) total, "
      "COALESCE(SUM(CASE WHEN doc_type=? AND status='posted' THEN discount END),0) disc, "
      "COALESCE(SUM(CASE WHEN doc_type=? AND status='posted' THEN paid END),0) paid, "
      "COALESCE(SUM(CASE WHEN doc_type=? AND status='posted' THEN remaining END),0) rem, "
      "COALESCE(SUM(CASE WHEN doc_type<>? AND status='posted' THEN total END),0) ret "
      'FROM ($sql) GROUP BY cur ORDER BY cur',
      [...List.filled(6, main), ...args],
    );
  }

  late Future<List<DRow>> totals = _totals();

  Widget _totalsBar() => FutureBuilder<List<DRow>>(
    future: totals,
    builder: (_, snap) {
      final rows = snap.data ?? const <DRow>[];
      if (rows.isEmpty) return const SizedBox.shrink();
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        color: C.bg,
        child: Wrap(
          spacing: 24,
          runSpacing: 4,
          children: [
            for (final r in rows)
              Text(
                bidi(_totalsLine(r)),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
          ],
        ),
      );
    },
  );

  String _totalsLine(DRow r) {
    final cur = r['cur'] as String;
    String m(String k) => fmtMoney(r[k] as int, cur);
    final net = (r['total'] as int) - (r['ret'] as int);
    final narrowed = _narrowed;
    return '${narrowed ? 'بحسب التصفية — ' : ''}'
        '$cur: ${r['n']} ${narrowed && kind == 'returns' ? 'مرتجع' : 'فاتورة'}'
        ' • الإجمالي ${m('total')} • الخصم ${m('disc')}'
        ' • المدفوع عند الإنشاء ${m('paid')} • الآجل عند الإنشاء ${m('rem')}'
        '${narrowed ? '' : ' • المرتجعات ${m('ret')} • الصافي ${fmtMoney(net, cur)}'}'
        '${r['drafts'] == 0 ? '' : ' • مسودات ${r['drafts']} (غير محتسبة)'}';
  }

  void reload() {
    // a window may close after its list is gone
    if (!mounted) return;
    setState(() {
      page = 0;
      f = _load();
      totals = _totals();
    });
  }

  /// The table's own filters or order changed.
  void _tableChanged(Map<String, GridColumn> c) {
    columns = c;
    reload();
  }

  void _go(int p) => setState(() {
    page = p;
    f = _load();
  });

  @override
  void dispose() {
    searchFocus.dispose();
    deb.dispose();
    super.dispose();
  }

  Future<void> _view(DRow r) async {
    await openDocument(context, ref, 'invoice:${r['id']}');
    reload();
  }

  Future<void> _cancel(DRow r) async {
    final sv = ref.read(servicesProvider);
    final reason = TextEditingController();
    final docDate = r['date'] as String;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final mayBackdate =
        ref.read(sessionProvider)!.can('settings:edit') &&
        docDate.compareTo(today) < 0;
    var backdate = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('إلغاء المستند'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'المستند ${docNo(r)} بتاريخ $docDate\n'
                'تاريخ الإلغاء: ${backdate ? docDate : today}',
              ),
              gap(),
              const Text(
                'يُعكس أثره على الحسابات والصندوق وذمة الطرف والمخزون بقيود موثقة، ويبقى المستند محفوظاً.',
              ),
              if (mayBackdate)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: backdate,
                  onChanged: (v) => set(() => backdate = v ?? false),
                  title: const Text('تصحيح بتاريخ المستند الأصلي'),
                ),
              if (backdate)
                const Text(
                  'تنبيه: ستتغير تقارير الفترة السابقة، كأن المستند لم يكن.',
                  style: TextStyle(color: C.danger),
                ),
              gap(),
              TF(reason, 'سبب الإلغاء'),
            ],
          ),
          actions: [
            TextButton(
              style: Act.close.quiet,
              onPressed: () => Navigator.pop(c, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              style: Act.delete.filled,
              onPressed: () => Navigator.pop(c, true),
              child: const Text('تأكيد الإلغاء'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    if (await guard(
      context,
      () => sv.trading.cancel(
        r['id'] as int,
        reason.text.trim().isEmpty ? 'بدون سبب' : reason.text.trim(),
        reverseDate: backdate ? docDate : null,
      ),
      ok: 'تم الإلغاء',
    )) {
      ref.read(tickProvider.notifier).bump();
      if (mounted && Navigator.canPop(context)) Navigator.pop(context);
      reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final deletable = mayDelete(ref);
    final s = ref.watch(sessionProvider)!;
    final isSale = widget.docType == 'sale';
    // a save in another window shows here at once
    ref.listen(tickProvider, (_, _) => reload());
    return ScreenKeys(
      search: searchFocus,
      onNew: s.can('$module:add')
          ? () async {
              await showInvoiceDialog(context, widget.docType);
              reload();
            }
          : null,
      child: Column(
        children: [
          pageTitle(
            isSale ? 'المبيعات' : 'المشتريات',
            actions: [
              OutlinedButton.icon(
                onPressed: reload,
                icon: const Icon(Icons.refresh),
                label: const Text('تحديث'),
              ),
              if (isSale)
                OutlinedButton.icon(
                  onPressed: () => guard(context, () async {
                    final doc = await ref
                        .read(servicesProvider)
                        .delivery
                        .pending();
                    if (context.mounted) await showDocPreview(context, doc);
                  }),
                  icon: const Icon(Icons.local_shipping_outlined),
                  label: const Text('لم يُسلَّم'),
                ),
              if (s.can('$module:add'))
                FilledButton.icon(style: Act.add.filled, 
                  onPressed: () async {
                    await showInvoiceDialog(context, widget.docType);
                    reload();
                  },
                  icon: const Icon(Icons.add),
                  label: Text(
                    isSale
                        ? 'فاتورة بيع جديدة (Ctrl+N)'
                        : 'فاتورة شراء جديدة (Ctrl+N)',
                  ),
                ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: TextField(
                  focusNode: searchFocus,
                  controller: q,
                  onChanged: (_) => deb(reload),
                  decoration: InputDecoration(
                    hintText: isSale
                        ? 'بحث بالزبون أو الرقم'
                        : 'بحث بالمورد أو الرقم',
                    prefixIcon: const Icon(Icons.search, size: 20),
                  ),
                ),
              ),
              SizedBox(width: 180, child: DateF(from, 'من', onChanged: reload)),
              SizedBox(width: 180, child: DateF(to, 'إلى', onChanged: reload)),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'main', label: Text('الفواتير')),
                  ButtonSegment(value: 'returns', label: Text('المرتجعات')),
                ],
                selected: {kind},
                onSelectionChanged: (v) {
                  kind = v.first;
                  kept.set('kind', kind);
                  reload();
                },
              ),
            ],
          ),
          gap(),
          Expanded(
            child: GridHost(
              model: model,
              ready: columns.isNotEmpty,
              changed: _tableChanged,
              all: () {
                final (sql, args) = _asked();
                return ref.read(servicesProvider).db.q(sql, args);
              },
              child: AsyncBox<List<DRow>>(
                future: f,
                onRetry: reload,
                builder: (_, rows) => DataGrid(
                  copyModule: module,
                  detail: _line,
                  cols: [
                    Col('الرقم', 'number', fmt: docNo),
                    const Col('التاريخ', 'date'),
                    Col(
                      isSale ? 'الزبون' : 'المورد',
                      'party',
                      flex: 2,
                      fmt: (r) => (r['party'] ?? 'نقدي').toString(),
                    ),
                    const Col(
                      'الإجمالي',
                      'total',
                      type: CT.money,
                      curKey: 'cur',
                    ),
                    const Col('المدفوع', 'paid', type: CT.money, curKey: 'cur'),
                    const Col(
                      'المتبقي',
                      'remaining',
                      type: CT.money,
                      curKey: 'cur',
                    ),
                    const Col('العملة', 'cur'),
                    const Col('الحالة', 'status', type: CT.status),
                  ],
                  rows: rows,
                  empty: q.text.trim().isNotEmpty
                      ? 'لا نتائج لـ «${q.text.trim()}» في هذه المدة'
                      : kind == 'returns'
                      ? 'لا مرتجعات في هذه المدة. لإنشاء مرتجع افتح الفاتورة الأصلية واختر «مرتجع»'
                      : 'لا فواتير بين ${from.text} و ${to.text}. وسّع المدة أو أضف فاتورة (Ctrl+N)',
                  onOpen: _view,
                  menu: [
                    MenuAct('عرض / طباعة', _view, icon: Icons.visibility),
                    MenuAct(
                      'المرفقات',
                      (r) => showAttachments(
                        context,
                        kind: 'invoice:${r['doc_type']}',
                        ref: '${r['fiscal_year']}-${r['number']}',
                        title: 'الفاتورة ${r['fiscal_year']}-${r['number']}',
                        canChange: s.can('$module:add'),
                      ),
                      icon: Icons.attach_file,
                    ),
                    if (isSale && s.can('sales:add'))
                      MenuAct(
                        'إذن تسليم',
                        (r) => showDeliveryDialog(context, r['id'] as int),
                        icon: Icons.local_shipping_outlined,
                        when: (r) =>
                            r['status'] == 'posted' && r['doc_type'] == 'sale',
                      ),
                    if (s.can('reports.financial'))
                      MenuAct(
                        'القيد المحاسبي',
                        (r) => showEntries(context, ref, 'invoice:${r['id']}'),
                        icon: Icons.account_tree_outlined,
                      ),
                    if (s.can('$module:edit'))
                      MenuAct(
                        'تعديل',
                        (r) => showInvoiceDialog(
                          context,
                          widget.docType,
                          editId: r['id'] as int,
                          correct: r['status'] == 'posted',
                        ),
                        icon: Icons.edit,
                        cmd: Cmd.edit,
                        when: (r) => r['status'] != 'cancelled',
                      ),
                    if (s.can('$module:cancel'))
                      MenuAct(
                        'إلغاء',
                        _cancel,
                        icon: Icons.block,
                        when: (r) => r['status'] != 'cancelled',
                      ),
                    if (s.can('$module:cancel'))
                      MenuAct('حذف', (r) async {
                        if (await deleteDocument(
                          context,
                          ref,
                          'invoice',
                          r['id'] as int,
                          docNo(r),
                        )) {
                          reload();
                        }
                      }, icon: Icons.delete_outline,
                        when: (r) => r['status'] == 'draft' || deletable,
                      ),
                  ],
                ),
              ),
            ),
          ),
          PageBar(page: page, hasMore: more, onPage: _go),
          _totalsBar(),
        ],
      ),
    );
  }
}
