import '../../app/actions.dart';
import '../../core/fixed.dart';
import '../reports/delete_doc.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/min_height.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/custody_service.dart';
import '../../core/printing/export_service.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/export_bar.dart';
import '../../core/widgets/fields.dart';
import '../../core/widgets/form_dialog.dart';
import '../../core/widgets/grid.dart';

/// العُهد: cash given to employees to buy goods / parts / pay center expenses.
class CustodyTab extends ConsumerStatefulWidget {
  const CustodyTab({super.key});
  @override
  ConsumerState<CustodyTab> createState() => _CT();
}

class _Line {
  _Line(this.type);
  final amt = TextEditingController(),
      note = TextEditingController(),
      qty = TextEditingController();
  bool goods = false;
  int type, eq = 0;
  int? product, unit;
}

class _CT extends ConsumerState<CustodyTab> {
  late Future<List<List<DRow>>> f;
  int? emp;
  List<DRow> balances = [], moves = [];

  /// Movements shown when no employee is selected; an employee's statement is
  /// always loaded completely (it is printed and exported).
  int shown = 500;
  bool more = false;

  @override
  void initState() {
    super.initState();
    f = _load();
  }

  Future<List<List<DRow>>> _load() async {
    final db = ref.read(servicesProvider).db;
    final b = await db.q(
      "SELECT e.id,e.name,t.currency_code cur,"
      "SUM(CASE WHEN t.kind='issue' THEN t.amount ELSE 0 END) issued,"
      "SUM(CASE WHEN t.kind='expense' THEN t.amount ELSE 0 END) spent,"
      "SUM(CASE WHEN t.kind='return' THEN t.amount ELSE 0 END) returned,"
      "SUM(CASE WHEN t.kind='reimburse' THEN t.amount ELSE 0 END) reimbursed,"
      "SUM(CASE t.kind WHEN 'issue' THEN t.amount WHEN 'reimburse' THEN t.amount ELSE -t.amount END) bal "
      "FROM custody_txns t JOIN employees e ON e.id=t.employee_id WHERE t.status='posted' GROUP BY e.id,t.currency_code ORDER BY e.name",
    );
    final m = await db.q(
      "SELECT t.*, e.name ename, x.name xname, c.name cbox FROM custody_txns t JOIN employees e ON e.id=t.employee_id LEFT JOIN expense_types x ON x.id=t.expense_type_id LEFT JOIN cashboxes c ON c.id=t.cashbox_id WHERE t.number>0 ${emp == null ? '' : 'AND t.employee_id=$emp'} ORDER BY t.date DESC,t.id DESC ${emp == null ? 'LIMIT ${shown + 1}' : ''}",
    );
    balances = b;
    more = emp == null && m.length > shown;
    moves = (more ? m.sublist(0, shown) : m).reversed.toList();
    return [b, moves];
  }

  void reload() => setState(() {
    f = _load();
  });

  Future<List<Opt>> _emps() async =>
      (await ref
              .read(servicesProvider)
              .db
              .q('SELECT id,name FROM employees WHERE active=1 ORDER BY name'))
          .map((r) => Opt(r['id']!, '${r['name']}'))
          .toList();

  Future<List<Opt>> _boxes() async =>
      (await ref
              .read(servicesProvider)
              .db
              .q(
                'SELECT id,name,currency_code c FROM cashboxes WHERE active=1 ORDER BY id',
              ))
          .map((r) => Opt(r['id']!, '${r['name']} (${r['c']})', r['c']))
          .toList();

