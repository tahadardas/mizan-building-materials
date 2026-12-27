import '../../core/accounting/chart_service.dart';
import '../../app/view_memory.dart';
import '../../app/actions.dart';
import '../reports/delete_doc.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/paged.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/payroll_service.dart';
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/grid.dart';
import '../../core/widgets/master_screen.dart';
import '../../core/widgets/tabs_page.dart';
import '../treasury/voucher_dialog.dart';
import 'attendance_dialogs.dart';

class WorkersScreen extends ConsumerWidget {
  const WorkersScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => TabsPage(
    section: Sec.workers,
    tabs: [
      ('بطاقات العمال', MasterScreen(_cfg)),
      ('الدوام (F7)', const AttendanceSheet()),
      ('الأجور', const _Payroll()),
      ('كشف حساب عامل', const _EmpStatement()),
    ],
  );
}

const _cfg = MasterConfig(
  title: 'عامل',
  table: 'employees',
  module: 'employees',
  sql:
      "SELECT *, CASE pay_mode WHEN 'weekly' THEN 'أسبوعي' WHEN 'monthly' THEN 'شهري ثابت' WHEN 'trip' THEN 'بالنقلة' ELSE 'يومي' END pay_mode_h FROM employees",
  orderBy: 'name',
  searchCols: ['name', 'code', 'phone'],
  cols: [
    Col('الرمز', 'code'),
    Col('الاسم', 'name', flex: 2),
    Col('الوظيفة', 'job_title'),
    Col('الهاتف', 'phone'),
    Col('النظام', 'pay_mode_h'),
    Col('الأجر', 'wage', type: CT.money, curKey: 'currency_code'),
    Col('أجرة النقلة', 'trip_rate', type: CT.money, curKey: 'currency_code'),
    Col('العملة', 'currency_code'),
  ],
  fields: [
    FieldSpec('code', 'الرمز (تلقائي إن تُرك فارغاً)'),
    FieldSpec('name', 'الاسم', required: true),
    FieldSpec('phone', 'الهاتف'),
    FieldSpec('job_title', 'الوظيفة'),
    FieldSpec('hire_date', 'تاريخ المباشرة', type: FT.date),
    FieldSpec(
      'pay_mode',
      'نظام الأجر',
      type: FT.select,
      options: [
        Opt('daily', 'يومي'),
        Opt('weekly', 'أسبوعي'),
        Opt('monthly', 'راتب شهري ثابت'),
        Opt('trip', 'بالنقلة (سائق تريلا)'),
      ],
      required: true,
      def: 'daily',
    ),
    FieldSpec(
      'wage',
      'قيمة الأجر (يومي/أسبوعي/شهري)',
      type: FT.money,
      required: true,
      def: 0,
    ),
    FieldSpec(
      'trip_rate',
      'أجرة النقلة (لمن أجره بالنقلة)',
      type: FT.money,
      def: 0,
    ),
    FieldSpec(
      'currency_code',
      'عملة الأجر',
      type: FT.select,
      optionsSql: 'SELECT code v, code l FROM currencies WHERE active=1',
      required: true,
      def: 'USD',
    ),
    FieldSpec(
      'workdays_per_week',
      'أيام العمل النظامية أسبوعياً',
      type: FT.int_,
      def: 6,
    ),
    FieldSpec(
      'off_days',
      'أيام العطلة (1=الاثنين … 5=الجمعة … 7=الأحد، مفصولة بفاصلة)',
      def: '5',
    ),
    FieldSpec('hours_per_day', 'ساعات العمل اليومية', type: FT.qty, def: 80000),
    FieldSpec('notes', 'ملاحظات', type: FT.multiline),
  ],
);

class _Payroll extends ConsumerStatefulWidget {
  const _Payroll();
  @override
  ConsumerState<_Payroll> createState() => _PS();
}

class _PS extends ConsumerState<_Payroll> {
  List<Opt> emps = [];
  int? emp;
  final from = TextEditingController(),
      to = TextEditingController(text: today());
  final bonus = TextEditingController(),
      other = TextEditingController(),
      adv = TextEditingController();
  PayrollCalc? calc;
  DRow? e;
  int listStamp = 0;
  bool busy = false;
  DRow? editing; // the posted sheet being changed

  Future<void> _edit(DRow r) async {
    String money(Object? v) =>
        Fx.fmt((v as int?) ?? 0, Fx.mScale, trim: true).replaceAll(',', '');
    emp = r['employee_id'] as int;
    from.text = r['start_date'] as String;
    to.text = r['end_date'] as String;
    bonus.text = money(r['bonus']);
    other.text = money(r['other_deduction']);
    editing = r;
    await _calc();
    // what it took from the advances then, not what is left of them now
    adv.text = money(r['advance_deducted']);
    if (mounted) setState(() {});
  }

