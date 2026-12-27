import 'dart:math' as math;
import '../../core/printing/export_service.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/accounting/chart_service.dart';
import '../../app/actions.dart';
import '../../core/widgets/grid_model.dart' show fold, sqlWords;
import '../../core/widgets/paged.dart';
import '../../core/widgets/attachments_dialog.dart';
import 'cheques_tab.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/accounting/accounting_service.dart';
import '../reports/delete_doc.dart';
import '../../core/widgets/commands.dart';
import 'package:flutter/material.dart';
import '../../core/widgets/screen_keys.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/view_memory.dart';
import '../../core/permissions/permissions.dart';
import '../../app/theme.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/master_screen.dart';
import '../../core/widgets/tabs_page.dart';
import 'custody_tab.dart';
import '../reports/doc_opener.dart';
import 'batch_voucher_dialog.dart';
import 'settlement_dialog.dart';
import 'voucher_dialog.dart';
import 'voucher_doc.dart';
import '../../core/widgets/doc_preview.dart';
import '../accounting/entry_dialog.dart';

class TreasuryScreen extends ConsumerWidget {
  const TreasuryScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => TabsPage(
    section: Sec.treasury,
    tabs: [
      ('الصناديق والحركة', const _Movements()),
      ('السندات', const _Vouchers()),
      ('عُهد الموظفين', const CustodyTab()),
      ('إغلاق اليومية', const _Closing()),
      ('بطاقات الصناديق', MasterScreen(_boxCfg)),
      ('الشيكات', const ChequesTab()),
    ],
  );
}

/// Sets, changes or (with an empty amount) removes a box's opening balance.
Future<void> _boxOpening(BuildContext ctx, DRow r, VoidCallback reload) async {
  final sv = ProviderScope.containerOf(ctx).read(servicesProvider);
  final id = r['id'] as int;
  final cur = r['currency_code'] as String;
  final base = await sv.accounting.baseCurrency();
  final old = await sv.db.q1(
    "SELECT e.date,l.debit_orig a,l.rate FROM journal_entries e JOIN journal_lines l ON l.entry_id=e.id WHERE e.source_type='opening_cash' AND e.source_id=? AND l.debit_orig>0",
    [id],
  );
  final latest = old?['rate'] as int? ?? await sv.currency.latestRate(cur);
  String text(int v, int scale) =>
      Fx.fmt(v, scale, trim: true).replaceAll(',', '');
  final amount = TextEditingController(
        text: old == null ? '' : text(old['a'] as int, Fx.mScale),
      ),
      rate = TextEditingController(
        text: latest == null ? '' : text(latest, Fx.rScale),
      ),
      date = TextEditingController(text: (old?['date'] as String?) ?? today());
  if (!ctx.mounted) return;
  final reason = TextEditingController();
  final ok = await formDialog(
    ctx,
    'رصيد افتتاحي: ${r['name']}',
    (_) => [
      if (old != null) ReasonField(reason),
      TF(amount, 'المبلغ ($cur) — اتركه فارغاً للحذف', num: true),
      if (cur != base) TF(rate, 'سعر الصرف', num: true),
      DateF(date, 'التاريخ'),
    ],
    () async {
      final a = amount.text.trim().isEmpty ? 0 : moneyOf(amount);
      final x = cur == base ? Fx.rScale : rateOf(rate);
      if (a > 0 && x <= 0) throw AppException('أدخل سعر الصرف');
      await sv.treasury.setCashOpening(
        id,
        a,
        x,
        date.text,
        reason: reason.text,
      );
    },
  );
  if (ok) reload();
}

final _boxCfg = MasterConfig(
  title: 'صندوق',
  extra: (ctx, reload) => [
    MenuAct(
      'الرصيد الافتتاحي',
      (r) => _boxOpening(ctx, r, reload),
      icon: Icons.account_balance_wallet_outlined,
    ),
  ],
  table: 'cashboxes',
  module: 'treasury',
  cols: const [
    Col('الصندوق', 'name', flex: 3),
    Col('العملة', 'currency_code'),
    Col('فعال', 'active', type: CT.bool_),
  ],
  fields: const [
    FieldSpec('name', 'اسم الصندوق', required: true),
    FieldSpec(
      'currency_code',
      'العملة',
      type: FT.select,
      optionsSql: "SELECT code v, name l FROM currencies WHERE active=1",
      required: true,
      lockOnEdit: true,
    ),
  ],
);

