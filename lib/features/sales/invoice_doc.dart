import '../../core/tafqeet.dart';
import '../../core/fixed.dart';
import '../../core/printing/export_service.dart';
import '../../core/services.dart';
import '../../core/widgets/common.dart';

/// What the party owed before this invoice and after it, read from the books.
/// Documents of the same day keep the order they were first made in, so a
/// later edit does not move them.
Future<Map<String, String>> _balances(Services sv, Map<String, Object?> h) async {
  final contact = h['contact_id'] as int?;
  if (contact == null) return const {};
  const missing = 'غير متوفر';
  if (h['status'] != 'posted') {
    return const {
      'customer.balance_before': missing,
      'customer.balance_after': missing,
    };
  }
  final id = h['id'] as int;
  final cur = h['currency_code'] as String;
  final r = (await sv.db.q1(
    'WITH moves AS (SELECT e.date d, CASE e.source_type '
    "WHEN 'invoice' THEN (SELECT created_at FROM invoices WHERE id=e.source_id) "
    "WHEN 'voucher' THEN (SELECT created_at FROM vouchers WHERE id=e.source_id) "
    "ELSE e.ts END made, e.source_type='invoice' AND e.source_id=? own, "
    'l.debit_orig-l.credit_orig v '
    'FROM journal_lines l JOIN journal_entries e ON e.id=l.entry_id JOIN accounts a ON a.id=l.account_id '
    'WHERE l.contact_id=? AND l.currency_code=? AND a.code=?) '
    'SELECT COALESCE(SUM(CASE WHEN NOT own AND (d<? OR (d=? AND made<=?)) THEN v END),0) before,'
    'COALESCE(SUM(CASE WHEN own THEN v END),0) own FROM moves',
    [
      id,
      contact,
      cur,
      (h['doc_type'] as String).startsWith('sale') ? '1200' : '2100',
      h['date'],
      h['date'],
      h['created_at'],
    ],
  ))!;
  String side(int v) => v == 0
      ? fmtMoney(0, cur)
      : '${fmtMoney(v.abs(), cur)} ${v > 0 ? 'لنا' : 'علينا'}';
  final before = r['before'] as int;
  return {
    'customer.balance_before': side(before),
    'customer.balance_after': side(before + (r['own'] as int)),
  };
}

Future<TableDoc> invoiceDoc(Services sv, int id) async {
  final h = (await sv.db.q1(
    'SELECT v.*, c.name party, c.phone phone, c.code pcode, c.address paddress FROM invoices v LEFT JOIN contacts c ON c.id=v.contact_id WHERE v.id=?',
    [id],
  ))!;
  final items = await sv.db.q(
    'SELECT i.*, p.name pname, u.name uname FROM invoice_items i JOIN products p ON p.id=i.product_id JOIN units u ON u.id=i.unit_id WHERE invoice_id=? ORDER BY i.id',
    [id],
  );
  final center = await sv.accounting.setting('center_name');
  final cur = h['currency_code'] as String;
  String m(int v) => fmtMoney(v, cur);
  final type = h['doc_type'] as String;
  final mod = type.startsWith('purchase') ? 'purchases' : 'sales';
  final tax = await sv.accounting.setting('center_tax');
  return TableDoc(
    module: mod,
    needs: {'$mod:view'},
    seal: mod != 'sales' || (h['number'] as int) < 0
        ? null
        : (
            type: type,
            ref: '$type:${h['fiscal_year']}:${h['number']}',
            number: docNo(h),
            year: h['fiscal_year'] as int,
            body: null,
          ),
    fields: {
      if (tax.isNotEmpty) 'company.tax': 'الرقم الضريبي: $tax',
      'document.number': docNo(h),
      'document.date': h['date'] as String,
      'document.words': amountWords(h['total'] as int, cur),
      'document.notes': (h['notes'] as String?) ?? '',
      'document.total': '${m(h['total'] as int)} $cur',
      'customer.name': (h['party'] as String?) ?? '',
      'customer.code': (h['pcode'] as String?) ?? '',
      'customer.phone': (h['phone'] as String?) ?? '',
      'customer.address': (h['paddress'] as String?) ?? '',
      'document.type': typeLabel(type),
      'document.currency': cur,
      'document.rate': Fx.fmt(h['rate'] as int, Fx.rScale)
          .replaceFirst(RegExp(r'\.?0+$'), ''),
      'document.subtotal': m(h['subtotal'] as int),
      'document.discount': m(h['discount'] as int),
      'document.transport': h['transport_mode'] == 'separate'
          ? m(h['transport_amount'] as int)
          : '',
      'document.paid': m(h['paid'] as int),
      'document.remaining': m(h['remaining'] as int),
      'user.name': sv.session?.fullName ?? '',
      ...await _balances(sv, h),
    },
    title: '${typeLabel(type)} رقم ${docNo(h)}',
    subtitle: center,
    signatures: type.startsWith('purchase')
        ? const ['المورد', 'المستلم', 'المحاسب']
        : const ['المستلم', 'المحاسب', 'المدير'],
    info: [
      'التاريخ: ${h['date']}    العملة: $cur    الحالة: ${statusLabel(h['status'] as String)}',
      if (h['party'] != null)
        'الطرف: ${h['party']}${h['phone'] != null ? '   هاتف: ${h['phone']}' : ''}',
      if ((h['supplier_ref'] as String?)?.isNotEmpty == true)
        'رقم وصل المورد: ${h['supplier_ref']}',
    ],
    headers: const ['#', 'المادة', 'الوحدة', 'الكمية', 'السعر', 'الإجمالي'],
    numeric: const {0, 3, 4, 5},
    rows: [
      for (var i = 0; i < items.length; i++)
        [
          '${i + 1}',
          items[i]['pname'] as String,
          items[i]['uname'] as String,
          Fx.qty(items[i]['qty'] as int),
          m(items[i]['unit_price'] as int),
          m(items[i]['line_total'] as int),
        ],
    ],
    footer: [
      amountWords(h['total'] as int, cur),
      'المجموع: ${m(h['subtotal'] as int)}    الخصم: ${m(h['discount'] as int)}${h['transport_mode'] == 'separate' ? '    أجرة النقل: ${m(h['transport_amount'] as int)}' : ''}',
      'الإجمالي: ${m(h['total'] as int)} $cur    المدفوع: ${m(h['paid'] as int)}    المتبقي: ${m(h['remaining'] as int)}',
      if (h['freight_mode'] == 'external')
        'أجرة الناقل: ${m(h['freight_amount'] as int)}    المدفوع للناقل: ${m(h['freight_paid'] as int)}    المتبقي للناقل: ${m((h['freight_amount'] as int) - (h['freight_paid'] as int))}',
      if (h['freight_mode'] == 'own' && h['freight_amount'] != 0)
        'نقل داخلي: ${m(h['freight_amount'] as int)}',
      if (h['freight_mode'] != 'none' && h['freight_amount'] != 0)
        'تكلفة المواد النهائية: ${m((h['total'] as int) + (h['freight_amount'] as int))}',
      if ((h['notes'] as String?)?.isNotEmpty == true) 'ملاحظات: ${h['notes']}',
    ],
  );
}
