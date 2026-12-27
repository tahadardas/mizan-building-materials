// Accounting: chart of accounts with ledgers, partners, the partners' report and
// the trial balance.
import '../../app/view_memory.dart';
import 'dart:math' as math;
import '../reports/account_picker.dart';
import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/account_service.dart';
import '../../core/accounting/chart_service.dart';
import '../../core/accounting/partner_service.dart';
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/tabs_page.dart';
import '../reports/doc_opener.dart';
import '../reports/report_defs.dart';
import 'entry_dialog.dart';
import 'partner_month_tab.dart';

class AccountingScreen extends StatelessWidget {
  const AccountingScreen({super.key});

  @override
  Widget build(BuildContext context) => const TabsPage(
    section: Sec.accounting,
    tabs: [
      ('دليل الحسابات', ChartTab()),
      ('الشركاء', PartnersTab()),
      ('محاسبة الشهر', PartnerMonthTab()),
      ('تقرير الشركاء', ReportTab('partners')),
      ('ميزان المراجعة', ReportTab('trial')),
    ],
  );
}

String _today() => DateTime.now().toIso8601String().substring(0, 10);
String _yearStart() => '${DateTime.now().year}-01-01';

/// A debit or credit balance in words.
String _side(int v, String base) => v == 0
    ? fmtMoney(0, base)
    : '${fmtMoney(v.abs(), base)} ${v > 0 ? 'مدين' : 'دائن'}';

class ChartTab extends ConsumerStatefulWidget {
  const ChartTab({super.key});
  @override
  ConsumerState<ChartTab> createState() => _Chart();
}

class _Chart extends ConsumerState<ChartTab> {
  final from = TextEditingController(text: _yearStart());
  final to = TextEditingController(text: _today());
  final open = <String>{'1', '2', '3', '4', '5'};
  List<ChartNode> roots = [];
  ChartNode? picked;
  (int, List<LedgerLine>) ledger = (0, []);
  String base = 'USD';
  var _ask = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final sv = ref.read(servicesProvider);
    final mine = ++_ask;
    final b = await sv.accounting.baseCurrency();
    final tree = await chartOfAccounts(sv.db, to.text);
    ChartNode? find(List<ChartNode> list, String code) {
      for (final n in list) {
        if (n.code == code) return n;
        final below = find(n.children, code);
        if (below != null) return below;
      }
      return null;
    }