class _Movements extends ConsumerStatefulWidget {
  const _Movements();
  @override
  ConsumerState<_Movements> createState() => _MS();
}

/// The movements holding every word of [query], in the text, number, date,
/// document kind or amounts. It chooses what is shown; balances stay as they are.
List<DRow> cashSearch(List<DRow> rows, String query) {
  String key(String t) => fold(Fx.latinDigits(t)).replaceAll(',', '');
  final words = key(query).split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return rows;
  return [
    for (final r in rows)
      if (r['source_type'] != null)
        if (key(
          [
            r['date'],
            typeCode('${r['source_type']}'),
            r['description'] ?? '',
            fmtMoney((r['din'] as int?) ?? 0, '${r['cur']}'),
            fmtMoney((r['dout'] as int?) ?? 0, '${r['cur']}'),
          ].join(' '),
        )
            case final text when words.every(text.contains))
          r,
  ];
}

/// A box's statement as printed: the rows of the screen, first the balance
/// carried in, and the period's receipts and payments under them.
TableDoc cashStatementDoc(
  String box,
  String from,
  String to,
  List<DRow> rows, {
  String search = '',
}) {
  final cur = '${rows.first['cur']}';
  String m(Object? v) => fmtMoney((v as int?) ?? 0, cur);
  int sum(String k) => rows.fold(0, (a, r) => a + ((r[k] as int?) ?? 0));
  return TableDoc(
    module: 'treasury',
    needs: const {'treasury:view'},
    title: 'كشف $box',
    subtitle: [
      'من $from إلى $to',
      if (search.isNotEmpty) 'البحث: $search',
    ].join(' • '),
    headers: const ['التاريخ', 'المستند', 'البيان', 'وارد', 'صادر', 'الرصيد'],
    numeric: const {3, 4, 5},
    // a search leaves out the opening line
    strong: search.isEmpty ? const {0} : const {},
    // one movement a line, as on screen
    landscape: true,
    screenColors: true,
    rows: [
      for (final r in rows)
        [
          '${r['date']}',
          r['source_type'] == null ? '' : typeCode('${r['source_type']}'),
          '${r['description'] ?? ''}',
          m(r['din']),
          m(r['dout']),
          m(r['run']),
        ],
    ],
    totals: [
      'المجموع',
      '',
      cur,
      m(sum('din')),
      m(sum('dout')),
      // beside the sums of a search the box's balance would mislead
      search.isEmpty ? m(rows.last['run']) : '',
    ],
  );
}

class _MS extends ConsumerState<_Movements> {
  late final kept = Kept(ref, 'cash');
  late int? box = kept.get<int?>('box', null);
  late final from = kept.text('from', monthStart()),
      to = kept.text('to', today()),
      q = kept.text('q');
  late Future<(List<DRow>, List<DRow>)> f;

  @override
  void initState() {
    super.initState();
    f = _load();
  }

  Future<(List<DRow>, List<DRow>)> _load() async {
    final db = ref.read(servicesProvider).db;
    final boxes = await db.q(
      "SELECT c.id,c.name,c.currency_code cur,COALESCE((SELECT SUM(debit_orig-credit_orig) FROM journal_lines WHERE cashbox_id=c.id),0) bal FROM cashboxes c WHERE c.active=1 ORDER BY c.id",
    );
    box ??= boxes.isEmpty ? null : boxes.first['id'] as int;
    if (box == null) return (boxes, <DRow>[]);
    final opening = await db.scalarInt(
      'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.cashbox_id=? AND e.date<?',
      [box, from.text],
    );
    final (skip, skipArgs) = undoneHidden(
      undoneShown(ref),
      from.text,
      to.text,
    );
    final rows = await db.q(
      "SELECT e.date,e.source_type,e.source_id,e.kind,e.description,l.debit_orig din,l.credit_orig dout,l.currency_code cur,v.voucher_type,v.fiscal_year,v.number FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id LEFT JOIN vouchers v ON e.source_type='voucher' AND v.id=e.source_id AND v.number>0 WHERE l.cashbox_id=? AND e.date BETWEEN ? AND ?$skip ORDER BY e.date,e.id,l.id",
      [box, from.text, to.text, ...skipArgs],
    );
    var run = opening;
    final out = <DRow>[
      {
        'date': from.text,
        'description': 'رصيد سابق',
        'din': 0,
        'dout': 0,
        'run': opening,
        'cur':
            rows.firstOrNull?['cur'] ??
            boxes.firstWhere((b) => b['id'] == box)['cur'],
      },
    ];
    for (final r in rows) {
      run += (r['din'] as int) - (r['dout'] as int);
      out.add({...r, 'run': run});
    }
    return (boxes, out);
  }