  void _stopEditing() => setState(() {
    editing = null;
    calc = null;
    bonus.clear();
    other.clear();
  });

  @override
  void initState() {
    super.initState();
    final d = DateTime.now().subtract(const Duration(days: 6));
    from.text = d.toIso8601String().substring(0, 10);
    ref
        .read(servicesProvider)
        .db
        .q(
          "SELECT id,name FROM employees e WHERE active=1 OR EXISTS(SELECT 1 FROM attendance a WHERE a.employee_id=e.id AND a.date>COALESCE((SELECT MAX(p.end_date) FROM payroll_entries p WHERE p.employee_id=e.id AND p.status<>'cancelled'),'')) ORDER BY name",
        )
        .then((r) {
          if (mounted)
            setState(
              () => emps = r.map((x) => Opt(x['id']!, '${x['name']}')).toList(),
            );
        });
  }

  Future<void> _calc() async {
    if (emp == null) {
      toast(context, 'اختر العامل أولاً', error: true);
      return;
    }
    final sv = ref.read(servicesProvider);
    await guard(context, () async {
      e = await sv.db.q1('SELECT * FROM employees WHERE id=?', [emp]);
      calc = await sv.payroll.calculate(emp!, from.text, to.text);
      final earned = calc!.earnedBefore(moneyOf(bonus), moneyOf(other));
      final maxAdv = calc!.advanceBalance > 0
          ? (calc!.advanceBalance < earned ? calc!.advanceBalance : earned)
          : 0;
      adv.text = Fx.fmt(
        maxAdv < 0 ? 0 : maxAdv,
        Fx.mScale,
        trim: true,
      ).replaceAll(',', '');
    });
    if (mounted) setState(() {});
  }

  Future<void> _post() async {
    if (busy || calc == null || e == null) return;
    final sv = ref.read(servicesProvider);
    final cur = e!['currency_code'] as String;
    var reason = '';
    if (editing != null) {
      final r = await askReason(context);
      if (r == null || !mounted || busy) return;
      reason = r;
    }
    setState(() => busy = true);
    final ok = await guard(context, () async {
      final r = await sv.currency.latestRate(cur);
      if (r == null)
        throw AppException('أدخل سعر الصرف للعملة $cur من الإعدادات');
      final old = editing;
      if (old != null) {
        await sv.payroll.replace(
          old['id'] as int,
          emp!,
          from.text,
          to.text,
          bonus: moneyOf(bonus),
          otherDeduction: moneyOf(other),
          advanceDeduct: moneyOf(adv),
          // the sheet keeps the rate it was posted at
          rate: old['rate'] as int,
          reason: reason,
        );
      } else {
        await sv.payroll.post(
          emp!,
          from.text,
          to.text,
          bonus: moneyOf(bonus),
          otherDeduction: moneyOf(other),
          advanceDeduct: moneyOf(adv),
          rate: r,
        );
      }
    }, ok: editing != null ? 'تم تعديل الكشف' : 'تم احتساب الأجور وترحيلها');
    if (!mounted) return;
    setState(() {
      busy = false;
      if (ok) {
        calc = null;
        editing = null;
        listStamp++;
      }
    });
    if (ok) ref.read(tickProvider.notifier).bump();
  }