  /// Issue / return / reimburse share one small form.
  Future<void> _simple(String kind, {int? preEmp, DRow? row}) async {
    final sv = ref.read(servicesProvider);
    final emps = await _emps(), boxes = await _boxes();
    if (!mounted) return;
    int? e = (row?['employee_id'] as int?) ?? preEmp ?? emp,
        box = (row?['cashbox_id'] as int?) ?? boxes.firstOrNull?.id as int?;
    int? type = row?['expense_type_id'] as int?;
    final amount = TextEditingController(
          text: row == null
              ? ''
              : Fx.fmt(
                  row['amount'] as int,
                  Fx.mScale,
                  trim: true,
                ).replaceAll(',', ''),
        ),
        date = TextEditingController(
          text: (row?['date'] as String?) ?? today(),
        ),
        note = TextEditingController(
          text: (row?['description'] as String?) ?? '',
        );
    final types = kind == 'expense'
        ? [
            for (final r in await sv.db.q(
              'SELECT id,name FROM expense_types WHERE active=1 ORDER BY name',
            ))
              Opt(r['id']!, '${r['name']}'),
          ]
        : <Opt>[];
    if (!mounted) return;
    final reason = TextEditingController();
    final ok = await formDialog(
      context,
      '${row == null ? '' : 'تعديل: '}${CustodyService.labels[kind]!}',
      (set) => [
        if (row != null) ReasonField(reason),
        Picker(
          label: 'الموظف',
          options: emps,
          value: e,
          onChanged: (o) => set(() => e = o?.id as int?),
        ),
        gap(),
        if (kind == 'expense')
          DD(
            label: 'نوع المصروف',
            options: types,
            value: type,
            onChanged: (v) => set(() => type = v as int?),
          )
        else
          DD(
            label: kind == 'return' ? 'إلى صندوق' : 'من صندوق',
            options: boxes,
            value: box,
            onChanged: (v) => set(() => box = v as int?),
          ),
        gap(),
        TF(amount, 'المبلغ', num: true),
        gap(),
        DateF(date, 'التاريخ'),
        gap(),
        TF(note, 'ملاحظة (ماذا سيشتري / سبب الحركة)'),
      ],
      () async {
        if (e == null) throw AppException('اختر الموظف');
        if (kind != 'expense' && box == null) {
          throw AppException('اختر الصندوق');
        }
        final a = moneyOf(amount);
        if (row != null) {
          await sv.custody.replace(
            row['id'] as int,
            reason: reason.text,
            employeeId: e!,
            cashboxId: box,
            amount: a,
            date: date.text,
            expenseTypeId: type,
            description: note.text.trim(),
          );
          return;
        }
        switch (kind) {
          case 'issue':
            final cur = boxes.firstWhere((o) => o.id == box).extra as String;
            final rate = await sv.currency.latestRate(cur);
            if (rate == null)
              throw AppException('أدخل سعر صرف $cur أولاً من الإعدادات');
            await sv.custody.issue(
              employeeId: e!,
              cashboxId: box!,
              amount: a,
              date: date.text,
              rate: rate,
              description: note.text.trim(),
            );
          case 'return':
            await sv.custody.returnCash(
              employeeId: e!,
              cashboxId: box!,
              amount: a,
              date: date.text,
              description: note.text.trim(),
            );
          default:
            await sv.custody.reimburse(
              employeeId: e!,
              cashboxId: box!,
              amount: a,
              date: date.text,
              description: note.text.trim(),
            );
        }
      },
    );
    if (ok) reload();
  }