  void reload() {
    // a window may close after its list is gone
    if (!mounted) return;
    setState(() {
      f = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider)!;
    return AsyncBox<(List<DRow>, List<DRow>)>(
      future: f,
      // on a short screen the page scrolls and the list keeps a usable height
      builder: (_, d) => LayoutBuilder(
        builder: (_, room) => SingleChildScrollView(
          child: SizedBox(
            height: math.max(room.maxHeight, 520),
            child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // wraps to a second line on narrow screens
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final b in d.$1)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 10),
                  child: InkWell(
                    onTap: () {
                      box = b['id'] as int;
                      kept.set('box', box);
                      reload();
                    },
                    child: Card(
                      color: box == b['id']
                          ? C.secondary.withValues(alpha: .15)
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: SizedBox(
                          width: 190,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                b['name'] as String,
                                style: const TextStyle(color: C.muted),
                              ),
                              Directionality(
                                textDirection: TextDirection.ltr,
                                child: Text(
                                  '${fmtMoney(b['bal'] as int, b['cur'] as String)} ${b['cur']}',
                                  style: const TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    color: C.primary,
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
            ],
          ),
          gap(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (s.allows('treasury.receipt') ||
                  s.allows('treasury.payment') ||
                  s.allows('treasury.expense')) ...[
                if (s.can('treasury.receipt'))
                  FilledButton.icon(style: Act.add.filled, 
                    onPressed: () async {
                      await showVoucherDialog(context, 'receipt');
                      reload();
                    },
                    icon: const Icon(Icons.south_west),
                    label: const Text('سند قبض'),
                  ),
                if (s.can('treasury.payment'))
                  FilledButton.icon(style: Act.add.filled, 
                    onPressed: () async {
                      await showVoucherDialog(context, 'payment');
                      reload();
                    },
                    icon: const Icon(Icons.north_east),
                    label: const Text('سند صرف'),
                  ),
                OutlinedButton.icon(style: Act.add.quiet, 
                  onPressed: () async {
                    await showBatchVoucherDialog(context);
                    reload();
                  },
                  icon: const Icon(Icons.table_rows_outlined),
                  label: const Text('سند مجمّع'),
                ),
                if (s.can('treasury.adjustment'))
                  OutlinedButton.icon(
                    onPressed: () async {
                      await showSettlementDialog(context);
                      reload();
                    },
                    icon: const Icon(Icons.balance),
                    label: const Text('تسوية ذمة'),
                  ),
                OutlinedButton(style: Act.add.quiet, 
                  onPressed: () async {
                    await showVoucherDialog(context, 'expense');
                    reload();
                  },
                  child: const Text('سند آخر...'),
                ),
              ],
            ],
          ),
          gap(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(width: 180, child: DateF(from, 'من', onChanged: reload)),
              SizedBox(width: 180, child: DateF(to, 'إلى', onChanged: reload)),
              SizedBox(
                width: 260,
                child: TextField(
                  controller: q,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'بحث في الكشف',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: q.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'مسح البحث',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(q.clear),
                          ),
                  ),
                ),
              ),
              UndoneChip(onChanged: reload),
              ExportBar(
                doc: () {
                  final found = cashSearch(d.$2, q.text);
                  return found.isEmpty
                      ? null
                      : cashStatementDoc(
                          '${d.$1.firstWhere((b) => b['id'] == box)['name']}',
                          from.text,
                          to.text,
                          found,
                          search: q.text.trim(),
                        );
                },
              ),
            ],
          ),
          gap(),
          Expanded(
            child: DataGrid(
              copyModule: 'treasury',
              cols: [
                const Col('التاريخ', 'date'),
                Col(
                  'المستند',
                  'source_type',
                  fmt: (r) => r['source_type'] == null
                      ? ''
                      : typeCode(r['source_type'] as String),
                ),
                const Col('البيان', 'description', flex: 3),
                const Col('وارد', 'din', type: CT.money, curKey: 'cur'),
                const Col('صادر', 'dout', type: CT.money, curKey: 'cur'),
                const Col('الرصيد', 'run', type: CT.money, curKey: 'cur'),
              ],
              rows: cashSearch(d.$2, q.text),
              menu: [
                if (s.can('treasury:cancel'))
                  MenuAct(
                    'حذف سند المصروف نهائياً',
                    (r) async {
                      if (await deleteDocument(
                        context,
                        ref,
                        'voucher',
                        r['source_id'] as int,
                        docNo(r),
                        forGood: true,
                      )) {
                        reload();
                      }
                    },
                    icon: Icons.delete_forever,
                    when: (r) => r['voucher_type'] == 'expense',
                  ),
              ],
              // the movement's own document; a voucher opens ready to edit
              onOpen: (r) async {
                if (r['source_type'] == null) return; // opening balance
                if (await openDocument(
                  context,
                  ref,
                  '${r['source_type']}:${r['source_id']}',
                  edit: true,
                )) {
                  ref.read(tickProvider.notifier).bump();
                  reload();
                }
              },
            ),
          ),
        ],
      ),
          ),
        ),
      ),
    );
  }
}