    final node = picked == null ? null : find(tree, picked!.code);
    final lines = node == null
        ? (0, <LedgerLine>[])
        : await ledgerOf(
            sv.db,
            node.lines,
            from.text,
            to.text,
            undone: undoneShown(ref),
          );
    if (!mounted || mine != _ask) return;
    setState(() {
      base = b;
      roots = tree;
      picked = node;
      ledger = lines;
    });
  }

  List<(ChartNode, int)> _visible() {
    final out = <(ChartNode, int)>[];
    void add(ChartNode n, int depth) {
      out.add((n, depth));
      if (open.contains(n.code)) {
        for (final c in n.children) {
          add(c, depth + 1);
        }
      }
    }

    for (final r in roots) {
      add(r, 0);
    }
    return out;
  }

  Widget _node(ChartNode n, int depth) => Material(
    color: picked?.code == n.code
        ? C.secondary.withValues(alpha: .14)
        : Colors.transparent,
    child: InkWell(
      onTap: () {
        picked = n;
        _load();
      },
      child: Padding(
        padding: EdgeInsetsDirectional.only(start: 6.0 + depth * 16, end: 8),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              height: 30,
              child: n.children.isEmpty
                  ? null
                  : IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      tooltip: open.contains(n.code) ? 'طي' : 'توسيع',
                      icon: Icon(
                        open.contains(n.code)
                            ? Icons.expand_more
                            : Icons.chevron_left,
                      ),
                      onPressed: () => setState(
                        () => open.contains(n.code)
                            ? open.remove(n.code)
                            : open.add(n.code),
                      ),
                    ),
            ),
            SizedBox(
              width: 46,
              child: Text(
                n.code.contains('-') ? '' : n.code,
                style: const TextStyle(color: C.muted, fontSize: 12),
              ),
            ),
            if (n.group)
              const Padding(
                padding: EdgeInsetsDirectional.only(end: 4),
                child: Icon(Icons.folder_outlined, size: 16, color: C.muted),
              ),
            Expanded(
              child: Text(
                n.name,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: depth == 0 ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
            ),
            Text(
              bidi(_side(n.balance, base)),
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _change(Future<void> Function() run, String done) async {
    if (!await guard(context, run, ok: done)) return;
    ref.read(tickProvider.notifier).bump();
    await _load();
  }

  Future<String?> _ask1(String title, [String text = '']) {
    final name = TextEditingController(text: text);
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 360,
          child: TF(name, 'اسم الحساب', autofocus: true),
        ),
        actions: [
          TextButton(style: Act.close.quiet,
            onPressed: () => Navigator.pop(c),
            child: const Text('إلغاء'),
          ),
          FilledButton(style: Act.save.filled,
            onPressed: () => Navigator.pop(c, name.text),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }

  /// Every aggregate account of the tree with its name.
  List<ChartNode> _groups() {
    final out = <ChartNode>[];
    void walk(ChartNode n) {
      if (n.group) out.add(n);
      n.children.forEach(walk);
    }

    roots.forEach(walk);
    return out;
  }

  Future<void> _move(ChartNode node) async {
    final sv = ref.read(servicesProvider);
    final targets = [
      for (final g in _groups())
        if (g.code[0] == node.code[0] && g.code != node.code) g,
    ];
    // '' is back where the program keeps it
    final to = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('نقل «${node.name}» تحت'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, ''),
            child: const Text('موضعه الأصلي'),
          ),
          for (final g in targets)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, g.code),
              child: Text('${g.code} • ${g.name}'),
            ),
          if (targets.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('أنشئ أولاً حساباً تجميعياً في هذا الصنف'),
            ),
        ],
      ),
    );
    if (to == null) return;
    if (to.isNotEmpty) open.add(to);
    await _change(
      () => sv.accounts.move(node.code, to.isEmpty ? null : to),
      'نُقل الحساب',
    );
  }

  /// Puts a customer's or a supplier's account under an aggregate account.
  Future<void> _link(ChartNode group) async {
    final sv = ref.read(servicesProvider);
    final customers = group.code.startsWith('1');
    final rows = await sv.db.q(
      'SELECT id,code,name FROM contacts WHERE active=1 AND ${customers ? 'is_customer' : 'is_supplier'}=1 ORDER BY name',
    );
    if (!mounted) return;
    int? picked_;
    final id = await showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          '${customers ? 'ربط زبون' : 'ربط مورد'} بالحساب «${group.name}»',
        ),
        content: SizedBox(
          width: 420,
          child: Picker(
            label: customers ? 'الزبون' : 'المورد',
            options: [
              for (final r in rows)
                Opt(r['id'] as int, '${r['name']}  (${r['code']})'),
            ],
            value: null,
            onChanged: (o) => picked_ = o?.id as int?,
          ),
        ),
        actions: [
          TextButton(
            style: Act.close.quiet,
            onPressed: () => Navigator.pop(c),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, picked_),
            child: const Text('ربط'),
          ),
        ],
      ),
    );
    if (id == null) return;
    open.add(group.code);
    await _change(
      () => sv.accounts.move('${customers ? '1200' : '2100'}-$id', group.code),
      'رُبط الحساب',
    );
  }

  /// Which activity of the cash flow statement this account's money is.
  Future<void> _classify(ChartNode node) async {
    final sv = ref.read(servicesProvider);
    final now = (await cashClasses(sv.db))[node.code] ?? '';
    if (!mounted) return;
    final chosen = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('تصنيف «${node.name}» في التدفقات النقدية'),
        children: [
          for (final (key, label) in const [
            ('operating', 'تشغيلي'),
            ('investing', 'استثماري (أصول)'),
            ('financing', 'تمويلي (قروض والتزامات)'),
            ('', 'غير مصنف'),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, key),
              child: Text(key == now ? '● $label' : label),
            ),
        ],
      ),
    );
    if (chosen == null) return;
    await _change(
      () => sv.accounts.setCashClass(node.code, chosen.isEmpty ? null : chosen),
      'حُفظ التصنيف',
    );
  }

  /// The card of the picked account: where it closes and what may be done.
  Widget _card(ChartNode node) {
    final sv = ref.read(servicesProvider);
    final code = node.code;
    final may = ref.read(sessionProvider)?.can('settings:edit') ?? false;
    final own =
        !code.contains('-') && !code.startsWith('33') && node.system == false;
    final group = node.group;
    final renames =
        !code.contains('-') && !code.startsWith('33') && code.length >= 4;
    final note = switch (code.split('-').first) {
      '1010' => 'الصناديق تضاف من إعداداتها في قسم الصندوق',
      '1200' || '2100' => 'الحسابات الفرعية تضاف من «الزبائن والموردون»',
      '33' => 'حسابات الشركاء تضاف من تبويب «الشركاء»',
      _ => '',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            bidi(
              '${code.contains('-') ? '' : '$code • '}الحساب الختامي: ${closingAccount(code)}',
            ),
            style: const TextStyle(color: C.muted, fontSize: 12),
          ),
          if (may && (code.length == 1 || group))
            OutlinedButton.icon(
              style: Act.add.quiet,
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('حساب تجميعي جديد'),
              onPressed: () async {
                final name = await _ask1('حساب تجميعي تحت «${node.name}»');
                if (name == null) return;
                open.add(code);
                await _change(
                  () => sv.accounts.addGroup(code, name),
                  'أضيف الحساب',
                );
              },
            ),
          if (may && group && (code[0] == '1' || code[0] == '2'))
            OutlinedButton.icon(
              style: Act.add.quiet,
              icon: const Icon(Icons.link, size: 18),
              label: Text(code[0] == '1' ? 'ربط زبون' : 'ربط مورد'),
              onPressed: () => _link(node),
            ),
          if (may && code.length >= 4)
            OutlinedButton.icon(
              style: Act.edit.quiet,
              icon: const Icon(Icons.drive_file_move_outline, size: 18),
              label: const Text('نقل تحت…'),
              onPressed: () => _move(node),
            ),
          if (may && parentFor(code, group: group) != null)
            OutlinedButton.icon(style: Act.add.quiet,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('إضافة حساب فرعي'),
              onPressed: () async {
                final name = await _ask1('حساب فرعي تحت «${node.name}»');
                if (name == null) return;
                open.add(code);
                await _change(() => sv.accounts.add(code, name), 'أضيف الحساب');
              },
            ),
          if (may && renames)
            OutlinedButton.icon(style: Act.edit.quiet,
              icon: const Icon(Icons.edit, size: 18),
              label: const Text('تعديل الاسم'),
              onPressed: () async {
                final name = await _ask1('بطاقة الحساب $code', node.name);
                if (name == null) return;
                await _change(
                  () => sv.accounts.rename(code, name),
                  'عُدّل الحساب',
                );
              },
            ),
          if (may && own && !group && (code[0] == '1' || code[0] == '2'))
            OutlinedButton.icon(
              style: Act.edit.quiet,
              icon: const Icon(Icons.swap_vert, size: 18),
              label: const Text('تصنيف التدفق النقدي'),
              onPressed: () => _classify(node),
            ),
          if (may && own) ...[
            if (node.expenseType)
              OutlinedButton(
                onPressed: () => _change(
                  () => sv.accounts.setActive(code, node.stopped),
                  node.stopped ? 'أعيد تفعيله' : 'أوقف',
                ),
                child: Text(node.stopped ? 'إعادة تفعيل' : 'إيقاف'),
              ),
            OutlinedButton.icon(style: Act.delete.quiet,
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('حذف'),
              onPressed: () async {
                if (!await confirm(context, 'حذف الحساب «${node.name}»؟')) {
                  return;
                }
                await _change(() async {
                  await sv.accounts.remove(code);
                  picked = null;
                }, 'حذف الحساب');
              },
            ),
          ],
          if (note.isNotEmpty)
            Text(note, style: const TextStyle(color: C.muted, fontSize: 12)),
        ],
      ),
    );
  }

  TableDoc? _doc() {
    final node = picked;
    final rows = node == null
        ? [
            for (final (n, depth) in _visible())
              [
                n.code.contains('-') ? '' : n.code,
                '${'   ' * depth}${n.name}',
                fmtMoney(n.debit, base),
                fmtMoney(n.credit, base),
                _side(n.balance, base),
              ],
          ]
        : [
            ['', '', 'رصيد سابق', '', '', _side(ledger.$1, base)],
            for (final l in ledger.$2)
              [
                '${l.row['date']}',
                typeLabel('${l.row['st']}'),
                '${l.row['description'] ?? ''}',
                fmtMoney(l.debit, base),
                fmtMoney(l.credit, base),
                _side(l.balance, base),
              ],
          ];
    return TableDoc(
      title: node == null ? 'دليل الحسابات' : 'دفتر أستاذ: ${node.name}',
      subtitle: node == null
          ? 'كما في ${to.text}'
          : 'من ${from.text} إلى ${to.text}',
      info: ['العملة المحاسبية: $base'],
      headers: node == null
          ? ['الرمز', 'الحساب', 'مدين', 'دائن', 'الرصيد']
          : ['التاريخ', 'المستند', 'البيان', 'مدين', 'دائن', 'الرصيد'],
      rows: rows,
      numeric: node == null ? {2, 3, 4} : {3, 4, 5},
      landscape: true,
      module: 'reports',
      needs: {'reports.financial'},
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(tickProvider, (_, _) => _load());
    final node = picked;
    // the tree and the ledger share what a small or scaled screen has; a
    // short one scrolls the ledger side instead of squeezing the table away
    return LayoutBuilder(
      builder: (context, box) => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: (box.maxWidth * .36).clamp(230, 420),
            child: Card(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [for (final (n, d) in _visible()) _node(n, d)],
              ),
            ),
          ),
          gap(12),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  pageTitle(node == null ? 'اختر حساباً من الدليل' : node.name),
                  if (node != null) _card(node),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      SizedBox(
                        width: 180,
                        child: DateF(from, 'من', onChanged: _load),
                      ),
                      SizedBox(
                        width: 180,
                        child: DateF(to, 'إلى', onChanged: _load),
                      ),
                      UndoneChip(onChanged: _load),
                      ExportBar(doc: _doc),
                    ],
                  ),
                  gap(),
                  if (node != null)
                    Text(
                      bidi(
                        'رصيد سابق: ${_side(ledger.$1, base)} • الرصيد الختامي: ${_side(ledger.$2.isEmpty ? ledger.$1 : ledger.$2.last.balance, base)}',
                      ),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  gap(6),
                  SizedBox(
                    height: (box.maxHeight - 190).clamp(260, double.infinity),
                    child: node == null
                        ? const SizedBox()
                        : DataGrid(
                            ruled: true,
                            copyModule: 'reports',
                            copyNeeds: const {'reports.financial'},
                            empty: 'لا توجد حركات في هذه الفترة',
                            onOpen: (r) async {
                              if (await openDocument(
                                context,
                                ref,
                                '${r['_ref']}',
                              )) {
                                _load();
                              }
                            },
                            menu: [
                              MenuAct(
                                'القيد المحاسبي',
                                (r) =>
                                    showEntries(context, ref, '${r['_ref']}'),
                                icon: Icons.account_tree_outlined,
                              ),
                            ],
                            cols: [
                              const Col('التاريخ', 'date', flex: 2),
                              const Col('المستند', 'doc', flex: 2),
                              const Col('البيان', 'text', flex: 5),
                              const Col('مدين', 'd', flex: 2, type: CT.int_),
                              const Col('دائن', 'c', flex: 2, type: CT.int_),
                              const Col('الرصيد', 'b', flex: 3, type: CT.int_),
                            ],
                            rows: [
                              for (final l in ledger.$2)
                                {
                                  '_ref': '${l.row['st']}:${l.row['sid']}',
                                  'date': l.row['date'],
                                  'doc': typeLabel('${l.row['st']}'),
                                  'text': l.row['description'] ?? '',
                                  'd': fmtMoney(l.debit, base),
                                  'c': fmtMoney(l.credit, base),
                                  'b': _side(l.balance, base),
                                },
                            ],
                          ),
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

class PartnersTab extends ConsumerStatefulWidget {
  const PartnersTab({super.key});
  @override
  ConsumerState<PartnersTab> createState() => _Partners();
}

class _Partners extends ConsumerState<PartnersTab> {
  List<Partner> all = [];
  bool equal = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final sv = ref.read(servicesProvider);
    final list = await sv.partners.list();
    final eq = await sv.partners.equalLevies();
    if (mounted) {
      setState(() {
        all = list;
        equal = eq;
      });
    }
  }

  Future<void> _edit([Partner? p]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => PartnerDialog(p),
    );
    if (saved == true) {
      ref.read(tickProvider.notifier).bump();
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final may = ref.watch(sessionProvider)?.can('treasury.capital') ?? false;
    final total = all.where((p) => p.active).fold(0, (a, p) => a + p.share);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        pageTitle(
          'الشركاء ونسبهم من الأرباح',
          actions: [
            if (may)
              FilledButton.icon(style: Act.add.filled,
                icon: const Icon(Icons.person_add_alt, size: 20),
                label: const Text('شريك جديد'),
                onPressed: () => _edit(),
              ),
          ],
        ),
        Text(
          'مجموع النسب: ${Fx.qty(total)}%${total == fullShare || all.isEmpty ? '' : ' — الباقي ${Fx.qty(fullShare - total)}% غير موزع'}',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: total == fullShare || all.isEmpty ? C.primary : C.danger,
          ),
        ),
        gap(),
        SizedBox(
          width: 360,
          child: DD(
            label: 'توزيع الضرائب والمخالفات على الشركاء',
            options: const [
              Opt('equal', 'بالتساوي'),
              Opt('share', 'حسب نسبة كل شريك'),
            ],
            value: equal ? 'equal' : 'share',
            onChanged: (v) async {
              await guard(context, () async {
                await ref
                    .read(servicesProvider)
                    .partners
                    .setEqualLevies(v == 'equal');
              });
              _load();
            },
          ),
        ),
        gap(),
        const Text(
          'لتسجيل ضريبة أو مخالفة: سند مصروف بنوع «ضريبة أو رسم» أو «مخالفة بلدية أو غرامة». '
          'ولتسجيل مسحوبات شريك: سند «مسحوبات» ثم اختر الشريك.',
          style: TextStyle(color: C.muted, fontSize: 12),
        ),
        gap(),
        Expanded(
          child: DataGrid(
            empty: 'أضف الشريك الأول ونسبته من الأرباح',
            onOpen: may
                ? (r) => _edit(all.firstWhere((p) => p.code == r['code']))
                : null,
            cols: const [
              Col('الحساب', 'code'),
              Col('الشريك', 'name', flex: 3),
              Col('النسبة', 'share'),
              Col('الهاتف', 'phone', flex: 2),
              Col('ملاحظات', 'notes', flex: 3),
              Col('الحالة', 'state'),
            ],
            rows: [
              for (final p in all)
                {
                  'code': p.code,
                  'name': p.name,
                  'share': '${Fx.qty(p.share)}%',
                  'phone': p.phone,
                  'notes': p.notes,
                  'state': p.active ? 'فعال' : 'موقوف',
                },
            ],
          ),
        ),
      ],
    );
  }
}

