import '../../app/actions.dart';
import '../../core/accounting/chart_service.dart';
import '../../core/tafqeet.dart';
import '../../core/widgets/reason_dialog.dart';
import '../../core/widgets/attachments_dialog.dart';
import '../../core/widgets/commands.dart';
import '../../core/widgets/unsaved.dart';
import 'package:flutter/material.dart';
import '../../core/permissions/permissions.dart';
import '../../core/permissions/document_access.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/accounting/accounting_service.dart';
import '../../core/accounting/treasury_service.dart';
import '../../core/accounting/templates.dart';
import '../../core/fixed.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/busy.dart';
import '../../core/widgets/doc_preview.dart';
import '../../core/widgets/windows.dart';
import '../../core/widgets/fields.dart';
import '../reports/doc_opener.dart';
import 'settlement_dialog.dart';
import 'voucher_doc.dart';

Future<bool?> showVoucherDialog(
  BuildContext c,
  String type, {
  int? contactId,
  int? employeeId,
  int? editId,
  String? date,
  VoucherKeep? keep,
  Map<String, Object?>? copy,
}) async {
  if (editId != null) {
    final sv = ProviderScope.containerOf(c).read(servicesProvider);
    try {
      await DocumentAccessPolicy.ensureView(
        sv.db,
        sv.session,
        'voucher',
        editId,
      );
    } on PermissionDenied {
      if (c.mounted) toast(c, 'ليست لديك صلاحية عرض هذا المستند', error: true);
      return null;
    }
  }
  if (!c.mounted) return null;
  // a settlement is a voucher without a cashbox, with its own form
  if (editId != null && type == 'adjustment') {
    final sv = ProviderScope.containerOf(c).read(servicesProvider);
    final v = await sv.db.q1('SELECT cashbox_id FROM vouchers WHERE id=?', [
      editId,
    ]);
    if (!c.mounted) return null;
    if (v != null && v['cashbox_id'] == null) {
      return showSettlementDialog(c, editId: editId);
    }
  }
  return Windows.i.open<bool>(
    c,
    title: editId != null ? 'تعديل ${typeLabel(type)}' : typeLabel(type),
    key: editId == null ? null : 'voucher:$editId',
    builder: (_) => VoucherDialog(
      type,
      contactId: contactId,
      employeeId: employeeId,
      editId: editId,
      date: date,
      keep: keep,
      copy: copy,
    ),
  );
}

/// What the next voucher of a "save and new" run starts with.
typedef VoucherKeep = ({
  int? box,
  int? toBox,
  String rate,
  String toRate,
  int? contact,
  int? employee,
  int? expenseType,
  int? equipment,
  String? partner,
  String? account,
  String debtCurrency,
  int direction,
  bool prepay,
});

const voucherTypes = {
  'receipt': 'سند قبض (من زبون)',
  'payment': 'سند دفع (لمورد)',
  'expense': 'سند مصروف',
  'advance': 'سلفة عامل',
  // saved as a receipt from the worker
  'advance_return': 'استرداد سلفة من عامل',
  'wage': 'تسديد أجور',
  'transfer': 'تحويل بين الصناديق',
  'exchange': 'صرافة بين العملات',
  'capital': 'إضافة رأس مال',
  'drawing': 'مسحوبات',
  'adjustment': 'سند على حساب / تسوية',
};

class VoucherDialog extends ConsumerStatefulWidget {
  const VoucherDialog(
    this.type, {
    super.key,
    this.contactId,
    this.employeeId,
    this.editId,
    this.date,
    this.keep,
    this.copy,
  });
  final String type;
  final int? contactId, employeeId, editId;

  /// Carried over by "save and new".
  final String? date;

  /// Everything else it carries: all but the amounts and the statement.
  final VoucherKeep? keep;

  /// A voucher to start a new one from, as a pattern holds it.
  final Map<String, Object?>? copy;
  @override
  ConsumerState<VoucherDialog> createState() => _S();
}

class _S extends ConsumerState<VoucherDialog> with Unsaved<VoucherDialog> {
  late String type;
  final date = TextEditingController(text: today()),
      amount = TextEditingController(),
      rate = TextEditingController(),
      debtAmt = TextEditingController(),
      toAmount = TextEditingController(),
      toRate = TextEditingController(),
      desc = TextEditingController();
  final key = 'v-${DateTime.now().microsecondsSinceEpoch}';
  List<DRow> boxes = [];
  List<Opt> contacts = [],
      employees = [],
      expTypes = [],
      equips = [],
      partners = [],
      others = [];
  String? partner, account;
  List<String> curs = [];
  String base = 'USD', debtCur = 'USD';
  int? boxId, toBoxId, contactId, employeeId, expType, equipId;
  int direction = 1;
  String hint = '';
  bool prepay = false;
  String docLabel = '';