class _Vouchers extends ConsumerStatefulWidget {
  const _Vouchers();
  @override
  ConsumerState<_Vouchers> createState() => _VS();
}

class _VS extends ConsumerState<_Vouchers> {
  final searchFocus = FocusNode();

  @override
  void dispose() {
    searchFocus.dispose();
    super.dispose();
  }

  late final kept = Kept(ref, 'vouchers');
  late final from = kept.text('from', monthStart()),
      to = kept.text('to', today()),
      q = kept.text('q');
  final deb = Debouncer();
  int stamp = 0;

  static final _types = sqlWords('v.voucher_type', {
    for (final t in const [
      'receipt',
      'payment',
      'expense',
      'advance',
      'wage',
      'drawing',
      'capital',
      'transfer',
      'exchange',
      'adjustment',
    ])
      t: typeCode(t),
  });

  /// The one source of the rows, their totals and the export.
  String get _sql =>
      "SELECT v.*, $_types type_h, COALESCE(c.name,e.name,'') party_h FROM vouchers v LEFT JOIN contacts c ON c.id=v.contact_id LEFT JOIN employees e ON e.id=v.employee_id WHERE v.number>0 AND v.date BETWEEN ? AND ? AND (has(COALESCE(c.name,''),?) OR has(COALESCE(e.name,''),?) OR has(COALESCE(v.description,''),?)) ORDER BY v.date DESC, v.id DESC";

  List<Object?> get _args => [
    from.text,
    to.text,
    ...List.filled(3, '%${q.text.trim()}%'),
  ];

  /// Money in, money out and how many posted documents, per currency, of the
  /// vouchers the list asks for.
  Future<Widget> _totals(String sql, List<Object?> args) async => _totalsBar(
    await ref
        .read(servicesProvider)
        .db
        .q(
          "SELECT currency_code cur, COUNT(*) n, COALESCE(SUM(CASE WHEN voucher_type IN ('receipt','capital') THEN amount ELSE 0 END),0) inn, COALESCE(SUM(CASE WHEN voucher_type IN ('payment','expense','advance','wage','drawing') THEN amount ELSE 0 END),0) out, COALESCE(SUM(voucher_type='transfer'),0) transfers, COALESCE(SUM(voucher_type='exchange'),0) exchanges, COALESCE(SUM(voucher_type='adjustment'),0) adjustments FROM ($sql) WHERE status='posted' GROUP BY currency_code ORDER BY currency_code",
          args,
        ),
  );

