// The month's settlement with the partners: what was earned, what money there
// is, each partner's share, the entry that approves it and the vouchers that
// pay it.
import '../../app/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/partner_service.dart';
import '../../core/accounting/treasury_service.dart';
import '../../core/fixed.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/fields.dart';
import '../treasury/voucher_dialog.dart';
import 'account_ledger.dart';
import 'entry_dialog.dart';

class PartnerMonthTab extends ConsumerStatefulWidget {
  const PartnerMonthTab({super.key});
  @override
  ConsumerState<PartnerMonthTab> createState() => _Month();
}

class _Month extends ConsumerState<PartnerMonthTab> {
  String month = today().substring(0, 7);
  String base = 'USD';
  PartnerMonth? data;
  bool busy = false;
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
    final m = await sv.partners.month(month);
    if (mounted && mine == _ask) {
      setState(() {
        base = b;
        data = m;
      });
    }
  }

  void _step(int by) {
    final d = DateTime.utc(
      int.parse(month.substring(0, 4)),
      int.parse(month.substring(5, 7)) + by,
    );
    month = d.toIso8601String().substring(0, 7);
    setState(() => data = null);
    _load();
  }

  void _changed() {
    ref.read(tickProvider.notifier).bump();
    _load();
  }

  Future<void> _unapprove() async {
    final reason = await askReason(
      context,
      title: 'إلغاء توزيع شهر $month',
      message: 'تُسحب الحصص من حسابات الشركاء، ويبقى القيد السابق مع عكسه.',
    );
    if (reason == null) return;
    if (!mounted) return;
    if (await guard(
      context,
      () => ref
          .read(servicesProvider)
          .partners
          .undistribute(month, reason: reason),
      ok: 'تم إلغاء التوزيع',
    )) {
      _changed();
    }
  }

  Future<void> _approve() async {
    setState(() => busy = true);
    final ok = await guard(
      context,
      () => ref.read(servicesProvider).partners.distribute(month),
      ok: 'تم اعتماد توزيع الشهر بقيد محاسبي',
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) _changed();
  }

  Future<void> _pay(Partner p, int owed) async {
    final paid = await showDialog<bool>(
      context: context,
      builder: (_) => _PayDialog(p, month, owed, base),
    );
    if (paid == true && mounted) _changed();
  }

  String _money(int v) => fmtMoney(v, base);

  Widget _tile(String label, int v, {bool strong = false}) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: const TextStyle(color: C.muted, fontSize: 12)),
          Text(
            _money(v),
            style: TextStyle(
              fontSize: strong ? 20 : 16,
              fontWeight: FontWeight.w700,
              color: v < 0 ? C.danger : C.primary,
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final m = data;
    final may = ref.watch(sessionProvider)?.can('treasury.capital') ?? false;
    final head = pageTitle(
      'محاسبة نهاية الشهر',
      actions: [
        IconButton(
          tooltip: 'الشهر السابق',
          icon: const Icon(Icons.chevron_right),
          onPressed: () => _step(-1),
        ),
        Text(month, style: const TextStyle(fontWeight: FontWeight.w700)),
        IconButton(
          tooltip: 'الشهر التالي',
          icon: const Icon(Icons.chevron_left),
          onPressed: () => _step(1),
        ),
      ],
    );
    if (m == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [head, const LinearProgressIndicator()],
      );
    }
    final s = m.statement;
    final names = {for (final d in s.partners) d.partner.code: d.partner.name};
    int paid(String code) =>
        m.payments.where((x) => x.$4 == code).fold(0, (a, x) => a + x.$5);
    return ListView(
      children: [
        head,
        const Text('١. كم ربحنا في الشهر'),
        Wrap(
          children: [
            _tile('الإيرادات', s.totalRevenue),
            _tile('تكلفة البضاعة والمصاريف', s.totalExpenses),
            _tile('الضرائب والمخالفات', s.levies),
            _tile('صافي الربح', s.netProfit, strong: true),
          ],
        ),
        gap(),
        const Text('٢. كم يوجد من المال الآن'),
        Wrap(
          children: [
            _tile('المال في الصناديق ($base)', m.cashBase, strong: true),
            _tile('ديون على الزبائن لم تُقبض', m.receivable),
            _tile('ديون علينا للموردين', m.payable),
          ],
        ),
        Text(
          m.boxes
              .map((b) => '${b.$1}: ${Fx.money(b.$3)} ${b.$2}')
              .join('  •  '),
          style: const TextStyle(color: C.muted, fontSize: 12),
        ),
        gap(),
        const Text('٣. حصة كل شريك وما بقي له'),
        if (s.partners.isEmpty)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('أضف الشركاء ونسبهم من تبويب «الشركاء» أولاً.'),
          )
        else
          Card(
            child: Table(
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              columnWidths: const {0: FlexColumnWidth(2)},
              children: [
                TableRow(
                  children: [
                    for (final t in [
                      'الشريك',
                      'النسبة',
                      'ربحه من الشهر',
                      'المعتمد',
                      'دُفع له منذ أول الشهر',
                      'رصيده الآن (كل الأشهر)',
                      '',
                    ])
                      _cell(t, bold: true),
                  ],
                ),
                for (final d in s.partners)
                  TableRow(
                    children: [
                      _cell(d.partner.name, bold: true),
                      _cell('${Fx.qty(d.partner.share)}%'),
                      _cell(_money(d.net)),
                      _cell(
                        m.approved.containsKey(d.partner.code)
                            ? _money(m.approved[d.partner.code]!)
                            : 'لم يُعتمد',
                      ),
                      _cell(_money(paid(d.partner.code))),
                      // the whole of their current account: a click shows it
                      InkWell(
                        onTap: () => showAccountLedger(
                          context,
                          ref.read(servicesProvider),
                          d.partner.code,
                          'جاري الشريك ${d.partner.name}',
                          base,
                        ),
                        child: Tooltip(
                          message: 'كشف حركة حسابه',
                          child: _cell(
                            _money(m.owed[d.partner.code] ?? 0),
                            bold: true,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: OutlinedButton(
                          onPressed: may
                              ? () =>
                                    _pay(d.partner, m.owed[d.partner.code] ?? 0)
                              : null,
                          child: const Text('دفع'),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        if (m.changed)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text(
              'تغيّرت حسابات الشهر بعد اعتماده. اضغط «إعادة اعتماد التوزيع» ليصبح القيد مطابقاً.',
              style: TextStyle(color: C.danger, fontWeight: FontWeight.w700),
            ),
          ),
        gap(),
        Wrap(
          spacing: 8,
          children: [
            if (may && s.partners.isNotEmpty)
              FilledButton.icon(
                icon: const Icon(Icons.check_circle_outline, size: 20),
                label: Text(
                  m.approved.isEmpty
                      ? 'اعتماد توزيع الشهر'
                      : 'إعادة اعتماد التوزيع',
                ),
                onPressed: busy ? null : _approve,
              ),
            if (m.approved.isNotEmpty)
              OutlinedButton(
                onPressed: () => showEntries(
                  context,
                  ref,
                  'profit_share:${month.replaceAll('-', '')}',
                ),
                child: const Text('عرض قيد التوزيع'),
              ),
            if (may && m.approved.isNotEmpty)
              OutlinedButton.icon(style: Act.delete.quiet, 
                icon: const Icon(Icons.delete_outline, size: 20),
                label: const Text('حذف التوزيع'),
                onPressed: busy ? null : _unapprove,
              ),
          ],
        ),
        gap(),
        const Text('٤. سندات الدفع للشركاء (اضغط السند لفتحه وطباعته)'),
        if (m.payments.isEmpty)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('لم تُسجَّل دفعة بعد.'),
          ),
        for (final x in m.payments)
          ListTile(
            dense: true,
            leading: const Icon(Icons.receipt_long_outlined),
            title: Text('سند مسحوبات ${x.$2} • ${names[x.$4]}'),
            subtitle: Text(x.$3),
            trailing: Text(_money(x.$5)),
            onTap: () async {
              await showVoucherDialog(context, 'drawing', editId: x.$1);
              if (mounted) _load();
            },
          ),
      ],
    );
  }

  Widget _cell(String t, {bool bold = false}) => Padding(
    padding: const EdgeInsets.all(8),
    child: Text(
      t,
      style: TextStyle(fontWeight: bold ? FontWeight.w700 : FontWeight.w400),
    ),
  );
}

/// One payment to a partner: it posts a drawing voucher on their account.
class _PayDialog extends ConsumerStatefulWidget {
  const _PayDialog(this.partner, this.month, this.owed, this.base);
  final Partner partner;
  final String month, base;
  final int owed;
  @override
  ConsumerState<_PayDialog> createState() => _Pay();
}

class _Pay extends ConsumerState<_PayDialog> {
  final amount = TextEditingController();
  final rate = TextEditingController();
  late final note = TextEditingController(
    text: 'دفعة من أرباح شهر ${widget.month} - ${widget.partner.name}',
  );
  List<(int, String, String)> boxes = [];
  int? box;
  bool busy = false;

  String get currency =>
      boxes.where((b) => b.$1 == box).map((b) => b.$3).firstOrNull ??
      widget.base;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await ref
        .read(servicesProvider)
        .db
        .q(
          'SELECT id,name,currency_code FROM cashboxes WHERE active=1 ORDER BY id',
        );
    if (!mounted) return;
    boxes = [
      for (final r in rows)
        (r['id'] as int, '${r['name']}', '${r['currency_code']}'),
    ];
    final first =
        boxes.where((b) => b.$3 == widget.base).firstOrNull ??
        boxes.firstOrNull;
    await _pick(first?.$1);
  }

  Future<void> _pick(int? id) async {
    box = id;
    final cur = currency;
    if (cur == widget.base) {
      rate.text = '1';
      if (amount.text.isEmpty && widget.owed > 0) {
        amount.text = Fx.money(widget.owed).replaceAll(',', '');
      }
    } else {
      final r = await ref.read(servicesProvider).currency.rateOn(cur, today());
      rate.text = r == null
          ? ''
          : Fx.fmt(r, Fx.rScale, trim: true).replaceAll(',', '');
      amount.clear();
    }
    if (mounted) setState(() {});
  }

  Future<void> _save() async {
    if (busy || box == null) return;
    setState(() => busy = true);
    final ok = await guard(context, () async {
      await ref
          .read(servicesProvider)
          .treasury
          .create(
            VoucherInput(
              type: 'drawing',
              date: today(),
              cashboxId: box!,
              amount: moneyOf(amount),
              rate: currency == widget.base ? Fx.rScale : rateOf(rate),
              partnerCode: widget.partner.code,
              description: note.text.trim(),
            ),
          );
    }, ok: 'تم تسجيل سند الدفع');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('دفع للشريك ${widget.partner.name}'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('رصيده الآن: ${fmtMoney(widget.owed, widget.base)}'),
          gap(),
          DD(
            label: 'من صندوق',
            options: [for (final b in boxes) Opt(b.$1, b.$2)],
            value: box,
            onChanged: (v) => _pick(v as int?),
          ),
          gap(),
          TF(amount, 'المبلغ ($currency)', num: true, autofocus: true),
          if (currency != widget.base) ...[
            gap(),
            TF(rate, 'سعر الصرف', num: true),
          ],
          gap(),
          TF(note, 'البيان'),
        ],
      ),
    ),
    actions: [
      TextButton(style: Act.close.quiet, 
        onPressed: () => Navigator.pop(context, false),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        onPressed: busy ? null : _save,
        child: const Text('تسجيل السند'),
      ),
    ],
  );
}
