import '../../core/fixed.dart';
import '../../core/tafqeet.dart';
import '../../core/printing/export_service.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';

/// The printed form of one voucher.
Future<TableDoc> voucherDoc(Services sv, int id) async {
  final v = (await sv.db.q1(
    'SELECT v.*, c.name party, c.phone phone, e.name emp, b.name box, t.name tobox, x.name exp, q.name equip '
    'FROM vouchers v '
    'LEFT JOIN contacts c ON c.id=v.contact_id '
    'LEFT JOIN employees e ON e.id=v.employee_id '
    'LEFT JOIN cashboxes b ON b.id=v.cashbox_id '
    'LEFT JOIN cashboxes t ON t.id=v.to_cashbox_id '
    'LEFT JOIN expense_types x ON x.id=v.expense_type_id '
    'LEFT JOIN equipment q ON q.id=v.equipment_id '
    'WHERE v.id=?',
    [id],
  ))!;
  final type = v['voucher_type'] as String;
  final cur = v['currency_code'] as String;
  String m(int x, [String? c]) => fmtMoney(x, c ?? cur);
  // the partner or the manual account is only written in the journal
  final other = const {'capital', 'drawing', 'adjustment'}.contains(type)
      ? await sv.db.q1(
          "SELECT a.name FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id WHERE e.source_type='voucher' AND e.source_id=? AND (a.code LIKE '33__' OR a.is_system=0) LIMIT 1",
          [id],
        )
      : null;
  final toCur = v['to_cashbox_id'] == null
      ? null
      : (await sv.db.q1('SELECT currency_code c FROM cashboxes WHERE id=?', [
              v['to_cashbox_id'],
            ]))?['c']
            as String?;
  final debtCur = v['debt_currency'] as String?;
  final desc = (v['description'] as String?)?.trim() ?? '';
  final tax = await sv.accounting.setting('center_tax');
  return TableDoc(
    module: 'treasury',
    needs: const {'treasury:view'},
    fields: {
      if (tax.isNotEmpty) 'company.tax': 'الرقم الضريبي: $tax',
      'document.number': docNo(v),
      'document.date': v['date'] as String,
      'document.words': amountWords(v['amount'] as int, cur),
      'document.notes': desc,
      'document.total': '${m(v['amount'] as int)} $cur',
      'customer.name': (v['party'] ?? v['emp'] ?? '') as String,
      'user.name': sv.session?.fullName ?? '',
    },
    title: '${typeLabel(type)} رقم ${docNo(v)}',
    subtitle: await sv.accounting.setting('center_name'),
    signatures: v['cashbox_id'] == null
        ? const ['صاحب الحساب', 'المحاسب', 'المدير']
        : switch (type) {
      'receipt' || 'capital' => const ['الدافع', 'أمين الصندوق', 'المدير'],
      'payment' ||
      'expense' ||
      'advance' ||
      'wage' ||
      'drawing' => const ['المستلم', 'أمين الصندوق', 'المدير'],
      _ => const ['أمين الصندوق', 'المدير'],
    },
    info: [
      'التاريخ: ${v['date']}    العملة: $cur    الحالة: ${statusLabel(v['status'] as String)}',
      if (v['party'] != null)
        '${type == 'payment' ? 'المورد' : 'الزبون'}: ${v['party']}${v['phone'] != null ? '   هاتف: ${v['phone']}' : ''}',
      if (v['emp'] != null) 'العامل: ${v['emp']}',
      if (other != null) 'الحساب: ${other['name']}',
      if (v['exp'] != null)
        'حساب المصروف: ${v['exp']}${v['equip'] != null ? '   الآلية: ${v['equip']}' : ''}',
      v['cashbox_id'] == null
          ? 'سند بلا حركة صندوق'
          : v['tobox'] == null
          ? 'الصندوق: ${v['box']}'
          : 'من صندوق: ${v['box']}   إلى صندوق: ${v['tobox']}',
    ],
    headers: const ['#', 'البيان', 'المبلغ'],
    numeric: const {0, 2},
    rows: [
      ['1', desc.isEmpty ? typeLabel(type) : desc, m(v['amount'] as int)],
    ],
    totals: ['', 'الإجمالي', '${m(v['amount'] as int)} $cur'],
    footer: [
      amountWords(v['amount'] as int, cur),
      if (debtCur != null && debtCur != cur && v['debt_amount'] != 0)
        'المبلغ المسدَّد من الدين: ${m(v['debt_amount'] as int, debtCur)} $debtCur',
      if (type == 'exchange' && toCur != null)
        'المبلغ المستلم: ${m(v['to_amount'] as int, toCur)} $toCur',
      if (v['rate'] != Fx.rScale)
        'سعر الصرف: ${Fx.fmt(v['rate'] as int, Fx.rScale, trim: true)}',
    ],
  );
}