  /// What the chosen party owes (or is owed) before this voucher.
  int? owed;
  List<Map<String, Object?>> templates = [];
  int stamp = 0; // rebuilds the fields after a template fills them

  Templates get _tpl =>
      Templates.vouchers(ref.read(servicesProvider).accounting);

  void _useTemplate(Map<String, Object?> t) {
    type = t['type'] as String;
    // a box, person or account removed since then is simply left empty
    final box = t['box'] as int?;
    if (boxes.any((b) => b['id'] == box)) boxId = box;
    final to = t['toBox'] as int?;
    toBoxId = boxes.any((b) => b['id'] == to) ? to : null;
    int? known(List<Opt> list, Object? id) =>
        list.any((o) => o.id == id) ? id as int? : null;
    contactId = known(contacts, t['contact']);
    employeeId = known(employees, t['employee']);
    expType = known(expTypes, t['expType']);
    equipId = known(equips, t['equip']);
    partner = partners.any((o) => o.id == t['partner'])
        ? t['partner'] as String?
        : null;
    account = t['account'] as String?;
    direction = (t['direction'] as int?) ?? 1;
    debtCur = (t['debtCur'] as String?) ?? debtCur;
    desc.text = (t['desc'] as String?) ?? '';
    amount.text = (t['amount'] as String?) ?? '';
    debtAmt.text = isDebt && debtCur == boxCur ? amount.text : '';
    toAmount.text = type == 'transfer' ? amount.text : '';
    setState(() => stamp++);
    _boxChanged();
  }