  Widget _kv(String k, int v, String cur, {bool bold = false, Color? color}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            SizedBox(width: 190, child: Text(k)),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                fmtMoney(v, cur),
                style: TextStyle(
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final deletable = mayDelete(ref);
    final s = ref.watch(sessionProvider)!;
    final cur = (e?['currency_code'] as String?) ?? 'USD';
    final earned = calc?.earnedBefore(moneyOf(bonus), moneyOf(other)) ?? 0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 430,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (editing != null) ...[const EditBanner(), gap(8)],
                    Text(
                      editing == null
                          ? 'احتساب أجور فترة'
                          : 'تعديل كشف الأجور ${docNo(editing!)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: editing == null ? C.primary : C.danger,
                      ),
                    ),
                    gap(),
                    Picker(
                      label: 'العامل',
                      options: emps,
                      value: emp,
                      onChanged: (o) {
                        emp = o?.id as int?;
                        calc = null;
                        setState(() {});
                      },
                    ),
                    gap(),
                    Row(
                      children: [
                        Expanded(child: DateF(from, 'من')),
                        gap(),
                        Expanded(child: DateF(to, 'إلى')),
                      ],
                    ),
                    gap(),
                    OutlinedButton(
                      onPressed: _calc,
                      child: const Text('احتساب'),
                    ),
                    if (calc != null) ...[
                      const Divider(height: 24),
                      Text(
                        'أيام كاملة ${calc!.fullDays} | نصف ${calc!.halfDays} | غياب ${calc!.absentDays} | إضافي ${Fx.qty(calc!.overtime)} س | ناقص ${Fx.qty(calc!.shortHours)} س',
                      ),
                      gap(4),
                      _kv('أجر اليوم', calc!.dayWage, cur),
                      _kv('أجر الساعة', calc!.hourWage, cur),
                      _kv('الأجر الأساسي', calc!.base, cur),
                      _kv('الساعات الإضافية', calc!.overtimePay, cur),
                      _kv(
                        'خصم الغياب',
                        -calc!.absenceDeduction,
                        cur,
                        color: C.danger,
                      ),
                      _kv(
                        'خصم الساعات',
                        -calc!.hoursDeduction,
                        cur,
                        color: C.danger,
                      ),
                      gap(),
                      Row(
                        children: [
                          Expanded(
                            child: TF(
                              bonus,
                              'مكافآت',
                              num: true,
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                          gap(),
                          Expanded(
                            child: TF(
                              other,
                              'خصومات أخرى',
                              num: true,
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                        ],
                      ),
                      gap(),
                      TF(
                        adv,
                        'خصم من السلف (رصيد السلف: ${fmtMoney(calc!.advanceBalance, cur)})',
                        num: true,
                        onChanged: (_) => setState(() {}),
                      ),
                      gap(),
                      _kv('المستحق', earned, cur, bold: true),
                      _kv(
                        'الصافي للدفع',
                        earned - moneyOf(adv),
                        cur,
                        bold: true,
                        color: C.success,
                      ),
                      gap(),
                      if (s.can('payroll.post'))
                        BusyButton(
                          busy: busy,
                          onPressed: busy ? null : _post,
                          label: editing == null
                              ? 'ترحيل كشف الأجور'
                              : 'حفظ تعديل الكشف',
                        ),
                    ],
                    if (editing != null) ...[
                      gap(),
                      OutlinedButton(style: Act.close.quiet, 
                        onPressed: _stopEditing,
                        child: const Text('إلغاء التعديل'),
                      ),
                    ],
                    gap(),
                    if (emp != null &&
                        (s.can('treasury.wage') || s.can('treasury.advance')))
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(style: Act.add.quiet, 
                              onPressed: () => showVoucherDialog(
                                context,
                                'wage',
                                employeeId: emp,
                              ),
                              child: const Text('تسديد أجر'),
                            ),
                          ),
                          gap(),
                          Expanded(
                            child: OutlinedButton(style: Act.add.quiet, 
                              onPressed: () => showVoucherDialog(
                                context,
                                'advance',
                                employeeId: emp,
                              ),
                              child: const Text('سلفة'),
                            ),
                          ),
                          gap(),
                          Expanded(
                            child: OutlinedButton(style: Act.add.quiet, 
                              onPressed: () => showVoucherDialog(
                                context,
                                'advance_return',
                                employeeId: emp,
                              ),
                              child: const Text('استرداد سلفة'),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        gap(12),
        Expanded(
          child: PagedBox(
            query: ref.read(servicesProvider).db.q,
            sql:
                "SELECT p.*, p.start_date||' إلى '||p.end_date period, e.name FROM payroll_entries p JOIN employees e ON e.id=p.employee_id WHERE p.number>0 ORDER BY p.end_date DESC,p.id DESC",
            upward: true,
            stamp: listStamp,
            builder: (_, rows) => DataGrid(
              copyModule: 'employees',
              cols: [
                Col('الرقم', 'number', fmt: docNo),
                const Col('العامل', 'name', flex: 2),
                const Col('الفترة', 'period', flex: 2),
                const Col(
                  'المستحق',
                  'earned',
                  type: CT.money,
                  curKey: 'currency_code',
                ),
                const Col(
                  'السلف',
                  'advance_deducted',
                  type: CT.money,
                  curKey: 'currency_code',
                ),
                const Col(
                  'الصافي',
                  'net',
                  type: CT.money,
                  curKey: 'currency_code',
                ),
                const Col('العملة', 'currency_code'),
                const Col('الحالة', 'status', type: CT.status),
              ],
              rows: rows,
              menu: [
                if (s.can('payroll.post') && s.can('payroll.cancel'))
                  MenuAct(
                    'تعديل',
                    _edit,
                    icon: Icons.edit_outlined,
                    when: (r) => r['status'] == 'posted',
                  ),
                if (s.can('payroll.cancel'))
                  MenuAct(
                    'إلغاء الكشف',
                    (r) async {
                      if (!await confirm(
                        context,
                        'إلغاء كشف الأجور ${docNo(r)}؟',
                      ))
                        return;
                      if (!context.mounted) return;
                      if (await guard(
                        context,
                        () => ref
                            .read(servicesProvider)
                            .payroll
                            .cancel(r['id'] as int, 'إلغاء يدوي'),
                        ok: 'تم الإلغاء',
                      )) {
                        ref.read(tickProvider.notifier).bump();
                        setState(() => listStamp++);
                      }
                    },
                    icon: Icons.block,
                    when: (r) => r['status'] == 'posted',
                  ),
                if (s.can('payroll.cancel') && deletable)
                  MenuAct('حذف', (r) async {
                    if (await deleteDocument(
                      context,
                      ref,
                      'payroll',
                      r['id'] as int,
                      docNo(r),
                    )) {
                      setState(() => listStamp++);
                    }
                  }, icon: Icons.delete_outline),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _EmpStatement extends ConsumerStatefulWidget {
  const _EmpStatement();
  @override
  ConsumerState<_EmpStatement> createState() => _ES();
}

class _ES extends ConsumerState<_EmpStatement> {
  List<Opt> emps = [];
  int? emp;
  List<DRow> bal = [], rows = [];
  String name = '';

  @override
  void initState() {
    super.initState();
    ref
        .read(servicesProvider)
        .db
        .q('SELECT id,name FROM employees ORDER BY name')
        .then((r) {
          if (mounted)
            setState(
              () => emps = r.map((x) => Opt(x['id']!, '${x['name']}')).toList(),
            );
        });
  }

  Future<void> _run() async {
    if (emp == null) return;
    final sv = ref.read(servicesProvider);
    bal = await sv.payroll.balances(emp!);
    final (skip, skipArgs) = undoneHidden(
      undoneShown(ref),
      '0000-01-01',
      '9999-12-31',
    );
    rows = await sv.db.q(
      "SELECT e.date,e.source_type,e.description,a.code acc,l.currency_code cur,l.debit_orig d,l.credit_orig c FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE l.employee_id=? AND a.code IN ('1300','2200')$skip ORDER BY e.date,e.id,l.id",
      [emp, ...skipArgs],
    );
    name = emps.firstWhere((o) => o.id == emp).label;
    if (mounted) setState(() {});
  }

  TableDoc? _doc() => rows.isEmpty
      ? null
      : TableDoc(
          module: 'employees',
          needs: const {'employees:view'},
          title: 'كشف حساب عامل: $name',
          headers: const [
            'التاريخ',
            'المستند',
            'الحساب',
            'العملة',
            'مدين',
            'دائن',
            'البيان',
          ],
          numeric: const {4, 5},
          rows: [
            for (final r in rows)
              [
                '${r['date']}',
                typeLabel('${r['source_type']}'),
                r['acc'] == '1300' ? 'سلف' : 'مستحقات',
                '${r['cur']}',
                fmtMoney(r['d'] as int, r['cur'] as String),
                fmtMoney(r['c'] as int, r['cur'] as String),
                '${r['description'] ?? ''}',
              ],
          ],
        );

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Row(
        children: [
          SizedBox(
            width: 280,
            child: Picker(
              label: 'العامل',
              options: emps,
              value: emp,
              onChanged: (o) {
                emp = o?.id as int?;
                _run();
              },
            ),
          ),
          gap(),
          UndoneChip(onChanged: _run),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: ExportBar(doc: _doc),
            ),
          ),
        ],
      ),
      gap(),
      if (bal.isNotEmpty)
        Wrap(
          spacing: 12,
          children: [
            for (final b in bal)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    '${b['cur']}:  مستحق ${fmtMoney(b['wages_due'] as int, b['cur'] as String)}   |   سلف ${fmtMoney(b['advances'] as int, b['cur'] as String)}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
          ],
        ),
      gap(),
      Expanded(
        child: DataGrid(
          copyModule: 'employees',
          cols: [
            const Col('التاريخ', 'date'),
            Col(
              'المستند',
              'source_type',
              fmt: (r) => typeLabel('${r['source_type']}'),
            ),
            Col(
              'الحساب',
              'acc',
              fmt: (r) => r['acc'] == '1300' ? 'سلف' : 'مستحقات أجور',
            ),
            const Col('العملة', 'cur'),
            const Col('مدين', 'd', type: CT.money, curKey: 'cur'),
            const Col('دائن', 'c', type: CT.money, curKey: 'cur'),
            const Col('البيان', 'description', flex: 3),
          ],
          rows: rows,
          empty: 'اختر عاملاً',
        ),
      ),
    ],
  );
}