class PartnerDialog extends ConsumerStatefulWidget {
  const PartnerDialog(this.partner, {super.key});
  final Partner? partner;
  @override
  ConsumerState<PartnerDialog> createState() => _Dialog();
}

class _Dialog extends ConsumerState<PartnerDialog> {
  late final name = TextEditingController(text: widget.partner?.name);
  late final share = TextEditingController(
    text: widget.partner == null
        ? ''
        : Fx.qty(widget.partner!.share).replaceAll(',', ''),
  );
  late final phone = TextEditingController(text: widget.partner?.phone);
  late final notes = TextEditingController(text: widget.partner?.notes);
  late bool active = widget.partner?.active ?? true;
  bool busy = false;

  Future<void> _save() async {
    if (busy) return;
    setState(() => busy = true);
    final ok = await guard(context, () async {
      await ref
          .read(servicesProvider)
          .partners
          .save(
            Partner(
              code: widget.partner?.code ?? '',
              name: name.text,
              share: qtyOf(share),
              phone: phone.text,
              notes: notes.text,
              active: active,
            ),
          );
    }, ok: 'تم حفظ الشريك');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.partner == null ? 'شريك جديد' : 'بطاقة الشريك'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TF(name, 'اسم الشريك', autofocus: true),
          gap(),
          TF(share, 'نسبته من الأرباح %', num: true),
          gap(),
          TF(phone, 'الهاتف'),
          gap(),
          TF(notes, 'ملاحظات', lines: 2),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('يدخل في توزيع الأرباح'),
            value: active,
            onChanged: (v) => setState(() => active = v),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(style: Act.close.quiet,
        onPressed: () => Navigator.pop(context, false),
        child: const Text('إلغاء'),
      ),
      FilledButton(style: Act.save.filled, onPressed: busy ? null : _save, child: const Text('حفظ')),
    ],
  );
}