  Widget _totalsBar(List<DRow> rows) {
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
              bidi(
                '${r['cur']}: ${r['n']} سند • قبض ${fmtMoney(r['inn'] as int, r['cur'] as String)} • صرف ${fmtMoney(r['out'] as int, r['cur'] as String)} • صافي ${fmtMoney((r['inn'] as int) - (r['out'] as int), r['cur'] as String)}'
                // box-to-box moves are neither receipts nor expenses
                '${r['transfers'] == 0 ? '' : ' • تحويلات ${r['transfers']}'}'
                '${r['exchanges'] == 0 ? '' : ' • صرافة ${r['exchanges']}'}'
                '${r['adjustments'] == 0 ? '' : ' • تسويات ${r['adjustments']}'}',
              ),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
        ],
      ),
    );
  }

  void reload() {
    // a window may close after its list is gone
    if (mounted) setState(() => stamp++);
  }

  Future<void> _cancel(DRow r) async {
    if (!await confirm(
      context,
      'إلغاء السند ${docNo(r)}؟ سيتم عكس أثره بقيد موثق.',
      yes: 'إلغاء السند',
    ))
      return;
    if (!mounted) return;
    if (await guard(
      context,
      () => ref
          .read(servicesProvider)
          .treasury
          .cancel(r['id'] as int, 'إلغاء يدوي'),
      ok: 'تم إلغاء السند',
    )) {
      ref.read(tickProvider.notifier).bump();
      reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final deletable = mayDelete(ref);
    final s = ref.watch(sessionProvider)!;
    return ScreenKeys(
      search: searchFocus,
      child: Column(
        children: [
          Row(
            children: [
              SizedBox(
                width: 220,
                child: TextField(
                  focusNode: searchFocus,
                  controller: q,
                  onChanged: (_) => deb(reload),
                  decoration: const InputDecoration(
                    hintText: 'بحث بالطرف أو البيان',
                    prefixIcon: Icon(Icons.search, size: 20),
                  ),
                ),
              ),
              gap(),
              SizedBox(width: 180, child: DateF(from, 'من', onChanged: reload)),
              gap(),
              SizedBox(width: 180, child: DateF(to, 'إلى', onChanged: reload)),
            ],
          ),
          gap(),
          Expanded(
            child: PagedBox(
              upward: true,
              pageSize: 100,
              query: ref.read(servicesProvider).db.q,
              sql: _sql,
              args: _args,
              stamp: stamp,
              totals: _totals,
              builder: (_, rows) => DataGrid(
                copyModule: 'treasury',
                empty:
                    'لا سندات مطابقة بين ${from.text} و ${to.text}. وسّع المدة أو أضف سنداً من تبويب «الصناديق والحركة»',
                cols: [
                  Col('الرقم', 'number', fmt: docNo),
                  const Col('النوع', 'type_h', flex: 2),
                  const Col('التاريخ', 'date'),
                  const Col('الطرف', 'party_h', flex: 2),
                  const Col(
                    'المبلغ',
                    'amount',
                    type: CT.money,
                    curKey: 'currency_code',
                  ),
                  const Col('العملة', 'currency_code'),
                  const Col('البيان', 'description', flex: 2),
                  const Col('الحالة', 'status', type: CT.status),
                ],
                rows: rows,
                onOpen: (r) async {
                  if (await openDocument(context, ref, 'voucher:${r['id']}')) {
                    reload();
                  }
                },
                menu: [
                  MenuAct('طباعة', (r) async {
                    await guard(context, () async {
                      final doc = await voucherDoc(
                        ref.read(servicesProvider),
                        r['id'] as int,
                      );
                      if (context.mounted) await showDocPreview(context, doc);
                    });
                  }, icon: Icons.print),
                  MenuAct(
                    'المرفقات',
                    (r) => showAttachments(
                      context,
                      kind: 'voucher:${r['voucher_type']}',
                      ref: '${r['fiscal_year']}-${r['number']}',
                      title: 'السند ${r['fiscal_year']}-${r['number']}',
                      canChange: s.can('treasury:edit'),
                    ),
                    icon: Icons.attach_file,
                  ),
                  if (s.can('reports.financial'))
                    MenuAct(
                      'القيد المحاسبي',
                      (r) => showEntries(context, ref, 'voucher:${r['id']}'),
                      icon: Icons.account_tree_outlined,
                    ),
                  if (s.can('treasury:edit'))
                    MenuAct(
                      'تعديل السند',
                      (r) => showVoucherDialog(
                        context,
                        r['voucher_type'] as String,
                        editId: r['id'] as int,
                      ),
                      icon: Icons.edit,
                      cmd: Cmd.edit,
                      when: (r) => r['status'] == 'posted',
                    ),
                  if (s.can('treasury:cancel'))
                    MenuAct(
                      'إلغاء السند',
                      _cancel,
                      icon: Icons.block,
                      when: (r) => r['status'] == 'posted',
                    ),
                  if (s.can('treasury:cancel'))
                    MenuAct(
                      'حذف نهائي',
                      (r) async {
                        if (await deleteDocument(
                          context,
                          ref,
                          'voucher',
                          r['id'] as int,
                          docNo(r),
                          forGood: true,
                        )) {
                          reload();
                        }
                      },
                      icon: Icons.delete_forever,
                      when: (r) =>
                          deletable || r['voucher_type'] == 'expense',
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Closing extends ConsumerStatefulWidget {
  const _Closing();
  @override
  ConsumerState<_Closing> createState() => _CS();
}

class _CS extends ConsumerState<_Closing> {
  final date = TextEditingController(text: today());
  final actual = <int, TextEditingController>{};
  late Future<List<DRow>> f;

  @override
  void initState() {
    super.initState();
    f = _load();
  }

  Future<List<DRow>> _load() => ref
      .read(servicesProvider)
      .db
      .q(
        "SELECT c.id,c.name,c.currency_code cur,COALESCE((SELECT SUM(debit_orig-credit_orig) FROM journal_lines WHERE cashbox_id=c.id),0) bal,(SELECT id FROM cash_closings WHERE cashbox_id=c.id AND status='active' ORDER BY date DESC LIMIT 1) last_id,(SELECT actual_balance FROM cash_closings WHERE cashbox_id=c.id AND status='active' ORDER BY date DESC LIMIT 1) last_actual,(SELECT book_balance FROM cash_closings WHERE cashbox_id=c.id AND status='active' ORDER BY date DESC LIMIT 1) last_book,(SELECT diff FROM cash_closings WHERE cashbox_id=c.id AND status='active' ORDER BY date DESC LIMIT 1) last_diff,(SELECT reason FROM cash_closings WHERE cashbox_id=c.id AND status='active' ORDER BY date DESC LIMIT 1) last_reason,(SELECT v.fiscal_year||'-'||v.number FROM cash_closings k JOIN vouchers v ON v.id=k.adjustment_voucher_id WHERE k.cashbox_id=c.id AND k.status='active' ORDER BY k.date DESC LIMIT 1) last_voucher,(SELECT u.username FROM cash_closings k LEFT JOIN users u ON u.id=k.user_id WHERE k.cashbox_id=c.id AND k.status='active' ORDER BY k.date DESC LIMIT 1) last_user,(SELECT date FROM cash_closings WHERE cashbox_id=c.id AND status='active' ORDER BY date DESC LIMIT 1) last_date FROM cashboxes c WHERE c.active=1",
      );

  Future<void> _close(DRow b) async {
    final c = actual[b['id']];
    final a = c == null ? null : Fx.tryParse(c.text, Fx.mScale);
    if (a == null || c!.text.trim().isEmpty) {
      toast(context, 'أدخل النقد الفعلي', error: true);
      return;
    }
    final sv = ref.read(servicesProvider);
    final book = await sv.accounting.cashboxBalance(
      b['id'] as int,
      asOf: date.text,
    );
    final diff = a - book;
    String? reason;
    if (diff != 0) {
      final rc = TextEditingController();
      reason = await showDialog<String>(
        context: context,
        builder: (dc) => AlertDialog(
          title: Text(
            'الفرق ${fmtMoney(diff, b['cur'] as String)} ${b['cur']} (الدفتري ${fmtMoney(book, b['cur'] as String)})',
          ),
          content: TextField(
            controller: rc,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'سبب الفرق (إلزامي)'),
          ),
          actions: [
            TextButton(style: Act.close.quiet, 
              onPressed: () => Navigator.pop(dc),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dc, rc.text.trim()),
              child: const Text('متابعة'),
            ),
          ],
        ),
      );
      if (reason == null || reason.isEmpty) return;
    }
    if (!await confirm(
      context,
      diff == 0
          ? 'الرصيد مطابق. تثبيت الإغلاق؟'
          : 'الفرق ${fmtMoney(diff, b['cur'] as String)} ${b['cur']} سيُسجَّل كتسوية صندوق. متابعة؟',
    ))
      return;
    if (!mounted) return;
    if (await guard(
      context,
      () => ref
          .read(servicesProvider)
          .treasury
          .closeCashbox(date.text, b['id'] as int, a, reason: reason),
      ok: 'تم إغلاق الصندوق',
    )) {
      ref.read(tickProvider.notifier).bump();
      setState(() => f = _load());
    }
  }

  Future<void> _cancelClosing(DRow b) async {
    final rc = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text('إلغاء إغلاق ${b['name']} بتاريخ ${b['last_date']}'),
        content: TextField(
          controller: rc,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'سبب إلغاء الإغلاق (إلزامي)',
          ),
        ),
        actions: [
          TextButton(style: Act.close.quiet, 
            onPressed: () => Navigator.pop(dc),
            child: const Text('رجوع'),
          ),
          FilledButton(style: Act.delete.filled, 
            onPressed: () => Navigator.pop(dc, rc.text.trim()),
            child: const Text('إلغاء الإغلاق'),
          ),
        ],
      ),
    );
    if (reason == null || reason.isEmpty || !mounted) return;
    if (await guard(
      context,
      () => ref
          .read(servicesProvider)
          .treasury
          .cancelClosing(b['last_id'] as int, reason),
      ok: 'أُلغي الإغلاق وسند التسوية المرتبط به',
    )) {
      ref.read(tickProvider.notifier).bump();
      setState(() => f = _load());
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          SizedBox(width: 170, child: DateF(date, 'تاريخ الإغلاق')),
          gap(),
          const Expanded(
            child: Text(
              'قارن الرصيد الدفتري بالنقد الفعلي في الدرج ثم أغلق اليومية.',
              style: TextStyle(color: C.muted),
            ),
          ),
        ],
      ),
      gap(),
      Expanded(
        child: AsyncBox<List<DRow>>(
          future: f,
          builder: (_, boxes) => ListView(
            children: [
              for (final b in boxes)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${b['name']} (${b['cur']})',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            'الدفتري: ${fmtMoney(b['bal'] as int, b['cur'] as String)}',
                          ),
                        ),
                        SizedBox(
                          width: 170,
                          child: TF(
                            actual.putIfAbsent(
                              b['id'] as int,
                              () => TextEditingController(),
                            ),
                            'النقد الفعلي',
                            num: true,
                          ),
                        ),
                        gap(),
                        FilledButton(
                          onPressed: () => _close(b),
                          child: const Text('إغلاق الصندوق'),
                        ),
                        gap(),
                        Expanded(
                          flex: 2,
                          child: b['last_date'] == null
                              ? const Text(
                                  'لم يُغلق بعد',
                                  style: TextStyle(color: C.muted),
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'آخر إغلاق فعّال: ${b['last_date']} — دفتري ${fmtMoney(b['last_book'] as int, b['cur'] as String)} / فعلي ${fmtMoney(b['last_actual'] as int, b['cur'] as String)} / فرق ${fmtMoney(b['last_diff'] as int, b['cur'] as String)}',
                                      style: const TextStyle(
                                        color: C.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                    if ((b['last_reason'] as String?)
                                            ?.isNotEmpty ==
                                        true)
                                      Text(
                                        'السبب: ${b['last_reason']}',
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    Text(
                                      '${b['last_voucher'] != null ? 'سند التسوية ${b['last_voucher']} — ' : ''}المستخدم: ${b['last_user'] ?? '-'}',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ],
                                ),
                        ),
                        if (b['last_id'] != null) ...[
                          gap(),
                          OutlinedButton(style: Act.delete.quiet, 
                            onPressed: () => _cancelClosing(b),
                            child: const Text('إلغاء الإغلاق'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );
}