  /// The employee comes back: list what he bought/spent, and return the rest.
  Future<void> _settle({int? preEmp, String? preCur}) async {
    final sv = ref.read(servicesProvider);
    final emps = await _emps(), boxes = await _boxes();
    final types = (await sv.db.q(
      'SELECT id,name FROM expense_types WHERE active=1 ORDER BY name',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    final equips = [
      const Opt(0, '— بدون —'),
      ...(await sv.db.q(
        'SELECT id,name FROM equipment WHERE active=1 ORDER BY name',
      )).map((r) => Opt(r['id']!, '${r['name']}')),
    ];
    final prodOpts = (await sv.db.q(
      'SELECT id,name FROM products WHERE active=1 ORDER BY name',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    final unitMap = <int, List<Opt>>{};
    for (final r in await sv.db.q(
      'SELECT pu.product_id p,u.id,u.name FROM product_units pu JOIN units u ON u.id=pu.unit_id WHERE pu.can_buy=1 AND pu.active=1 AND pu.factor_confirmed=1 ORDER BY u.name',
    )) {
      (unitMap[r['p'] as int] ??= []).add(Opt(r['id']!, '${r['name']}'));
    }
    if (types.isEmpty) {
      if (mounted)
        toast(context, 'أضف أنواع مصاريف من الإعدادات أولاً', error: true);
      return;
    }
    if (!mounted) return;
    int? e = preEmp ?? emp;
    String cur = preCur ?? 'USD';
    int? retBox;
    final date = TextEditingController(text: today()),
        ret = TextEditingController();
    final lines = <_Line>[];
    void addLine() => lines.add(_Line(types.first.id as int));
    addLine();
    final ok = await formDialog(
      context,
      'تصفية عهدة موظف',
      width: 820,
      (set) {
        final cb = boxes.where((o) => o.extra == cur).toList();
        retBox ??= cb.firstOrNull?.id as int?;
        if (retBox != null && !cb.any((o) => o.id == retBox))
          retBox = cb.firstOrNull?.id as int?;
        return [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: Picker(
                  label: 'الموظف',
                  options: emps,
                  value: e,
                  onChanged: (o) => set(() => e = o?.id as int?),
                ),
              ),
              gap(),
              SizedBox(
                width: 110,
                child: DD(
                  label: 'العملة',
                  options: const [Opt('USD', 'USD'), Opt('SYP', 'SYP')],
                  value: cur,
                  onChanged: (v) => set(() => cur = v as String),
                ),
              ),
              gap(),
              SizedBox(width: 170, child: DateF(date, 'التاريخ')),
            ],
          ),
          gap(),
          if (e != null)
            FutureBuilder<int>(
              future: sv.custody.balance(e!, cur),
              builder: (_, s) => Text(
                s.hasData
                    ? (s.data! >= 0
                          ? 'عهدة الموظف الحالية: ${fmtMoney(s.data!, cur)} $cur'
                          : 'مستحق للموظف: ${fmtMoney(-s.data!, cur)} $cur')
                    : '',
                style: const TextStyle(
                  color: C.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          gap(),
          const Text(
            'ما اشتراه / صرفه الموظف',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          gap(6),
          for (var i = 0; i < lines.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 120,
                    child: DD(
                      label: 'النوع',
                      options: const [Opt(0, 'مصروف'), Opt(1, 'بضاعة للبيع')],
                      value: lines[i].goods ? 1 : 0,
                      onChanged: (v) => set(() => lines[i].goods = v == 1),
                    ),
                  ),
                  gap(),
                  if (lines[i].goods) ...[
                    Expanded(
                      flex: 3,
                      child: Picker(
                        label: 'المادة',
                        options: prodOpts,
                        value: lines[i].product,
                        onChanged: (o) => set(() {
                          lines[i].product = o?.id as int?;
                          lines[i].unit =
                              (unitMap[lines[i].product] ?? []).firstOrNull?.id
                                  as int?;
                        }),
                      ),
                    ),
                    gap(),
                    SizedBox(
                      width: 110,
                      child: DD(
                        label: 'الوحدة',
                        options: unitMap[lines[i].product] ?? const [],
                        value: lines[i].unit,
                        onChanged: (v) => set(() => lines[i].unit = v as int?),
                      ),
                    ),
                    gap(),
                    SizedBox(
                      width: 100,
                      child: TF(lines[i].qty, 'الكمية', num: true),
                    ),
                  ] else ...[
                    Expanded(
                      flex: 3,
                      child: TF(lines[i].note, 'ماذا اشترى (البيان)'),
                    ),
                    gap(),
                    Expanded(
                      flex: 2,
                      child: DD(
                        label: 'حساب المصروف',
                        options: types,
                        value: lines[i].type,
                        onChanged: (v) => set(() => lines[i].type = v as int),
                      ),
                    ),
                    gap(),
                    SizedBox(
                      width: 120,
                      child: DD(
                        label: 'آلية',
                        options: equips,
                        value: lines[i].eq,
                        onChanged: (v) => set(() => lines[i].eq = v as int),
                      ),
                    ),
                  ],
                  gap(),
                  SizedBox(
                    width: 120,
                    child: TF(
                      lines[i].amt,
                      lines[i].goods ? 'إجمالي المبلغ' : 'المبلغ',
                      num: true,
                    ),
                  ),
                  IconButton(
                    onPressed: lines.length == 1
                        ? null
                        : () => set(() => lines.removeAt(i)),
                    icon: const Icon(Icons.close, color: C.danger),
                  ),
                ],
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(style: Act.add.quiet, 
              onPressed: () => set(addLine),
              icon: const Icon(Icons.add),
              label: const Text('إضافة بند'),
            ),
          ),
          const Divider(),
          const Text(
            'المتبقي الذي أعاده الموظف للصندوق (اتركه فارغاً إن لم يُعد شيئاً)',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          gap(6),
          Row(
            children: [
              SizedBox(width: 170, child: TF(ret, 'المبلغ المُعاد', num: true)),
              gap(),
              Expanded(
                child: DD(
                  label: 'إلى صندوق',
                  options: cb,
                  value: retBox,
                  onChanged: (v) => set(() => retBox = v as int?),
                ),
              ),
            ],
          ),
        ];
      },
      () async {
        if (e == null) throw AppException('اختر الموظف');
        final ex = <CustodyExpense>[];
        for (final l in lines) {
          final a = moneyOf(l.amt);
          if (a <= 0) continue;
          if (l.goods) {
            if (l.product == null || l.unit == null)
              throw AppException('اختر المادة ووحدتها');
            ex.add(
              CustodyExpense.goods(
                amount: a,
                productId: l.product!,
                unitId: l.unit!,
                qty: qtyOf(l.qty),
                description: l.note.text.trim(),
              ),
            );
          } else {
            ex.add(
              CustodyExpense(
                amount: a,
                expenseTypeId: l.type,
                equipmentId: l.eq == 0 ? null : l.eq,
                description: l.note.text.trim(),
              ),
            );
          }
        }
        final rate = await sv.currency.latestRate(cur);
        if (rate == null)
          throw AppException('أدخل سعر صرف $cur أولاً من الإعدادات');
        await sv.custody.settle(
          employeeId: e!,
          currency: cur,
          date: date.text,
          expenses: ex,
          returnAmount: moneyOf(ret),
          returnCashboxId: retBox,
          rate: rate,
        );
      },
      ok: 'تسجيل التصفية',
    );
    if (ok) reload();
  }

  TableDoc? _doc() {
    if (balances.isEmpty) return null;
    String m(Object? v, Object? c) => fmtMoney(v as int, c as String?);
    return TableDoc(
      module: 'employees',
      needs: const {'employees:view'},
      title: 'أرصدة عُهد الموظفين',
      subtitle: 'حتى ${today()}',
      headers: const [
        'الموظف',
        'العملة',
        'المصروف له',
        'المُنفق',
        'المُعاد',
        'المُعوَّض',
        'الرصيد',
      ],
      numeric: const {2, 3, 4, 5, 6},
      rows: [
        for (final r in balances)
          [
            '${r['name']}',
            '${r['cur']}',
            m(r['issued'], r['cur']),
            m(r['spent'], r['cur']),
            m(r['returned'], r['cur']),
            m(r['reimbursed'], r['cur']),
            m(r['bal'], r['cur']),
          ],
      ],
      footer: const [
        'الرصيد الموجب = مبلغ لا يزال بيد الموظف، السالب = مستحق للموظف.',
      ],
    );
  }

  TableDoc? _empDoc() {
    if (emp == null || moves.isEmpty) return null;
    return TableDoc(
      module: 'employees',
      needs: const {'employees:view'},
      title: 'كشف عهدة: ${moves.first['ename']}',
      subtitle: 'حتى ${today()}',
      headers: const [
        'التاريخ',
        'الرقم',
        'الحركة',
        'البيان',
        'المبلغ',
        'العملة',
      ],
      numeric: const {4},
      rows: [
        for (final r in moves.where((x) => x['status'] == 'posted'))
          [
            '${r['date']}',
            '${r['fiscal_year']}-${r['number']}',
            CustodyService.labels['${r['kind']}'] ?? '',
            '${r['xname'] ?? ''} ${r['description'] ?? ''}'.trim(),
            fmtMoney(r['amount'] as int, r['currency_code'] as String),
            '${r['currency_code']}',
          ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final deletable = mayDelete(ref);
    final s = ref.watch(sessionProvider)!;
    return AsyncBox<List<List<DRow>>>(
      future: f,
      builder: (_, d) => MinHeight(
        560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (more)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () {
                    shown += 500;
                    reload();
                  },
                  child: const Text('عرض حركات أقدم'),
                ),
              ),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (s.can('custody.issue') || s.can('custody.settle')) ...[
                  FilledButton.icon(style: Act.add.filled, 
                    onPressed: () => _simple('issue'),
                    icon: const Icon(Icons.north_east),
                    label: const Text('صرف عهدة'),
                  ),
                  FilledButton.icon(
                    onPressed: () => _settle(),
                    icon: const Icon(Icons.fact_check_outlined),
                    label: const Text('تصفية عهدة (مصاريف + إرجاع)'),
                  ),
                  OutlinedButton(
                    onPressed: () => _simple('return'),
                    child: const Text('إرجاع مبلغ للصندوق'),
                  ),
                  OutlinedButton(
                    onPressed: () => _simple('reimburse'),
                    child: const Text('تعويض الموظف'),
                  ),
                ],
                ExportBar(doc: _doc),
              ],
            ),
            gap(6),
            const Text(
              'العهدة: مبلغ تسلّمه للموظف ليشتري به للمركز؛ عند عودته تُسجّل مشترياته كمصاريف ويُعاد المتبقي للصندوق.',
              style: TextStyle(color: C.muted, fontSize: 12),
            ),
            gap(),
            SizedBox(
              height: 220,
              child: DataGrid(
                copyModule: 'employees',
                cols: const [
                  Col('الموظف', 'name', flex: 2),
                  Col('العملة', 'cur'),
                  Col('المصروف له', 'issued', type: CT.money, curKey: 'cur'),
                  Col('المُنفق', 'spent', type: CT.money, curKey: 'cur'),
                  Col('المُعاد', 'returned', type: CT.money, curKey: 'cur'),
                  Col('المُعوَّض', 'reimbursed', type: CT.money, curKey: 'cur'),
                  Col(
                    'الرصيد (بيد الموظف)',
                    'bal',
                    type: CT.money,
                    curKey: 'cur',
                  ),
                ],
                rows: d[0],
                empty: 'لا توجد عُهد بعد',
                onOpen: (r) {
                  emp = r['id'] as int;
                  reload();
                },
                menu: [
                  MenuAct(
                    'تصفية عهدة هذا الموظف',
                    (r) => _settle(
                      preEmp: r['id'] as int,
                      preCur: r['cur'] as String,
                    ),
                    icon: Icons.fact_check_outlined,
                  ),
                  MenuAct(
                    'صرف عهدة جديدة له',
                    (r) => _simple('issue', preEmp: r['id'] as int),
                    icon: Icons.north_east,
                  ),
                ],
              ),
            ),
            gap(),
            Row(
              children: [
                Text(
                  emp == null
                      ? 'آخر الحركات (انقر مرتين على موظف لعرض كشفه)'
                      : 'كشف عهدة: ${d[1].firstOrNull?['ename'] ?? ''}',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                gap(),
                if (emp != null) ...[
                  TextButton(
                    onPressed: () {
                      emp = null;
                      reload();
                    },
                    child: const Text('عرض الكل'),
                  ),
                  ExportBar(doc: _empDoc),
                ],
              ],
            ),
            gap(6),
            Expanded(
              child: DataGrid(
                copyModule: 'employees',
                cols: [
                  const Col('التاريخ', 'date'),
                  Col(
                    'الرقم',
                    'no',
                    fmt: (r) => '${r['fiscal_year']}-${r['number']}',
                  ),
                  Col('الموظف', 'ename'),
                  Col(
                    'الحركة',
                    'kind',
                    fmt: (r) => CustodyService.labels['${r['kind']}'] ?? '',
                  ),
                  Col(
                    'المبلغ',
                    'amount',
                    type: CT.money,
                    curKey: 'currency_code',
                  ),
                  const Col('العملة', 'currency_code'),
                  Col(
                    'البيان',
                    'description',
                    flex: 3,
                    fmt: (r) =>
                        '${r['xname'] ?? ''} ${r['description'] ?? ''}'.trim(),
                  ),
                  Col(
                    'الحالة',
                    'status',
                    fmt: (r) => r['status'] == 'posted' ? 'مرحّل' : 'ملغى',
                  ),
                ],
                rows: d[1],
                empty: 'لا توجد حركات',
                menu: [
                  if (s.can('treasury:cancel'))
                    MenuAct(
                      'إلغاء الحركة',
                      (r) async {
                        if (!await confirm(
                          context,
                          'إلغاء هذه الحركة بقيد عكسي؟',
                        ))
                          return;
                        if (!context.mounted) return;
                        await guard(
                          context,
                          () => ref
                              .read(servicesProvider)
                              .custody
                              .cancel(r['id'] as int, 'إلغاء يدوي'),
                          ok: 'تم الإلغاء',
                        );
                        reload();
                      },
                      icon: Icons.block,
                      when: (r) => r['status'] == 'posted',
                    ),
                  if (s.can('treasury:cancel'))
                    MenuAct(
                      'تعديل',
                      (r) => _simple(r['kind'] as String, row: r),
                      icon: Icons.edit_outlined,
                      // goods bought from the custody are deleted and redone
                      when: (r) =>
                          r['status'] == 'posted' &&
                          (r['kind'] != 'expense' ||
                              r['expense_type_id'] != null),
                    ),
                  if (s.can('treasury:cancel') && deletable)
                    MenuAct('حذف', (r) async {
                      if (await deleteDocument(
                        context,
                        ref,
                        'custody',
                        r['id'] as int,
                        docNo(r),
                      )) {
                        reload();
                      }
                    }, icon: Icons.delete_outline),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