  Future<void> _saveTemplate() async {
    final name = TextEditingController(text: desc.text.trim());
    var withAmount = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, setD) => AlertDialog(
          title: const Text('نمط جديد'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TF(name, 'اسم النمط', autofocus: true),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('احفظ المبلغ أيضاً'),
                value: withAmount,
                onChanged: (v) => setD(() => withAmount = v == true),
              ),
            ],
          ),
          actions: [
            TextButton(style: Act.close.quiet, 
              onPressed: () => Navigator.pop(dc, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(style: Act.save.filled, 
              onPressed: () => Navigator.pop(dc, true),
              child: const Text('حفظ النمط'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    await guard(context, () async {
      await _tpl.save(name.text, _fields(amount: withAmount));
      final all = await _tpl.list();
      if (mounted) setState(() => templates = all);
    }, ok: 'تم حفظ النمط');
  }

  Map<String, Object?> _fields({required bool amount}) => {
    'type': type,
    'box': boxId,
    'toBox': toBoxId,
    'contact': contactId,
    'employee': employeeId,
    'expType': expType,
    'equip': equipId,
    'partner': partner,
    'account': account,
    'direction': direction,
    'debtCur': debtCur,
    'desc': desc.text.trim(),
    if (amount) 'amount': this.amount.text.trim(),
  };

  /// A new voucher filled like this one; nothing is stored until saved.
  Future<void> _copyToNew() async {
    if (isDirty) {
      toast(context, 'احفظ التعديل قبل النسخ', error: true);
      return;
    }
    final fields = _fields(amount: true);
    final nav = Navigator.of(context, rootNavigator: true);
    final ctx = Windows.i.stable(nav.context);
    nav.pop(false);
    if (ctx.mounted) await showVoucherDialog(ctx, type, copy: fields);
  }

  Future<void> _removeTemplate(String name) async {
    if (!await confirm(context, 'حذف النمط «$name»؟', yes: 'حذف')) return;
    await _tpl.remove(name);
    final all = await _tpl.list();
    if (mounted) setState(() => templates = all);
  }

  Future<void> _openId(int? n) async {
    if (n == null) {
      toast(context, 'لا يوجد مستند', error: true);
      return;
    }
    if (!await mayLeave() || !mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    final ctx = Windows.i.stable(nav.context);
    final w = ref;
    final row = await ref.read(servicesProvider).db.q1(
      'SELECT voucher_type,status FROM vouchers WHERE id=?',
      [n],
    );
    if (!mounted || row == null) return;
    nav.pop(true);
    if (row['status'] == 'cancelled') {
      await openDocument(ctx, w, 'voucher:$n');
    } else {
      await showVoucherDialog(ctx, row['voucher_type'] as String, editId: n);
    }
  }

  Future<void> _goNeighbor(int dir) async {
    if (widget.editId == null) {
      if (dir > 0) {
        toast(context, 'هذا سند جديد لم يُحفظ بعد', error: true);
        return;
      }
      return _openId(await docLast(ref, 'voucher'));
    }
    return _openId(await docNeighbor(ref, 'voucher', widget.editId!, dir));
  }

  Future<void> _goNumber(String t) async {
    final id = widget.editId ?? await docLast(ref, 'voucher');
    if (id == null) return;
    return _openId(await docByNumber(ref, 'voucher', id, t));
  }

  bool loading = true, busy = false;

  @override
  void initState() {
    super.initState();
    type = widget.type;
    contactId = widget.contactId;
    employeeId = widget.employeeId;
    if (widget.date != null) date.text = widget.date!;
    _init();
  }

  Future<void> _init() async {
    final sv = ref.read(servicesProvider);
    final db = sv.db;
    base = await sv.accounting.baseCurrency();
    boxes = await db.q('SELECT * FROM cashboxes WHERE active=1 ORDER BY id');
    curs = (await db.q(
      'SELECT code FROM currencies WHERE active=1 ORDER BY is_base DESC',
    )).map((r) => r['code'] as String).toList();
    contacts =
        (await db.q(
              'SELECT id,name,code,phone FROM contacts WHERE active=1 ORDER BY name',
            ))
            .map(
              (r) => Opt(
                r['id']!,
                '${r['name']}',
                null,
                '${r['code']} ${r['phone'] ?? ''}',
              ),
            )
            .toList();
    employees = (await db.q(
      'SELECT id,name FROM employees WHERE active=1 ORDER BY name',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    expTypes = (await db.q(
      'SELECT id,name FROM expense_types WHERE active=1 ORDER BY id',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    equips = (await db.q(
      'SELECT id,name FROM equipment WHERE active=1 ORDER BY id',
    )).map((r) => Opt(r['id']!, '${r['name']}')).toList();
    partners = [
      for (final p in await sv.partners.list())
        if (p.active) Opt(p.code, p.name),
    ];
    final groups = await accountGroups(db);
    others = [
      const Opt('', 'فروقات الصندوق (تسوية)'),
      for (final a in await db.q(
        "SELECT code,name FROM accounts WHERE is_system=0 AND type<>'expense' AND code NOT LIKE '33%' ORDER BY code",
      ))
        if (!groups.contains(a['code']))
          Opt('${a['code']}', '${a['code']}  ${a['name']}'),
    ];
    templates = await _tpl.list();
    if (boxes.isNotEmpty) boxId = boxes.first['id'] as int;
    await _boxChanged();
    final keep = widget.keep;
    if (widget.editId == null && keep != null) {
      // a box removed meanwhile leaves the default one, with its own rate
      if (boxes.any((b) => b['id'] == keep.box)) {
        boxId = keep.box;
        toBoxId = keep.toBox;
        await _boxChanged();
        rate.text = keep.rate;
        toRate.text = keep.toRate;
      }
      contactId = keep.contact;
      employeeId = keep.employee;
      expType = keep.expenseType;
      equipId = keep.equipment;
      partner = keep.partner;
      account = keep.account;
      debtCur = keep.debtCurrency;
      direction = keep.direction;
      prepay = keep.prepay;
      await _hint();
    }
    if (widget.editId != null) {
      final o = (await db.q1('SELECT * FROM vouchers WHERE id=?', [
        widget.editId,
      ]))!;
      docLabel = '${o['fiscal_year']}-${o['number']}';
      type = o['voucher_type'] as String;
      if (type == 'receipt' &&
          o['contact_id'] == null &&
          o['employee_id'] != null) {
        type = 'advance_return';
      }
      date.text = o['date'] as String;
      boxId = o['cashbox_id'] as int?;
      amount.text = Fx.fmt(
        o['amount'] as int,
        Fx.mScale,
        trim: true,
      ).replaceAll(',', '');
      rate.text = Fx.fmt(
        o['rate'] as int,
        Fx.rScale,
        trim: true,
      ).replaceAll(',', '');
      contactId = o['contact_id'] as int?;
      employeeId = o['employee_id'] as int?;
      expType = o['expense_type_id'] as int?;
      final mine = await sv.db.q1(
        "SELECT a.code FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE e.source_type='voucher' AND e.source_id=? AND a.code LIKE '33__'",
        [widget.editId],
      );
      partner = mine?['code'] as String?;
      final other = await sv.db.q1(
        "SELECT a.code FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE e.source_type='voucher' AND e.source_id=? AND a.is_system=0",
        [widget.editId],
      );
      account = type == 'adjustment' ? (other?['code'] as String?) : null;
      equipId = o['equipment_id'] as int?;
      toBoxId = o['to_cashbox_id'] as int?;
      toAmount.text = Fx.fmt(
        o['to_amount'] as int,
        Fx.mScale,
        trim: true,
      ).replaceAll(',', '');
      toRate.text = Fx.fmt(
        o['to_rate'] as int,
        Fx.rScale,
        trim: true,
      ).replaceAll(',', '');
      debtCur = (o['debt_currency'] as String?) ?? debtCur;
      debtAmt.text = Fx.fmt(
        o['debt_amount'] as int,
        Fx.mScale,
        trim: true,
      ).replaceAll(',', '');
      direction = (o['direction'] as int?) ?? 1;
      desc.text = (o['description'] as String?) ?? '';
      // a prepayment leaves the party in credit: keep the switch on, otherwise
      // saving the edit would demand an existing debt
      if (isDebt && contactId != null) {
        final b = await sv.accounting.partyBalance(
          type == 'receipt' ? '1200' : '2100',
          contactId!,
          debtCur,
        );
        prepay = type == 'receipt' ? b < 0 : b > 0;
      }
      await _hint();
    }
    if (!mounted) return;
    setState(() => loading = false);
    markClean();
    if (widget.copy != null) {
      _useTemplate(widget.copy!);
      await _hint();
    }
  }

  String get boxCur =>
      (boxes.where((b) => b['id'] == boxId).firstOrNull?['currency_code']
          as String?) ??
      base;
  String get toCur =>
      (boxes.where((b) => b['id'] == toBoxId).firstOrNull?['currency_code']
          as String?) ??
      base;
  bool get isDebt => type == 'receipt' || type == 'payment';
  bool get worker =>
      type == 'wage' || type == 'advance' || type == 'advance_return';

  /// The voucher type as it is stored.
  String get stored => type == 'advance_return' ? 'receipt' : type;

  Future<void> _setRate(TextEditingController c, String cur) async {
    final r = await ref
        .read(servicesProvider)
        .currency
        .rateOn(cur, date.text.length == 10 ? date.text : today());
    c.text = r == null
        ? ''
        : Fx.fmt(r, Fx.rScale, trim: true).replaceAll(',', '');
  }

  Future<void> _boxChanged() async {
    await _setRate(rate, boxCur);
    if (toBoxId != null) await _setRate(toRate, toCur);
    if (isDebt) {
      if (!curs.contains(debtCur)) debtCur = boxCur;
      // the same money is typed once; a mirrored figure of the box's former
      // currency is not a settlement anyone chose
      if (debtCur == boxCur) {
        debtAmt.text = amount.text;
      } else if (debtAmt.text == amount.text) {
        debtAmt.clear();
      }
    }
    await _hint();
    if (mounted) setState(() {});
  }

  int _hintGen = 0;

  Future<void> _hint() async {
    final gen = ++_hintGen;
    final sv = ref.read(servicesProvider);
    // nothing of the party or currency shown before stays while asking
    hint = '';
    owed = null;
    if (mounted) setState(() {});
    if (isDebt && contactId != null) {
      final b = await sv.accounting.partyBalance(
        type == 'receipt' ? '1200' : '2100',
        contactId!,
        debtCur,
      );
      if (!mounted || gen != _hintGen) return;
      // what this voucher settles: owed to us on a receipt, by us on a payment
      final due = type == 'receipt' ? b : -b;
      hint = due >= 0
          ? 'الرصيد المستحق ($debtCur): ${fmtMoney(due, debtCur)}'
          : type == 'receipt'
          ? 'لا دين عليه؛ له رصيد مقدَّم ${fmtMoney(-due, debtCur)} $debtCur'
          : 'لا دين له؛ لنا عنده رصيد مقدَّم ${fmtMoney(-due, debtCur)} $debtCur';
      owed = due;
      // a party may be customer and supplier: show how this meets the statement
      final other = await sv.accounting.partyBalance(
        type == 'receipt' ? '2100' : '1200',
        contactId!,
        debtCur,
      );
      if (!mounted || gen != _hintGen) return;
      if (other != 0) {
        final net = b + other;
        hint =
            '$hint\nوله حساب ${type == 'receipt' ? 'كمورد' : 'كزبون'} ${fmtMoney(other.abs(), debtCur)} — صافي الكشف ${fmtMoney(net.abs(), debtCur)} ${net >= 0 ? '(عليه لنا)' : '(له علينا)'}';
      }
    }
    if (worker && employeeId != null) {
      final bs = await sv.payroll.balances(employeeId!);
      if (!mounted || gen != _hintGen) return;
      hint = bs
          .map(
            (b) =>
                '${b['cur']}: مستحق ${fmtMoney(b['wages_due'] as int, b['cur'] as String)} / سلف ${fmtMoney(b['advances'] as int, b['cur'] as String)}',
          )
          .join('   |   ');
      if (type == 'wage' && !await sv.accounting.strictLimits()) {
        hint =
            '$hint\nما يزيد عن المستحق يُسجَّل مصروف أجور ويدخل في حساب الربح.';
      }
    }
    if (mounted) setState(() {});
  }

  String _crossSummary() {
    final paid = moneyOf(amount), settled = moneyOf(debtAmt);
    return [
      '${type == 'receipt' ? 'المقبوض' : 'المدفوع'} ${fmtMoney(paid, boxCur)} $boxCur',
      if (boxCur != base) 'بسعر ${rate.text}',
      'يسدّد من الدين ${fmtMoney(settled, debtCur)} $debtCur',
      if (widget.editId == null && owed != null)
        'الرصيد السابق ${fmtMoney(owed!, debtCur)}، المتوقع ${fmtMoney(owed! - settled, debtCur)}',
    ].join('  •  ');
  }

  @override
  bool get saving => busy;

  @override
  String snapshot() => [
    type,
    date.text,
    amount.text,
    rate.text,
    debtAmt.text,
    toAmount.text,
    toRate.text,
    desc.text,
    boxId,
    toBoxId,
    contactId,
    employeeId,
    expType,
    partner,
    account,
    equipId,
    direction,
    debtCur,
    prepay,
  ].join('|');

  Future<void> _print() async {
    // the paper must say what is stored
    if (isDirty) {
      toast(context, 'احفظ التعديل قبل الطباعة', error: true);
      return;
    }
    await guard(context, () async {
      final doc = await voucherDoc(ref.read(servicesProvider), widget.editId!);
      if (mounted) await showDocPreview(context, doc);
    });
  }

  Future<void> _save({bool again = false, bool print = false}) async {
    if (busy) return;
    setState(() => busy = true);
    final sv = ref.read(servicesProvider);
    int? saved;
    final ok = await guard(context, () async {
      if (boxId == null) throw AppException('حدد الصندوق');
      final r = boxCur == base ? Fx.rScale : rateOf(rate);
      if (r <= 0) throw AppException('أدخل سعر الصرف');
      final input = VoucherInput(
        type: stored,
        date: date.text.trim(),
        cashboxId: boxId!,
        amount: moneyOf(amount),
        rate: r,
        contactId: type == 'advance_return' ? null : contactId,
        employeeId: employeeId,
        expenseTypeId: expType,
        partnerCode: type == 'capital' || type == 'drawing' ? partner : null,
        accountCode: type == 'adjustment' && (account ?? '').isNotEmpty
            ? account
            : null,
        equipmentId: equipId,
        toCashboxId: toBoxId,
        toAmount: moneyOf(toAmount),
        toRate: toCur == base ? Fx.rScale : rateOf(toRate),
        debtCurrency: isDebt ? debtCur : null,
        debtAmount: moneyOf(debtAmt),
        direction: direction,
        description: desc.text.trim().isEmpty ? null : desc.text.trim(),
        requestKey: key,
        prepayment: isDebt && prepay,
      );
      if (widget.editId != null) {
        if (!mounted) return;
        final reason = await askReason(context);
        if (reason == null) throw AppException('لم يُختر سبب التصحيح');
        saved = await sv.treasury.replace(
          widget.editId!,
          input,
          reason: reason,
        );
      } else {
        saved = await sv.treasury.create(input);
      }
    }, ok: widget.editId != null ? 'تم تعديل السند' : 'تم تسجيل السند');
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      ref.read(tickProvider.notifier).bump();
      final nav = Navigator.of(context, rootNavigator: true);
      final ctx = Windows.i.stable(nav.context);
      final day = date.text.trim();
      final VoucherKeep next = (
        box: boxId,
        toBox: toBoxId,
        rate: rate.text,
        toRate: toRate.text,
        contact: contactId,
        employee: employeeId,
        expenseType: expType,
        equipment: equipId,
        partner: partner,
        account: account,
        debtCurrency: debtCur,
        direction: direction,
        prepay: prepay,
      );
      nav.pop(true);
      if (print && saved != null) {
        final doc = await voucherDoc(sv, saved!);
        if (ctx.mounted) await showDocPreview(ctx, doc);
        return;
      }
      if (again && ctx.mounted) {
        await showVoucherDialog(ctx, type, date: day, keep: next);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final boxOpts = [
      for (final b in boxes)
        Opt(b['id']!, '${b['name']} (${b['currency_code']})'),
    ];
    final s = ref.watch(sessionProvider)!;
    final types = voucherTypes.keys
        .where(
          (t) => (t == 'capital' || t == 'drawing' || t == 'adjustment')
              ? s.can('treasury:edit')
              : true,
        )
        .toList();
    return guarded(
      KeyScope(
        bindings: {
          once(LogicalKeyboardKey.keyS, control: true): _save,
          if (widget.editId == null)
            once(LogicalKeyboardKey.keyS, control: true, shift: true): () =>
                _save(again: true),
          once(LogicalKeyboardKey.escape): closeWindow,
          if (widget.editId != null)
            once(LogicalKeyboardKey.keyP, control: true): _print,
          once(LogicalKeyboardKey.home, control: true): () async {
            if (!typingNow()) _openId(await docFirst(ref, 'voucher'));
          },
          once(LogicalKeyboardKey.end, control: true): () async {
            if (!typingNow()) _openId(await docLast(ref, 'voucher'));
          },
        },
        child: Dialog(
          shape: widget.editId != null ? editShape : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
            child: loading
                ? const SizedBox(
                    height: 200,
                    child: Center(child: CircularProgressIndicator()),
                  )
                : Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.editId != null) ...[
                          const EditBanner(),
                          gap(8),
                        ],
                        Text(
                          '${widget.editId != null ? 'تعديل: ' : ''}${voucherTypes[type]!}',
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            color: C.primary,
                          ),
                        ),
                        gap(6),
                        DocNavBar(
                          label: widget.editId == null ? 'جديد' : docLabel,
                          onPrev: () => _goNeighbor(-1),
                          onNext: () => _goNeighbor(1),
                          onJump: _goNumber,
                        ),
                        gap(12),
                        Flexible(
                          child: SingleChildScrollView(
                            child: Column(
                              key: ValueKey(stamp),
                              children: [
                                if (widget.editId == null &&
                                    templates.any(
                                      (t) => types.contains(t['type']),
                                    )) ...[
                                  Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        for (final t in templates)
                                          if (types.contains(t['type']))
                                            InputChip(
                                              label: Text('${t['name']}'),
                                              onPressed: () => _useTemplate(t),
                                              onDeleted: () => _removeTemplate(
                                                '${t['name']}',
                                              ),
                                              deleteButtonTooltipMessage:
                                                  'حذف النمط',
                                            ),
                                      ],
                                    ),
                                  ),
                                  gap(),
                                ],
                                Row(
                                  children: [
                                    Expanded(
                                      child: DD(
                                        label: 'نوع السند',
                                        options: [
                                          for (final t in types)
                                            Opt(t, voucherTypes[t]!),
                                        ],
                                        value: type,
                                        onChanged: (v) {
                                          type = v as String;
                                          _hint();
                                          setState(() {});
                                        },
                                      ),
                                    ),
                                    gap(),
                                    Expanded(
                                      child: DateF(
                                        date,
                                        'التاريخ',
                                        onChanged: _boxChanged,
                                      ),
                                    ),
                                  ],
                                ),
                                gap(),
                                Row(
                                  children: [
                                    Expanded(
                                      child: DD(
                                        label:
                                            type == 'transfer' ||
                                                type == 'exchange'
                                            ? 'من صندوق'
                                            : 'الصندوق',
                                        options: boxOpts,
                                        value: boxId,
                                        onChanged: (v) {
                                          boxId = v as int?;
                                          _boxChanged();
                                        },
                                      ),
                                    ),
                                    gap(),
                                    Expanded(
                                      child: TF(
                                        amount,
                                        'المبلغ ($boxCur)',
                                        num: true,
                                        autofocus: true,
                                        onChanged: (_) {
                                          if (isDebt && debtCur == boxCur)
                                            debtAmt.text = amount.text;
                                        },
                                      ),
                                    ),
                                    if (boxCur != base) ...[
                                      gap(),
                                      Expanded(
                                        child: TF(
                                          rate,
                                          'سعر الصرف ($base/$boxCur)',
                                          num: true,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                // only the words are redrawn while typing
                                ValueListenableBuilder(
                                  valueListenable: amount,
                                  builder: (_, _, _) => moneyOf(amount) <= 0
                                      ? const SizedBox.shrink()
                                      : Align(
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          child: Text(
                                            amountWords(
                                              moneyOf(amount),
                                              boxCur,
                                            ),
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: C.muted,
                                            ),
                                          ),
                                        ),
                                ),
                                gap(),
                                if (type == 'receipt' || type == 'payment') ...[
                                  Picker(
                                    label: type == 'receipt'
                                        ? 'الزبون'
                                        : 'المورد',
                                    options: contacts,
                                    value: contactId,
                                    onChanged: (o) {
                                      contactId = o?.id as int?;
                                      _hint();
                                    },
                                  ),
                                  gap(),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: DD(
                                          label: 'عملة الدين المسدّد',
                                          options: [
                                            for (final c in curs) Opt(c, c),
                                          ],
                                          value: debtCur,
                                          onChanged: (v) {
                                            debtCur = v as String;
                                            if (debtCur == boxCur)
                                              debtAmt.text = amount.text;
                                            _hint();
                                          },
                                        ),
                                      ),
                                      gap(),
                                      Expanded(
                                        child: TF(
                                          debtAmt,
                                          'مبلغ الدين المسدّد ($debtCur)',
                                          num: true,
                                          readOnly: debtCur == boxCur,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (debtCur != boxCur)
                                    const Padding(
                                      padding: EdgeInsets.only(top: 4),
                                      child: Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: Text(
                                          'الدفع بعملة مختلفة: أدخل المبلغ المقبوض وسعر صرفه والمبلغ الذي يُسدَّد به من الدين؛ يُسجَّل فرق الصرف تلقائياً.',
                                          style: TextStyle(
                                            color: C.muted,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    ),
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(
                                      type == 'receipt'
                                          ? 'دفعة مقدمة على حساب الزبون (بدون دين قائم)'
                                          : 'دفعة مقدمة على حساب المورد (بدون دين قائم)',
                                    ),
                                    subtitle: const Text(
                                      'تُوثَّق الدفعة في حسابه كرصيد دائن يظهر في كشف الحساب ويُخصم من فواتيره اللاحقة دون أي قيود.',
                                      style: TextStyle(
                                        color: C.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                    value: prepay,
                                    onChanged: (v) =>
                                        setState(() => prepay = v),
                                  ),
                                  gap(),
                                ],
                                if ((type == 'capital' || type == 'drawing') &&
                                    partners.isNotEmpty) ...[
                                  DD(
                                    label: 'الشريك',
                                    options: partners,
                                    value: partner,
                                    allowNone: true,
                                    onChanged: (v) =>
                                        setState(() => partner = v as String?),
                                  ),
                                  gap(),
                                ],
                                if (type == 'expense') ...[
                                  Row(
                                    children: [
                                      Expanded(
                                        child: DD(
                                          label: 'حساب المصروف',
                                          options: expTypes,
                                          value: expType,
                                          onChanged: (v) => setState(
                                            () => expType = v as int?,
                                          ),
                                        ),
                                      ),
                                      gap(),
                                      Expanded(
                                        child: DD(
                                          label: 'الآلية (اختياري)',
                                          options: equips,
                                          value: equipId,
                                          allowNone: true,
                                          onChanged: (v) => setState(
                                            () => equipId = v as int?,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  gap(),
                                ],
                                if (worker) ...[
                                  Picker(
                                    label: 'العامل',
                                    options: employees,
                                    value: employeeId,
                                    onChanged: (o) {
                                      employeeId = o?.id as int?;
                                      _hint();
                                    },
                                  ),
                                  gap(),
                                ],
                                if (type == 'transfer' ||
                                    type == 'exchange') ...[
                                  Row(
                                    children: [
                                      Expanded(
                                        child: DD(
                                          label: 'إلى صندوق',
                                          options: boxOpts,
                                          value: toBoxId,
                                          onChanged: (v) async {
                                            toBoxId = v as int?;
                                            if (type == 'transfer')
                                              toAmount.text = amount.text;
                                            await _setRate(toRate, toCur);
                                            setState(() {});
                                          },
                                        ),
                                      ),
                                      if (type == 'exchange') ...[
                                        gap(),
                                        Expanded(
                                          child: TF(
                                            toAmount,
                                            'المبلغ المستلم ($toCur)',
                                            num: true,
                                          ),
                                        ),
                                        if (toCur != base) ...[
                                          gap(),
                                          Expanded(
                                            child: TF(
                                              toRate,
                                              'سعر ($base/$toCur)',
                                              num: true,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ],
                                  ),
                                  gap(),
                                ],
                                if (type == 'adjustment') ...[
                                  DD(
                                    label: 'الحساب المقابل',
                                    options: others,
                                    value: account ?? '',
                                    onChanged: (v) =>
                                        setState(() => account = v as String?),
                                  ),
                                  gap(),
                                  DD(
                                    label: 'اتجاه المبلغ',
                                    options: const [
                                      Opt(1, 'قبض إلى الصندوق'),
                                      Opt(-1, 'دفع من الصندوق'),
                                    ],
                                    value: direction,
                                    onChanged: (v) =>
                                        setState(() => direction = v as int),
                                  ),
                                  gap(),
                                ],
                                TF(desc, 'البيان', lines: 2),
                                if (isDebt &&
                                    contactId != null &&
                                    debtCur != boxCur)
                                  ListenableBuilder(
                                    listenable: Listenable.merge([
                                      amount,
                                      rate,
                                      debtAmt,
                                    ]),
                                    builder: (_, _) => Align(
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                      child: Text(
                                        bidi(_crossSummary()),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                // a saved voucher is already in the balance
                                if (widget.editId == null && owed != null)
                                  ValueListenableBuilder(
                                    valueListenable: debtAmt,
                                    builder: (_, _, _) => Align(
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                      child: Text(
                                        bidi(
                                          owed! >= moneyOf(debtAmt)
                                              ? 'المتبقي بعد السند: ${fmtMoney(owed! - moneyOf(debtAmt), debtCur)}'
                                              : 'يزيد عن المستحق بمقدار: ${fmtMoney(moneyOf(debtAmt) - owed!, debtCur)}',
                                        ),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                if (hint.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: Align(
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                      child: Text(
                                        hint,
                                        style: const TextStyle(
                                          color: C.accent,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        gap(12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            BusyButton(
                              busy: busy,
                              onPressed: busy ? null : _save,
                              icon: Icons.check,
                              label: 'حفظ (Ctrl+S)',
                            ),
                            if (widget.editId != null) ...[
                              OutlinedButton.icon(style: Act.print.quiet, 
                                onPressed: busy ? null : _print,
                                icon: const Icon(Icons.print),
                                label: const Text('طباعة (Ctrl+P)'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () => showAttachments(
                                  context,
                                  kind: 'voucher:$stored',
                                  ref: docLabel,
                                  title: 'السند $docLabel',
                                  canChange: s.can('treasury:edit'),
                                ),
                                icon: const Icon(Icons.attach_file),
                                label: const Text('المرفقات'),
                              ),
                              OutlinedButton.icon(
                                onPressed: busy ? null : _copyToNew,
                                icon: const Icon(Icons.copy_all_outlined),
                                label: const Text('نسخ إلى سند جديد'),
                              ),
                            ],
                            if (widget.editId == null) ...[
                              OutlinedButton.icon(style: Act.print.quiet, 
                                onPressed: busy
                                    ? null
                                    : () => _save(print: true),
                                icon: const Icon(Icons.print),
                                label: const Text('حفظ وطباعة'),
                              ),
                              OutlinedButton(
                                onPressed: busy
                                    ? null
                                    : () => _save(again: true),
                                child: const Text('حفظ وجديد (Ctrl+Shift+S)'),
                              ),
                              OutlinedButton.icon(
                                onPressed: busy ? null : _saveTemplate,
                                icon: const Icon(Icons.bookmark_add_outlined),
                                label: const Text('حفظ كنمط'),
                              ),
                            ],
                            OutlinedButton(style: Act.close.quiet, 
                              onPressed: closeWindow,
                              child: const Text('إغلاق (Esc)'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
