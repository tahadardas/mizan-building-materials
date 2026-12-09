import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/aging.dart';
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/master_screen.dart';
import '../../core/widgets/tabs_page.dart';

class AccountsScreen extends ConsumerWidget {
  const AccountsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => TabsPage(
    section: Sec.accounts,
    tabs: [
      ('الزبائن والموردون', _contacts(context, ref)),
      ('كشف حساب (F6)', const StatementView()),
      ('الذمم', const _Receivables()),
    ],
  );

  Widget _contacts(BuildContext context, WidgetRef ref) => MasterScreen(
    MasterConfig(
      title: 'طرف',
      table: 'contacts',
      module: 'contacts',
      orderBy: 'name',
      searchCols: const ['name', 'code', 'phone'],
      cols: [
        const Col('الرمز', 'code'),
        const Col('الاسم', 'name', flex: 3),
        const Col('الهاتف', 'phone', flex: 2),
        Col(
          'النوع',
          'is_customer',
          fmt: (r) => r['is_customer'] == 1 && r['is_supplier'] == 1
              ? 'زبون ومورد'
              : (r['is_customer'] == 1 ? 'زبون' : 'مورد'),
        ),
        const Col('عملة الحساب', 'currency_code'),
        const Col('العنوان', 'address', flex: 2),
      ],
      fields: const [
        FieldSpec('code', 'الرمز (تلقائي إن تُرك فارغاً)'),
        FieldSpec('name', 'الاسم', required: true),
        FieldSpec('phone', 'الهاتف'),
        FieldSpec('address', 'العنوان'),
        FieldSpec(
          'currency_code',
          'عملة الحساب (تظهر بها الفواتير تلقائياً)',
          type: FT.select,
          optionsSql: 'SELECT code v, code l FROM currencies WHERE active=1',
        ),
        FieldSpec('is_customer', 'زبون', type: FT.bool_, def: 1),
        FieldSpec('is_supplier', 'مورد', type: FT.bool_, def: 0),
        FieldSpec('notes', 'ملاحظات', type: FT.multiline),
      ],
      extra: (ctx, reload) => [
        MenuAct('كشف حساب', (r) {
          ref.read(statementTargetProvider.notifier).set(r['id'] as int);
          ref.read(navProvider.notifier).go(Sec.accounts, 1);
        }, icon: Icons.receipt_long),
        MenuAct(
          'رصيد افتتاحي',
          (r) => _opening(ctx, ref, r),
          icon: Icons.account_balance,
        ),
      ],
    ),
  );