/// One report of the reports section, over a period.
class ReportTab extends ConsumerStatefulWidget {
  const ReportTab(this.id, {super.key});
  final String id;
  @override
  ConsumerState<ReportTab> createState() => _Report();
}

class _Report extends ConsumerState<ReportTab> {
  final from = TextEditingController(text: _yearStart());
  final to = TextEditingController(text: _today());
  RData? data;
  /// Why the report could not be read: never shown as an empty table.
  String? failure;
  String account = '';
  var _ask = 0;

  RDef get def =>
      [...reportDefs, ...reportDefs2].firstWhere((d) => d.id == widget.id);

  @override
  void initState() {
    super.initState();
    // guard() walks the elements, which a widget being built may not
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    if (!(ref.read(sessionProvider)?.can(def.needs) ?? false)) return;
    final mine = ++_ask;
    try {
      final r = await def.build(
        ref.read(servicesProvider),
        RParams(
          from: from.text,
          to: to.text,
          account: account,
          undone: undoneShown(ref),
        ),
      );
      if (mounted && mine == _ask) {
        setState(() {
          data = r;
          failure = null;
        });
      }
    } catch (e) {
      if (mounted && mine == _ask) {
        setState(() {
          data = null;
          failure = '$e';
        });
      }
    }
  }

  TableDoc? _doc() {
    final d = data;
    if (d == null) return null;
    final rows = [...d.lead, ...d.rows, ...d.subtotals];
    return TableDoc(
      title: def.title,
      subtitle: [
        ref.read(centerNameProvider) ?? '',
        'من ${from.text} إلى ${to.text}',
      ].where((x) => x.isNotEmpty).join(' • '),
      info: [if (d.note.isNotEmpty) d.note],
      headers: d.headers,
      rows: rows,
      footer: d.footer,
      strong: {for (final i in d.strong) d.lead.length + i},
      totals: d.rows.isEmpty ? null : d.totals,
      numeric: d.numeric,
      module: 'reports',
      needs: {def.needs},
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(tickProvider, (_, _) => _load());
    if (!(ref.watch(sessionProvider)?.can(def.needs) ?? false)) {
      return const Center(child: Text('ليس لديك صلاحية هذا التقرير'));
    }
    final d = data;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        pageTitle(def.title),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            SizedBox(width: 180, child: DateF(from, 'من', onChanged: _load)),
            SizedBox(width: 180, child: DateF(to, 'إلى', onChanged: _load)),
            if (def.filters.contains('undone')) UndoneChip(onChanged: _load),
            if (def.filters.contains('account'))
              AccountPicker(
                account,
                onChanged: (v) {
                  account = v;
                  _load();
                },
              ),
            ExportBar(doc: _doc),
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
          child: failure != null
              ? Center(
                  child: Text(
                    'تعذّر تحميل التقرير: $failure',
                    style: const TextStyle(color: C.danger),
                  ),
                )
              : d == null
              ? const Center(child: CircularProgressIndicator())
              : DataGrid(
                  ruled: true,
                  copyModule: 'reports',
                  copyNeeds: {def.needs},
                  cols: [
                    for (var i = 0; i < d.headers.length; i++)
                      Col(
                        d.headers[i],
                        '$i',
                        flex: d.headers[i] == 'الرمز'
                            ? 1
                            : d.numeric.contains(i)
                            ? 2
                            : 4,
                        // wide enough for the longest figure, so it is not
                        // shrunk out of reading; the table scrolls if it must
                        width: d.numeric.contains(i)
                            ? [...d.rows, ?d.totals].fold<double>(
                                96,
                                (w, r) => math.max(w, r[i].length * 8.0 + 20),
                              )
                            : null,
                        // a number column shrinks its figure, never cuts it
                        type: d.numeric.contains(i) ? CT.int_ : CT.text,
                        fmt: (r) => '${r['$i'] ?? ''}',
                      ),
                  ],
                  rows: [
                    for (var at = 0; at < d.rows.length; at++)
                      {
                        if (d.strong.contains(at)) '_strong': true,
                        for (var i = 0; i < d.rows[at].length; i++)
                          '$i': d.rows[at][i],
                      },
                  ],
                  footer: d.totals == null || d.rows.isEmpty
                      ? null
                      : {
                          for (var i = 0; i < d.totals!.length; i++)
                            '$i': d.totals![i],
                        },
                ),
        ),
      ],
    );
  }
}