  Future<void> _opening(BuildContext ctx, WidgetRef ref, DRow r) async {
    final sv = ref.read(servicesProvider);
    if (await sv.db.scalarInt(
          "SELECT COUNT(*) FROM journal_entries WHERE source_type='opening_contact' AND source_id=?",
          [r['id']],
        ) >
        0) {
      toast(
        ctx,
        'الرصيد الافتتاحي مسجل مسبقاً ولا يُعدّل إلا بمستند تسوية',
        error: true,
      );
      return;
    }
    final curs = await sv.db.q('SELECT code FROM currencies WHERE active=1');
    final base = await sv.accounting.baseCurrency();
    final rec = {
      for (final c in curs) c['code'] as String: TextEditingController(),
    };
    final pay = {
      for (final c in curs) c['code'] as String: TextEditingController(),
    };
    final rates = {
      for (final c in curs) c['code'] as String: TextEditingController(),
    };
    for (final c in curs) {
      final rt = await sv.currency.latestRate(c['code'] as String);
      rates[c['code'] as String]!.text = rt == null
          ? ''
          : Fx.fmt(rt, Fx.rScale, trim: true).replaceAll(',', '');
    }
    if (!ctx.mounted) return;
    final ok = await showDialog<bool>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: Text('رصيد افتتاحي: ${r['name']}'),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final cur in rec.keys)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 50,
                        child: Text(
                          cur,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      Expanded(
                        child: TF(rec[cur]!, 'مدين (عليه لنا)', num: true),
                      ),
                      gap(6),
                      Expanded(
                        child: TF(pay[cur]!, 'دائن (علينا له)', num: true),
                      ),
                      if (cur != base) ...[
                        gap(6),
                        SizedBox(
                          width: 110,
                          child: TF(rates[cur]!, 'سعر الصرف', num: true),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (ok != true || !ctx.mounted) return;
    await guard(ctx, () async {
      final bal = <String, ({int rate, int receivable, int payable})>{};
      for (final cur in rec.keys) {
        final a = moneyOf(rec[cur]!), b = moneyOf(pay[cur]!);
        if (a == 0 && b == 0) continue;
        final rate = cur == base ? Fx.rScale : rateOf(rates[cur]!);
        if (rate <= 0) throw AppException('أدخل سعر الصرف للعملة $cur');
        bal[cur] = (rate: rate, receivable: a, payable: b);
      }
      await sv.treasury.openContact(r['id'] as int, bal, today());
    }, ok: 'تم تسجيل الرصيد الافتتاحي');
  }
}

class StatementTarget extends Notifier<int?> {
  @override
  int? build() => null;
  void set(int? v) => state = v;
}

final statementTargetProvider = NotifierProvider<StatementTarget, int?>(
  StatementTarget.new,
);

class StatementView extends ConsumerStatefulWidget {
  const StatementView({super.key});
  @override
  ConsumerState<StatementView> createState() => _SV();
}

class _SV extends ConsumerState<StatementView> {
  List<Opt> contacts = [];
  int? contact;
  String cur = 'USD', account = '1200';
  final from = TextEditingController(text: '${DateTime.now().year}-01-01'),
      to = TextEditingController(text: today());
  List<DRow> rows = [];
  String name = '';
  Aging? aging;
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final sv = ref.read(servicesProvider);
    contacts = (await sv.db.q(
      'SELECT id,name FROM contacts ORDER BY name',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    cur = await sv.accounting.baseCurrency();
    contact = ref.read(statementTargetProvider);
    if (mounted) setState(() => loaded = true);
    if (contact != null) _run();
  }

  Future<void> _run() async {
    if (contact == null) return;
    final sv = ref.read(servicesProvider);
    final accId = await sv.accounting.accountId(account);
    final sign = account == '1200' ? 1 : -1;
    final open =
        sign *
        await sv.db.scalarInt(
          'SELECT COALESCE(SUM(l.debit_orig-l.credit_orig),0) FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id WHERE l.account_id=? AND l.contact_id=? AND l.currency_code=? AND e.date<?',
          [accId, contact, cur, from.text],
        );
    final ls = await sv.db.q(
      "SELECT e.date,e.source_type,e.source_id,e.kind,e.description,l.debit_orig d,l.credit_orig c,"
      "COALESCE(i.fiscal_year||'-'||i.number, v.fiscal_year||'-'||v.number, r.fiscal_year||'-'||r.number, x.fiscal_year||'-'||x.number,'') docno,"
      "COALESCE(i.doc_type, v.voucher_type, e.source_type) dtype FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id "
      "LEFT JOIN invoices i ON e.source_type='invoice' AND i.id=e.source_id LEFT JOIN vouchers v ON e.source_type='voucher' AND v.id=e.source_id "
      "LEFT JOIN equipment_rentals r ON e.source_type='rental' AND r.id=e.source_id LEFT JOIN equipment_expenses x ON e.source_type='equip_exp' AND x.id=e.source_id "
      "WHERE l.account_id=? AND l.contact_id=? AND l.currency_code=? AND e.date BETWEEN ? AND ? ORDER BY e.date,e.id,l.id",
      [accId, contact, cur, from.text, to.text],
    );
    var run = open;
    final out = <DRow>[
      {
        'date': from.text,
        'dtype': '',
        'docno': '',
        'description': 'رصيد سابق',
        'd': 0,
        'c': 0,
        'run': open,
      },
    ];
    for (final r in ls) {
      run += sign * ((r['d'] as int) - (r['c'] as int));
      out.add({...r, 'run': run});
    }
    name = contacts.where((o) => o.id == contact).firstOrNull?.label ?? '';
    final ag = await agingFor(
      sv.db,
      accId,
      contact!,
      cur,
      to.text,
      receivable: account == '1200',
    );
    if (mounted) {
      setState(() {
        rows = out;
        aging = ag;
      });
    }
  }

  TableDoc? _doc() {
    if (rows.isEmpty) return null;
    String m(int v) => fmtMoney(v, cur);
    return TableDoc(
      title: 'كشف حساب: $name',
      subtitle:
          '${account == '1200' ? 'ذمم مدينة' : 'ذمم دائنة'} - العملة $cur - من ${from.text} إلى ${to.text}',
      headers: const [
        'التاريخ',
        'نوع المستند',
        'الرقم',
        'البيان',
        'مدين',
        'دائن',
        'الرصيد',
      ],
      numeric: const {4, 5, 6},
      footer: [
        if (aging != null)
          'أعمار الدين حتى ${to.text}: ${[for (var i = 0; i < 5; i++) '${Aging.labels[i]}: ${m(aging!.values[i])}'].join(' | ')} | الإجمالي المستحق: ${m(aging!.total)}',
      ],
      rows: [
        for (final r in rows)
          [
            '${r['date']}',
            _t(r),
            '${r['docno']}',
            '${r['description'] ?? ''}',
            m(r['d'] as int),
            m(r['c'] as int),
            m(r['run'] as int),
          ],
      ],
    );
  }

  String _t(DRow r) => r['dtype'] == '' ? '' : typeLabel('${r['dtype']}');

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Center(child: CircularProgressIndicator());
    final target = ref.watch(statementTargetProvider);
    if (target != null && target != contact) {
      contact = target;
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
    return Column(
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 260,
              child: Picker(
                label: 'الحساب',
                options: contacts,
                value: contact,
                onChanged: (o) {
                  contact = o?.id as int?;
                  _run();
                },
              ),
            ),
            SizedBox(
              width: 160,
              child: DD(
                label: 'نوع الذمة',
                options: const [
                  Opt('1200', 'ذمم مدينة (زبون)'),
                  Opt('2100', 'ذمم دائنة (مورد)'),
                ],
                value: account,
                onChanged: (v) {
                  account = v as String;
                  _run();
                },
              ),
            ),
            SizedBox(
              width: 90,
              child: DD(
                label: 'العملة',
                options: const [Opt('USD', 'USD'), Opt('SYP', 'SYP')],
                value: cur,
                onChanged: (v) {
                  cur = v as String;
                  _run();
                },
              ),
            ),
            SizedBox(width: 180, child: DateF(from, 'من', onChanged: _run)),
            SizedBox(width: 180, child: DateF(to, 'إلى', onChanged: _run)),
            ExportBar(doc: _doc),
          ],
        ),
        if (aging != null && contact != null) ...[
          gap(6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'أعمار الدين:',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              for (var i = 0; i < 5; i++)
                Chip(
                  label: Text(
                    '${Aging.labels[i]}: ${fmtMoney(aging!.values[i], cur)}',
                  ),
                  backgroundColor: i >= 2 && aging!.values[i] > 0
                      ? const Color(0xFFFDE2E2)
                      : null,
                ),
              Text(
                'المستحق: ${fmtMoney(aging!.total, cur)} $cur',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ],
        gap(),
        Expanded(
          child: DataGrid(
            cols: [
              const Col('التاريخ', 'date'),
              Col('نوع المستند', 'dtype', flex: 2, fmt: _t),
              const Col('الرقم', 'docno'),
              const Col('البيان', 'description', flex: 3),
              Col(
                'مدين',
                'd',
                type: CT.money,
                fmt: (r) => fmtMoney(r['d'] as int, cur),
              ),
              Col(
                'دائن',
                'c',
                type: CT.money,
                fmt: (r) => fmtMoney(r['c'] as int, cur),
              ),
              Col(
                'الرصيد',
                'run',
                type: CT.money,
                fmt: (r) => fmtMoney(r['run'] as int, cur),
              ),
            ],
            rows: rows,
            empty: 'اختر حساباً لعرض الكشف',
          ),
        ),
      ],
    );
  }
}

class _Receivables extends ConsumerWidget {
  const _Receivables();
  @override
  Widget build(BuildContext context, WidgetRef ref) => AsyncBox<List<DRow>>(
    future: ref
        .read(servicesProvider)
        .db
        .q(
          "SELECT c.id,c.name,l.currency_code cur,COALESCE(SUM(CASE WHEN a.code='1200' THEN l.debit_orig-l.credit_orig END),0) recv,COALESCE(SUM(CASE WHEN a.code='2100' THEN l.credit_orig-l.debit_orig END),0) pay FROM journal_lines l JOIN accounts a ON a.id=l.account_id JOIN contacts c ON c.id=l.contact_id WHERE a.code IN ('1200','2100') GROUP BY c.id,l.currency_code HAVING recv<>0 OR pay<>0 ORDER BY c.name",
        ),
    builder: (_, rows) => DataGrid(
      cols: const [
        Col('الحساب', 'name', flex: 3),
        Col('العملة', 'cur'),
        Col('الديون لنا (ذمم مدينة)', 'recv', type: CT.money, curKey: 'cur'),
        Col('الديون علينا (ذمم دائنة)', 'pay', type: CT.money, curKey: 'cur'),
      ],
      rows: rows,
    ),
  );
}
